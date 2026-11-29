import Foundation
import GRDB
import OathAnkr
import OathBitcoin

/// A persisted receipt supplies identities, never an arithmetic balance delta.
public struct SwapBalanceRefresh: FetchableRecord, Decodable, Equatable, Sendable, Identifiable {
    public let orderID, side, walletID, accountID, networkID, owner, assetID, reference, hash, revision: String
    public var id: String { orderID + ":" + side }
}

public enum SwapBalanceAdapter: String, Sendable, CaseIterable {
    case evm, utxo, solana, tron, sui, stellar, ton, aptos, near, xrpl, polkadot, thorchain

    public static func forNetwork(_ network: String) -> Self? {
        if let chain = EVMSendNetwork(rawValue: network), !chain.isTestnet { return .evm }
        if UTXONetwork(rawValue: network) != nil { return .utxo }
        return Self(rawValue: network)
    }
}

extension Schema {
    static func installNativeSwapBalanceRefresh(_ db: Database) throws {
        try db.execute(sql: """
            CREATE TABLE nativeSwapBalanceRefreshes (
                orderID TEXT NOT NULL REFERENCES nativeSwapOrders(id) ON DELETE CASCADE,
                side TEXT NOT NULL CHECK(side IN ('source','payout')), revision TEXT NOT NULL,
                completedAt DOUBLE NOT NULL, PRIMARY KEY(orderID,side)
            );
            CREATE TABLE nativeSwapBalanceSignal (id INTEGER PRIMARY KEY CHECK(id=1), revision INTEGER NOT NULL);
            INSERT INTO nativeSwapBalanceSignal VALUES(1,0);
            CREATE VIEW nativeSwapBalanceJobs AS
            WITH legs AS (
                SELECT o.id AS orderID,'source' AS side,o.walletID,o.accountID,o.network AS networkID,
                       COALESCE(o.solanaOwner,a.address) AS owner,o.hash,
                       CASE WHEN o.stage<>'swap' THEN 'native' ELSE COALESCE(o.payReference,
                           (SELECT MIN(reference) FROM assets WHERE networkID=o.network AND symbol=o.pay COLLATE NOCASE HAVING COUNT(*)=1)) END AS reference,
                       o.hash||':'||o.chainState||':'||o.outcome AS version
                FROM signedNativeSwapOrders o JOIN walletAccounts a ON a.id=o.accountID AND a.walletID=o.walletID AND a.networkID=o.network
                WHERE o.chainState IN ('confirmed','failed') OR o.payout IS NOT NULL
                UNION ALL
                SELECT o.id,'payout',o.walletID,a.id,a.networkID,COALESCE(json_extract(CAST(o.payout AS TEXT),'$.recipient'),a.address),
                       json_extract(CAST(o.payout AS TEXT),'$.hash'),json_extract(CAST(o.payout AS TEXT),'$.reference'),hex(o.payout)
                FROM signedNativeSwapOrders o
                JOIN walletAccounts a ON a.walletID=o.walletID AND a.networkID=json_extract(CAST(o.payout AS TEXT),'$.network')
                  AND a.id=CASE WHEN o.outcome='refunded' AND a.networkID=o.network THEN o.accountID
                    ELSE COALESCE(o.recipientAccountID,CASE WHEN a.networkID=o.network THEN o.accountID ELSE
                      (SELECT MIN(id) FROM walletAccounts candidate WHERE candidate.walletID=o.walletID AND candidate.networkID=a.networkID HAVING COUNT(*)=1) END) END
                WHERE o.stage='swap' AND o.outcome IN ('complete','partial','refunded') AND o.payout IS NOT NULL
            )
            SELECT l.orderID,l.side,l.walletID,l.accountID,l.networkID,l.owner,l.hash,l.reference,asset.id AS assetID,
                   l.version||':'||a.syncGeneration||':'||l.owner||':'||asset.id AS revision
            FROM legs l JOIN walletAccounts a ON a.id=l.accountID AND a.walletID=l.walletID AND a.networkID=l.networkID
            JOIN wallets w ON w.id=l.walletID AND w.deletedAt IS NULL
            JOIN networks n ON n.id=l.networkID
            JOIN assets asset ON asset.networkID=l.networkID AND asset.reference=l.reference
            WHERE NOT EXISTS(SELECT 1 FROM metadata WHERE key='walletReset')
              AND (CASE WHEN n.family='evm' THEN lower(a.address)=lower(l.owner)
                   WHEN l.networkID='bitcoin' THEN 1
                   WHEN l.networkID='solana' THEN a.address=l.owner OR EXISTS(SELECT 1 FROM solanaReceiveAddresses s WHERE s.accountID=a.id AND s.address=l.owner)
                   ELSE a.address=l.owner END);
            CREATE VIEW pendingNativeSwapBalanceJobs AS
            SELECT j.* FROM nativeSwapBalanceJobs j LEFT JOIN nativeSwapBalanceRefreshes done
              ON done.orderID=j.orderID AND done.side=j.side
            WHERE done.revision IS NOT j.revision;
            """)
        // Observe all signing journals, including non-EVM routes that never
        // create a normal send. Existing settled receipts are pending on upgrade.
        for table in ["nativeSwapOrders", "nativeSwapTronSubmissions", "sends", "transactions",
                      "walletConnectSolanaSubmissions", "walletConnectBitcoinSubmissions",
                      "walletConnectSuiSubmissions", "walletConnectStellarSubmissions"] {
            for operation in ["INSERT", "UPDATE", "DELETE"] {
                let change: String
                if operation == "UPDATE", table == "nativeSwapOrders" {
                    change = "WHEN NEW.outcome IS NOT OLD.outcome OR NEW.payout IS NOT OLD.payout OR NEW.payReference IS NOT OLD.payReference OR NEW.recipientAccountID IS NOT OLD.recipientAccountID"
                } else if operation == "UPDATE", table == "transactions" {
                    change = "WHEN NEW.state IS NOT OLD.state OR NEW.blockHeight IS NOT OLD.blockHeight OR NEW.blockHash IS NOT OLD.blockHash OR NEW.hash IS NOT OLD.hash"
                } else { change = "" }
                try db.execute(sql: """
                    CREATE TRIGGER swap_balance_signal_\(table)_\(operation) AFTER \(operation) ON \(table) \(change) BEGIN
                        UPDATE nativeSwapBalanceSignal SET revision=revision+1 WHERE id=1;
                    END;
                    """)
            }
        }
    }
}

extension OathDatabase {
    func observeSwapBalanceRefreshSignal() -> AsyncThrowingStream<Int64, Error> {
        stream(observing: ["nativeSwapBalanceSignal"]) { try Int64.fetchOne($0, sql: "SELECT revision FROM nativeSwapBalanceSignal WHERE id=1") ?? 0 }
    }

    public func pendingSwapBalanceRefreshTargets(after: SendBalanceRefreshTarget? = nil, limit: Int = 64) async throws -> [SendBalanceRefreshTarget] {
        try await pool.read { db in
            try Row.fetchAll(db, sql: """
                SELECT walletID,networkID FROM pendingNativeSwapBalanceJobs
                WHERE (? IS NULL OR walletID>? OR (walletID=? AND networkID>?))
                GROUP BY walletID,networkID ORDER BY walletID,networkID LIMIT ?
                """, arguments: [after?.walletID,after?.walletID,after?.walletID,after?.networkID,max(1,min(64,limit))])
                .map { .init(walletID: $0["walletID"], networkID: $0["networkID"]) }
        }
    }

    public func pendingSwapBalanceRefreshes(_ target: SendBalanceRefreshTarget) async throws -> [SwapBalanceRefresh] {
        try await pool.read { try SwapBalanceRefresh.fetchAll($0, sql: """
            SELECT j.* FROM pendingNativeSwapBalanceJobs j JOIN nativeSwapOrders o ON o.id=j.orderID
            WHERE j.walletID=? AND j.networkID=? ORDER BY COALESCE(o.settledAt,o.signedAt,o.createdAt) DESC,j.orderID,j.side LIMIT 100
            """, arguments: [target.walletID,target.networkID]) }
    }

    func completeSwapBalanceRefreshes(_ jobs: [SwapBalanceRefresh]) async throws {
        try await storageWrite { db in
            for job in jobs {
                // A changed receipt/account while a read was in flight remains pending.
                try db.execute(sql: """
                    INSERT INTO nativeSwapBalanceRefreshes(orderID,side,revision,completedAt)
                    SELECT orderID,side,revision,? FROM nativeSwapBalanceJobs
                    WHERE orderID=? AND side=? AND walletID=? AND accountID=? AND revision=?
                    ON CONFLICT(orderID,side) DO UPDATE SET revision=excluded.revision,completedAt=excluded.completedAt
                    """, arguments: [Date.now.timeIntervalSince1970,job.orderID,job.side,job.walletID,job.accountID,job.revision])
            }
        }
    }

    public func prepareSwapBalanceRefresh(_ job: SwapBalanceRefresh) async throws -> AccountRecord {
        try await storageWrite { db in
            try Self.validateSwapBalanceRefresh(job, db: db)
            guard let account = try AccountRecord.fetchOne(db, key: job.accountID) else { throw StoreError.missingRecord }
            // Targeted discovery must also query a newly received/unlisted token.
            // This does not mark it verified or change explicit Home visibility.
            try db.execute(sql: "INSERT OR IGNORE INTO trackedAssets(accountID,assetID,networkID,addedAt) VALUES(?,?,?,?)",
                arguments: [job.accountID,job.assetID,job.networkID,Date.now.timeIntervalSince1970])
            return account
        }
    }

    static func validateSwapBalanceRefresh(_ job: SwapBalanceRefresh, db: Database) throws {
        guard try Bool.fetchOne(db, sql: """
            SELECT EXISTS(SELECT 1 FROM nativeSwapBalanceJobs WHERE orderID=? AND side=? AND walletID=? AND accountID=? AND revision=?)
            """, arguments: [job.orderID,job.side,job.walletID,job.accountID,job.revision]) == true else { throw StoreError.staleSync }
    }
}

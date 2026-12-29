import Foundation
import GRDB
import OathAnkr

public struct SolanaBridgeCandidate: FetchableRecord, Decodable, Sendable {
    public let accountID, owner, signature: String
    public let slot: Int64
    public let requestedDestination: UInt64?
}

public struct BridgePayout: Sendable {
    public let asset: AssetRecord
    public let recipient, hash, amount: String
    public let blockHash: String?

    public init(asset: AssetRecord, recipient: String, hash: String, amount: String, blockHash: String? = nil) {
        self.asset = asset
        self.recipient = recipient
        self.hash = hash
        self.amount = amount
        self.blockHash = blockHash
    }

    /// EVM native value/trace amounts use 18 decimals, including Arc USDC.
    /// A provider can quote a different representation of that same native coin.
    public func ledgerUnits(isEVM: Bool) throws -> BridgePayout {
        let decimals = isEVM && asset.reference == "native" ? 18 : asset.decimals
        return try scaled(to: decimals)
    }

    public func scaled(to decimals: Int) throws -> BridgePayout {
        return BridgePayout(asset: AssetRecord(id: asset.id, networkID: asset.networkID, reference: asset.reference,
            name: asset.name, symbol: asset.symbol, decimals: decimals), recipient: recipient, hash: hash,
            amount: try HistoryAtomicScale.amount(amount, from: asset.decimals, to: decimals), blockHash: blockHash)
    }
}

extension Schema {
    static func installSolanaBridgeHistory(_ db: Database) throws {
        try db.execute(sql: """
            ALTER TABLE solanaTransactions ADD COLUMN liFiInstruction BOOLEAN;
            ALTER TABLE solanaTransactions ADD COLUMN nextBridgeLookup DOUBLE NOT NULL DEFAULT 0;
            CREATE INDEX solana_unread_instructions ON solanaTransactions(accountID) WHERE liFiInstruction IS NULL;
            CREATE INDEX solana_bridge_lookup ON solanaTransactions(accountID,nextBridgeLookup) WHERE liFiInstruction=1;
            CREATE INDEX wc_solana_history_hash ON walletConnectSolanaSubmissions(accountID,owner,signature);
            CREATE VIEW signedSolanaBridges AS
                SELECT j.accountID,j.owner,j.signature,o.destination
                FROM nativeSwapOrders o JOIN walletConnectSolanaSubmissions j ON j.id=o.id
                    AND j.accountID=o.accountID AND j.walletID=o.walletID
                WHERE o.network='solana' AND o.stage='swap' AND o.source<>o.destination;
            CREATE VIEW eligibleSolanaBridges AS
                SELECT accountID,owner,signature FROM solanaTransactions WHERE liFiInstruction=1
                UNION SELECT accountID,owner,signature FROM signedSolanaBridges;
            CREATE TABLE solanaBridgeReceipts (
                accountID TEXT NOT NULL, owner TEXT NOT NULL, signature TEXT NOT NULL, slot INTEGER NOT NULL,
                inputAssetID TEXT NOT NULL REFERENCES assets(id), spent TEXT NOT NULL, tool TEXT NOT NULL, outcome TEXT NOT NULL,
                outputAssetID TEXT REFERENCES assets(id), recipient TEXT, outputHash TEXT, received TEXT, outputBlockHash TEXT,
                PRIMARY KEY(accountID,owner,signature),
                FOREIGN KEY(accountID,owner,signature) REFERENCES solanaTransactions(accountID,owner,signature) ON DELETE CASCADE
            );
            CREATE INDEX solana_bridge_delivery ON solanaBridgeReceipts(outputHash);
            CREATE TRIGGER recheck_solana_bridge_delivery AFTER UPDATE OF state,blockHash ON transactions
            WHEN OLD.state<>NEW.state OR (OLD.blockHash IS NOT NULL AND NEW.blockHash IS NOT NULL AND OLD.blockHash<>NEW.blockHash)
            BEGIN
                UPDATE solanaTransactions SET nextBridgeLookup=0 WHERE (accountID,owner,signature) IN (
                    SELECT r.accountID,r.owner,r.signature FROM solanaBridgeReceipts r JOIN assets s ON s.id=r.outputAssetID
                    WHERE r.outputHash=NEW.hash AND s.networkID=NEW.networkID
                );
            END;

            CREATE VIEW routedHistoryActivity AS
            WITH bridges AS MATERIALIZED (
                SELECT s.id,s.walletID,s.accountID,s.networkID,s.transactionID,s.assetID,s.timestamp,s.sortTimestamp,
                       r.spent,r.tool,r.outcome,r.outputAssetID,r.recipient,r.outputHash,r.received,
                       asset.networkID AS outputNetworkID, dst.id AS outputAccountID, dt.id AS outputTransactionID,
                       (r.outputAssetID IS NULL OR (asset.historyMetadataSafe=1 AND NOT EXISTS (
                           SELECT 1 FROM tokenHistoryBlocks h WHERE h.networkID=asset.networkID AND h.reference=asset.reference)))
                       AND COALESCE(de.outcome,dt.state,'confirmed')='confirmed'
                       AND (dt.blockHash IS NULL OR r.outputBlockHash IS NULL OR lower(dt.blockHash)=r.outputBlockHash)
                       AND NOT EXISTS (
                           SELECT 1 FROM activity da WHERE da.accountID=dst.id AND da.transactionID=dt.id
                               AND da.assetID=r.outputAssetID AND da.direction='incoming' AND da.amountAtomic<>r.received
                       ) AS payoutValid
                FROM solanaBridgeReceipts r
                JOIN transactions st ON st.networkID='solana' AND st.hash=r.signature AND st.blockHeight=r.slot
                JOIN visibleActivity s ON s.transactionID=st.id AND s.accountID=r.accountID AND s.assetID=r.inputAssetID
                JOIN solanaActivity sa ON sa.activityID=s.id AND sa.owner=r.owner
                JOIN walletAccounts src ON src.id=s.accountID
                LEFT JOIN transactionEvidence se ON se.accountID=s.accountID AND se.transactionID=st.id
                LEFT JOIN assets asset ON asset.id=r.outputAssetID
                LEFT JOIN networks net ON net.id=asset.networkID
                LEFT JOIN walletAccounts dst ON dst.walletID=s.walletID AND dst.networkID=asset.networkID
                    AND (dst.address=r.recipient OR (net.family='evm' AND lower(dst.address)=r.recipient))
                LEFT JOIN transactions dt ON dt.networkID=asset.networkID AND dt.hash=r.outputHash
                LEFT JOIN transactionEvidence de ON de.accountID=dst.id AND de.transactionID=dt.id
                WHERE s.direction='outgoing' AND COALESCE(se.outcome,st.state)='confirmed'
                    AND (length(s.amountAtomic)>length(r.spent) OR (length(s.amountAtomic)=length(r.spent) AND s.amountAtomic>=r.spent))
                    AND sa.owner=COALESCE((SELECT address FROM solanaReceiveAddresses WHERE accountID=src.id AND isSelected=1),src.address)
            )
            SELECT a.*,NULL AS reportedOutputHash,NULL AS outputOwner,NULL AS routeOutcome
            FROM projectedHistoryActivity a
            WHERE NOT EXISTS (SELECT 1 FROM bridges b WHERE b.id=a.id)
              AND NOT EXISTS (SELECT 1 FROM bridges b WHERE b.payoutValid AND b.outputAccountID=a.accountID
                  AND b.outputTransactionID=a.transactionID AND b.outputAssetID=a.assetID
                  AND a.direction IN ('incoming','bridgeIncoming') AND a.amountAtomic=b.received)
            UNION ALL
            SELECT id,walletID,accountID,networkID,transactionID,assetID,
                   CASE WHEN payoutValid AND received IS NOT NULL THEN 'bridge' ELSE 'bridgeOutgoing' END,
                   spent,tool,timestamp,sortTimestamp,
                   CASE WHEN payoutValid THEN outputAssetID END,CASE WHEN payoutValid THEN received END,
                   CASE WHEN payoutValid THEN outputAccountID END,CASE WHEN payoutValid THEN outputTransactionID END,
                   CASE WHEN payoutValid THEN outputNetworkID END,tool,
                   CASE WHEN payoutValid THEN outputHash END,recipient,CASE WHEN payoutValid THEN outcome ELSE 'pending' END
            FROM bridges;
            """)
    }
}

extension OathDatabase {
    /// Inspect a bounded batch of pre-upgrade receipts locally. Only an invoked
    /// LI.FI program or a signed cross-chain order makes a signature eligible for lookup.
    public func solanaBridgeCandidates(walletID: String, signature: String? = nil, limit: Int = 6) async throws -> [SolanaBridgeCandidate] {
        try await storageWrite { db in
            let specific = signature == nil ? "" : " AND s.signature=?"
            var arguments: StatementArguments = [walletID]
            if let signature { arguments += [signature] }
            let unread = try Row.fetchAll(db, sql: """
                SELECT s.accountID,s.owner,s.signature,s.detail FROM solanaTransactions s
                JOIN walletAccounts a ON a.id=s.accountID
                WHERE a.walletID=? AND s.liFiInstruction IS NULL \(specific) LIMIT 32
                """, arguments: arguments)
            for row in unread {
                let owner: String = row["owner"]
                let tx = try JSONDecoder().decode(SolanaTransaction.self, from: row["detail"] as Data)
                let marked = try SolanaDecoding.hasLiFiInstruction(tx, owner: owner)
                try db.execute(sql: "UPDATE solanaTransactions SET liFiInstruction=? WHERE accountID=? AND owner=? AND signature=?",
                               arguments: [marked, row["accountID"] as String, owner, row["signature"] as String])
            }
            let now = Date.now.timeIntervalSince1970
            return try SolanaBridgeCandidate.fetchAll(db, sql: """
                SELECT s.accountID,s.owner,s.signature,t.blockHeight AS slot,
                    (SELECT destination FROM signedSolanaBridges j WHERE j.accountID=s.accountID AND j.owner=s.owner AND j.signature=s.signature LIMIT 1) AS requestedDestination
                FROM eligibleSolanaBridges b JOIN solanaTransactions s USING(accountID,owner,signature)
                JOIN walletAccounts a ON a.id=s.accountID
                JOIN transactions t ON t.networkID='solana' AND t.hash=s.signature
                WHERE a.walletID=? \(specific) AND s.nextBridgeLookup<=? AND t.state='confirmed' AND t.blockHeight IS NOT NULL
                  AND s.owner=COALESCE((SELECT address FROM solanaReceiveAddresses WHERE accountID=a.id AND isSelected=1),a.address)
                ORDER BY s.nextBridgeLookup,t.timestamp DESC LIMIT ?
                """, arguments: arguments + [now, max(1, min(12,limit))])
        }
    }

    public func nextSolanaBridgeLookup(accountID: String, signature: String) async throws -> Date? {
        try await pool.read { db in
            let next = try Double.fetchOne(db, sql: """
                SELECT s.nextBridgeLookup FROM eligibleSolanaBridges b JOIN solanaTransactions s USING(accountID,owner,signature)
                JOIN walletAccounts a ON a.id=s.accountID WHERE s.accountID=? AND s.signature=?
                AND s.owner=COALESCE((SELECT address FROM solanaReceiveAddresses WHERE accountID=a.id AND isSelected=1),a.address)
                AND s.nextBridgeLookup<?
                """, arguments: [accountID,signature,Date.distantFuture.timeIntervalSince1970])
            return next.map(Date.init(timeIntervalSince1970:))
        }
    }

    public func hasIndexedBridgePayout(_ payout: BridgePayout, sourceAccountID: String) async throws -> Bool {
        try await indexedBridgeCredit(payout, sourceAccountID: sourceAccountID)?.amount == payout.amount
    }

    public func indexedBridgeCredit(_ payout: BridgePayout, sourceAccountID: String) async throws -> BridgePayout? {
        try await pool.read { db in
            guard let row = try Row.fetchOne(db, sql: """
                SELECT oath_history_net(a.amountAtomic,a.direction) AS received, t.blockHash
                    FROM transactions t JOIN visibleActivity a ON a.transactionID=t.id
                    JOIN walletAccounts dst ON dst.id=a.accountID JOIN assets token ON token.id=a.assetID
                    JOIN networks n ON n.id=t.networkID AND n.id=dst.networkID AND n.id=token.networkID
                    LEFT JOIN transactionEvidence e ON e.transactionID=t.id AND e.accountID=dst.id
                    LEFT JOIN solanaActivity sol ON sol.activityID=a.id AND n.id='solana'
                    WHERE t.networkID=? AND t.hash=? AND COALESCE(e.outcome,t.state)='confirmed'
                      AND dst.walletID=(SELECT walletID FROM walletAccounts WHERE id=?)
                      -- A Solana account can own multiple derivations. Verify the owner of
                      -- this movement, even if a different address has since been selected.
                      AND CASE WHEN n.id='solana' THEN sol.owner=? AND (sol.owner=dst.address OR EXISTS(
                            SELECT 1 FROM solanaReceiveAddresses r WHERE r.accountID=dst.id AND r.address=sol.owner))
                          ELSE dst.address=? OR (n.family='evm' AND lower(dst.address)=lower(?)) END
                      AND a.direction IN ('incoming','outgoing') AND token.reference=? AND token.decimals=?
                    GROUP BY t.id,dst.id,token.id
                """, arguments: [payout.asset.networkID,payout.hash,sourceAccountID,payout.recipient,payout.recipient,
                                 payout.recipient,payout.asset.reference,payout.asset.decimals]),
                  let actual: String = row["received"], SwapPayoutEvidence.matchesReportedAmount(payout.amount, actual: actual, decimals: payout.asset.decimals)
            else { return nil }
            return BridgePayout(asset: payout.asset, recipient: payout.recipient, hash: payout.hash,
                               amount: actual, blockHash: row["blockHash"])
        }
    }

    public func deferSolanaBridgeLookup(_ candidate: SolanaBridgeCandidate, until: Date) async throws {
        try await storageWrite { db in
            try db.execute(sql: """
                UPDATE solanaTransactions SET nextBridgeLookup=MAX(nextBridgeLookup,?)
                WHERE accountID=? AND owner=? AND signature=?
                """, arguments: [until.timeIntervalSince1970,candidate.accountID,candidate.owner,candidate.signature])
        }
    }

    public func saveSolanaBridge(_ candidate: SolanaBridgeCandidate, sourceReference: String, decimals: Int,
                                 spent: String, tool: String, outcome: String, payout: BridgePayout?) async throws {
        let input = try AtomicAmount(spent)
        guard spent != "0", !tool.isEmpty, tool.utf8.count <= 100,
              ["pending","complete","partial","refunded","failed"].contains(outcome),
              (outcome == "complete" || outcome == "partial") == (payout != nil) else { throw StoreError.invalidValue("bridge receipt") }
        try await storageWrite { db in
            guard let row = try Row.fetchOne(db, sql: """
                SELECT a.assetID,a.amountAtomic FROM transactions t JOIN visibleActivity a ON a.transactionID=t.id
                JOIN solanaActivity s ON s.activityID=a.id JOIN assets token ON token.id=a.assetID
                WHERE t.networkID='solana' AND t.hash=? AND t.blockHeight=? AND t.state='confirmed'
                    AND a.accountID=? AND s.owner=? AND a.direction='outgoing' AND token.reference=? AND token.decimals=?
                """, arguments: [candidate.signature,candidate.slot,candidate.accountID,candidate.owner,sourceReference,decimals]),
                  try AtomicAmount(row["amountAtomic"]) >= input else { throw StoreError.staleSync }
            var outputID: String?
            if let payout {
                _ = try AtomicAmount(payout.amount)
                guard payout.amount != "0", !payout.hash.isEmpty, !payout.recipient.isEmpty, payout.asset.networkID != "solana" else {
                    throw StoreError.invalidValue("bridge payout")
                }
                if let existing = try AssetRecord.fetchOne(db, sql: "SELECT * FROM assets WHERE networkID=? AND reference=?",
                                                          arguments: [payout.asset.networkID,payout.asset.reference]) {
                    guard existing.decimals == payout.asset.decimals else { throw StoreError.invalidValue("bridge token decimals") }
                    outputID = existing.id
                } else {
                    try payout.asset.insert(db)
                    outputID = payout.asset.id
                }
            }
            try db.execute(sql: """
                INSERT INTO solanaBridgeReceipts(accountID,owner,signature,slot,inputAssetID,spent,tool,outcome,outputAssetID,recipient,outputHash,received,outputBlockHash)
                VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?) ON CONFLICT(accountID,owner,signature) DO UPDATE SET
                    slot=excluded.slot,inputAssetID=excluded.inputAssetID,spent=excluded.spent,tool=excluded.tool,outcome=excluded.outcome,
                    outputAssetID=excluded.outputAssetID,recipient=excluded.recipient,outputHash=excluded.outputHash,received=excluded.received,outputBlockHash=excluded.outputBlockHash
                WHERE solanaBridgeReceipts.outcome='pending' OR excluded.outcome<>'pending' OR solanaBridgeReceipts.slot<>excluded.slot
                """, arguments: [candidate.accountID,candidate.owner,candidate.signature,candidate.slot,row["assetID"] as String,
                                 spent,tool,outcome,outputID,payout?.recipient,payout?.hash,payout?.amount,payout?.blockHash])
            try db.execute(sql: """
                UPDATE solanaTransactions SET nextBridgeLookup=MAX(nextBridgeLookup,?)
                WHERE accountID=? AND owner=? AND signature=?
                """, arguments: [outcome == "pending" ? Date.now.addingTimeInterval(30).timeIntervalSince1970 : Date.distantFuture.timeIntervalSince1970,
                                 candidate.accountID,candidate.owner,candidate.signature])
        }
    }
}

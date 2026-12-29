import GRDB
import OathAnkr

/// SQLite SUM converts large token quantities to floating point. Net the indexed
/// wallet movements as signed decimal integers, including refunds and split fills.
struct HistoryNetAmount: DatabaseAggregate {
    static let function = DatabaseFunction("oath_history_net", argumentCount: 2, pure: true, aggregate: Self.self)
    private var total = "0"

    mutating func step(_ values: [DatabaseValue]) throws {
        guard let amount = String.fromDatabaseValue(values[0]),
              let direction = String.fromDatabaseValue(values[1]) else { throw StoreError.invalidValue("swap movement") }
        try Validation.amount(amount)
        total = StellarIdentity.sum(total, direction == "outgoing" ? "-" + amount : amount)
    }

    func finalize() -> (any DatabaseValueConvertible)? { total }
}

extension Schema {
    static func installLiFiReceiptHistory(_ db: Database) throws {
        for name in ["validHistorySwaps", "validHistoryBridges"] {
            guard let sql = try String.fetchOne(db, sql: "SELECT sql FROM sqlite_master WHERE name=?", arguments: [name]) else {
                throw StoreError.invalidValue("missing history projection")
            }
            try db.execute(sql: "DROP VIEW \(name)")
            try db.execute(sql: sql.replacingOccurrences(of: "c.version IN (4,5,6)", with: "c.version IN (4,5,6,7)"))
        }
    }

    // Native deposits use the send journal. WalletConnect signers keep their
    // separate owner, and only native sends have a local activity to reconcile.
    static let signedNativeSwapOrdersSQL = """
            CREATE VIEW signedNativeSwapOrders AS
            SELECT o.*, COALESCE(t.hash, sol.signature, btc.hash, xlm.hash, sui.hash, tron.hash) AS hash,
                   COALESCE(t.state, sol.state, btc.state, xlm.state, sui.state, tron.state) AS chainState,
                   CASE WHEN s.networkID='solana' AND t.hash IS NOT NULL THEN s.senderAddress
                        ELSE sol.owner END AS solanaOwner,
                   CASE WHEN s.networkID='solana' THEN s.accountID||':'||s.senderAddress||':'||t.hash||':'||asset.reference
                        WHEN s.networkID IN ('bitcoin','bitcoincash','dogecoin','litecoin') THEN s.accountID||':'||t.id
                        ELSE s.accountID||':'||t.hash||':'||asset.reference END AS localActivityID
            FROM nativeSwapOrders o
            LEFT JOIN sends s ON s.id=o.id AND s.accountID=o.accountID AND s.walletID=o.walletID AND s.networkID=o.network
            LEFT JOIN assets asset ON asset.id=s.assetID
            LEFT JOIN transactions t ON t.id=s.transactionID AND t.networkID=o.network
            LEFT JOIN walletConnectSolanaSubmissions sol ON sol.id=o.id AND sol.accountID=o.accountID AND sol.walletID=o.walletID
            LEFT JOIN walletConnectBitcoinSubmissions btc ON btc.id=o.id AND btc.accountID=o.accountID AND btc.walletID=o.walletID
            LEFT JOIN walletConnectStellarSubmissions xlm ON xlm.id=o.id AND xlm.accountID=o.accountID AND xlm.walletID=o.walletID
            LEFT JOIN walletConnectSuiSubmissions sui ON sui.id=o.id AND sui.accountID=o.accountID AND sui.walletID=o.walletID
            LEFT JOIN nativeSwapTronSubmissions tron ON tron.id=o.id
            WHERE COALESCE(t.hash,sol.signature,btc.hash,xlm.hash,sui.hash,tron.hash) IS NOT NULL;
            """

    static func installExecutedSwapHistory(_ db: Database) throws {
        // v112 pointed orders at the 4.1.2 compatibility mirror, which omits
        // newer chains. Deferred FK checks preserve signed Tron children while
        // replacing their parent in the same migration transaction.
        try db.execute(sql: """
            CREATE TEMP TABLE previousSwapOrders AS SELECT * FROM nativeSwapOrders;
            DROP TABLE nativeSwapOrders;
            CREATE TABLE nativeSwapOrders (
                id TEXT PRIMARY KEY NOT NULL, walletID TEXT NOT NULL REFERENCES wallets(id) ON DELETE CASCADE,
                accountID TEXT NOT NULL, network TEXT NOT NULL, source INTEGER NOT NULL, destination INTEGER NOT NULL,
                tool TEXT NOT NULL, stage TEXT NOT NULL, pay TEXT NOT NULL, receive TEXT NOT NULL,
                createdAt DOUBLE NOT NULL, outcome TEXT NOT NULL DEFAULT 'pending',
                payReference TEXT, receiveReference TEXT, recipientAccountID TEXT,
                FOREIGN KEY(accountID,walletID) REFERENCES walletAccounts(id,walletID) ON DELETE CASCADE
            );
            INSERT INTO nativeSwapOrders(id,walletID,accountID,network,source,destination,tool,stage,pay,receive,createdAt,outcome)
                SELECT id,walletID,accountID,network,source,destination,tool,stage,pay,receive,createdAt,outcome FROM previousSwapOrders;
            DROP TABLE previousSwapOrders;
            CREATE INDEX nativeSwapOrders_wallet ON nativeSwapOrders(walletID,createdAt DESC);
            CREATE INDEX nativeSwapOrders_account ON nativeSwapOrders(accountID,walletID);

            \(signedNativeSwapOrdersSQL)

            CREATE VIEW walletSwapHistoryActivity AS
            WITH orders AS (
                SELECT o.*, t.id AS txID, dst.id AS recipientID
                FROM signedNativeSwapOrders o
                JOIN transactions t ON t.networkID=o.network AND t.hash=o.hash
                JOIN walletAccounts dst ON dst.id=COALESCE(o.recipientAccountID,o.accountID)
                    AND dst.networkID=o.network AND dst.walletID=o.walletID
                WHERE o.stage='swap' AND o.source=o.destination AND o.network<>'bitcoin'
                    AND o.outcome IN ('pending','complete') AND t.state='confirmed'
                    AND NOT EXISTS (SELECT 1 FROM transactionEvidence e WHERE e.transactionID=t.id
                        AND e.accountID IN (o.accountID,dst.id) AND e.outcome<>'confirmed')
                    AND NOT EXISTS (SELECT 1 FROM validHistorySwaps v WHERE v.accountID=o.accountID AND v.transactionID=t.id)
                    AND NOT EXISTS (SELECT 1 FROM validHistoryBridges v WHERE v.accountID=o.accountID AND v.transactionID=t.id)
            ), movements AS (
                SELECT o.id AS orderID,a.*,s.reference,s.symbol
                FROM orders o JOIN visibleActivity a ON a.transactionID=o.txID AND a.walletID=o.walletID
                    AND a.accountID IN (o.accountID,o.recipientID)
                JOIN assets s ON s.id=a.assetID
                WHERE a.id IS NOT o.localActivityID AND a.direction IN ('outgoing','incoming') AND a.amountAtomic<>'0'
                    AND (o.network<>'solana' OR EXISTS (SELECT 1 FROM solanaActivity sa WHERE sa.activityID=a.id
                         AND sa.owner=CASE WHEN a.accountID=o.accountID THEN o.solanaOwner
                             ELSE (SELECT address FROM walletAccounts WHERE id=a.accountID) END))
            ), balances AS (
                SELECT orderID,accountID,assetID,reference,symbol,MIN(id) AS rowID,
                       oath_history_net(amountAtomic,direction) AS net
                FROM movements GROUP BY orderID,accountID,assetID
            ), pairs AS (
                SELECT o.walletID,o.accountID,o.network,o.txID,o.hash,o.localActivityID,o.recipientID,o.solanaOwner,o.id AS orderID,
                       pay.assetID AS inputID,pay.rowID,substr(pay.net,2) AS spent,
                       recv.assetID AS outputID,recv.net AS received
                FROM orders o JOIN balances pay ON pay.orderID=o.id AND pay.accountID=o.accountID AND pay.net LIKE '-%'
                JOIN balances recv ON recv.orderID=o.id AND recv.accountID=o.recipientID
                    AND recv.net NOT LIKE '-%' AND recv.net<>'0' AND recv.assetID<>pay.assetID
                WHERE CASE WHEN o.payReference IS NULL THEN pay.symbol=o.pay COLLATE NOCASE ELSE pay.reference=o.payReference END
                    AND CASE WHEN o.receiveReference IS NULL THEN recv.symbol=o.receive COLLATE NOCASE ELSE recv.reference=o.receiveReference END
            ), settled AS (
                SELECT * FROM pairs GROUP BY walletID,accountID,txID HAVING COUNT(*)=1
            ), members AS (
                SELECT m.id FROM settled s JOIN movements m ON m.orderID=s.orderID
                    AND ((m.accountID=s.accountID AND m.assetID=s.inputID) OR (m.accountID=s.recipientID AND m.assetID=s.outputID))
                UNION SELECT localActivityID FROM settled WHERE localActivityID IS NOT NULL
                UNION SELECT a.id FROM settled s JOIN activity a ON a.transactionID=s.txID AND a.accountID=s.accountID
                    JOIN assets token ON token.id=a.assetID WHERE token.reference='native' AND a.amountAtomic='0'
                    AND (s.network<>'solana' OR EXISTS (SELECT 1 FROM solanaActivity sa WHERE sa.activityID=a.id AND sa.owner=s.solanaOwner))
            )
            SELECT a.* FROM routedHistoryActivity a WHERE a.id NOT IN (SELECT id FROM members)
            UNION ALL
            SELECT CASE WHEN net.family='evm' THEN 'swap:'||s.accountID||':'||s.network||':'||lower(s.hash) ELSE a.id END,
                   s.walletID,s.accountID,s.network,s.txID,s.inputID,'swap',s.spent,'',a.timestamp,a.sortTimestamp,
                   s.outputID,s.received,s.recipientID,s.txID,s.network,NULL,NULL,NULL,NULL
            FROM settled s JOIN activity a ON a.id=s.rowID JOIN networks net ON net.id=s.network;
            """)
        try HomeReadIndex.indexUncoveredRelationships(db)
    }
}

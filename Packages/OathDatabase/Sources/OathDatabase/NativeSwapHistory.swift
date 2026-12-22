import Foundation
import GRDB

enum HistoryAtomicScale {
    static func amount(_ amount: String, from: Int, to: Int) throws -> String {
        try Validation.amount(amount)
        guard (0...255).contains(from), (0...255).contains(to) else { throw StoreError.invalidValue("swap precision") }
        if amount == "0" || from == to { return amount }
        if to > from { return amount + String(repeating: "0", count: to - from) }
        let places = from - to
        guard amount.count > places, amount.suffix(places).allSatisfy({ $0 == "0" }) else {
            throw StoreError.invalidValue("inexact swap amount")
        }
        return String(amount.dropLast(places))
    }

    static let function = DatabaseFunction("oath_history_scale", argumentCount: 3, pure: true) { values in
        guard let amount = String.fromDatabaseValue(values[0]), let from = Int.fromDatabaseValue(values[1]),
              let to = Int.fromDatabaseValue(values[2]) else { return nil }
        return try Self.amount(amount, from: from, to: to)
    }
}

/// Join the wallet's signed intent to its verified settlement. Router events are
/// useful for imported history, but are not a cross-chain transaction identity.
extension Schema {
    static func installNativeSwapHistory(_ db: Database) throws {
        guard let previous = try String.fetchOne(db, sql: "SELECT sql FROM sqlite_master WHERE name='walletSwapHistoryActivity'") else {
            throw StoreError.invalidValue("missing swap history")
        }
        try db.execute(sql: "DROP VIEW walletSwapHistoryActivity")
        try db.execute(sql: previous.replacingOccurrences(of: "CREATE VIEW walletSwapHistoryActivity", with: "CREATE VIEW indexedSwapHistoryActivity"))
        // Older settled orders already contain verified evidence. Make their
        // asset identity readable even before the destination index catches up.
        for data in try Data.fetchAll(db, sql: "SELECT payout FROM nativeSwapOrders WHERE payout IS NOT NULL") {
            try OathDatabase.storeSwapPayoutAsset(JSONDecoder().decode(NativeSwapPayout.self, from: data), db: db)
        }
        let ctes = nativeSwapHistoryCTEs(walletScoped: false)
        try db.execute(sql: "CREATE VIEW nativeSwapHistoryGroups AS " + ctes + "SELECT * FROM groups")
        try db.execute(sql: "CREATE VIEW nativeSwapHistoryMembers AS " + ctes + "SELECT * FROM members")
        try db.execute(sql: "CREATE VIEW walletSwapHistoryActivity AS " + ctes + nativeSwapActivitySQL(over: "indexedSwapHistoryActivity"))
    }

    // The asset query needs the same membership as the grouped rows. Sharing
    // these CTEs lets SQLite compute route membership once in that read.
    static func nativeSwapHistoryCTEs(walletScoped: Bool, groupScoped: Bool = false) -> String {
        let actions = """
            WITH signed AS (
                SELECT o.*,COALESCE(o.routeID,o.id) AS groupID,t.id AS txID,t.timestamp AS txTime,
                       COALESCE(e.outcome,t.state) AS txState,
                       json_extract(CAST(o.receiptDetails AS TEXT),'$.amount') AS signedAmount,
                       json_extract(CAST(o.payout AS TEXT),'$.network') AS payoutNetwork,
                       json_extract(CAST(o.payout AS TEXT),'$.reference') AS payoutReference,
                       CASE WHEN json_extract(CAST(o.payout AS TEXT),'$.reference')='native' AND payoutChain.family='evm'
                           THEN 18 ELSE json_extract(CAST(o.payout AS TEXT),'$.decimals') END AS payoutDecimals,
                       oath_history_scale(json_extract(CAST(o.payout AS TEXT),'$.amount'),json_extract(CAST(o.payout AS TEXT),'$.decimals'),
                           CASE WHEN json_extract(CAST(o.payout AS TEXT),'$.reference')='native' AND payoutChain.family='evm'
                             THEN 18 ELSE json_extract(CAST(o.payout AS TEXT),'$.decimals') END) AS payoutAmount,
                       json_extract(CAST(o.payout AS TEXT),'$.hash') AS payoutHash
                FROM signedNativeSwapOrders o JOIN transactions t ON t.networkID=o.network AND t.hash=o.hash
                JOIN walletAccounts owner ON owner.id=o.accountID AND owner.walletID=o.walletID AND owner.networkID=o.network
                LEFT JOIN transactionEvidence e ON e.accountID=o.accountID AND e.transactionID=t.id
                LEFT JOIN networks payoutChain ON payoutChain.id=json_extract(CAST(o.payout AS TEXT),'$.network')
                WHERE o.stage='swap' \(walletScoped ? "AND o.walletID=?" : "")
                \(groupScoped ? "AND COALESCE(o.routeID,o.id)=?" : "")
            ), inputs AS (
                SELECT o.*,asset.id AS inputID,
                    oath_history_scale(o.signedAmount,json_extract(CAST(o.receiptDetails AS TEXT),'$.decimals'),asset.decimals) AS scaledSignedAmount,
                    (SELECT oath_history_net(a.amountAtomic,a.direction) FROM visibleActivity a
                     WHERE a.accountID=o.accountID AND a.transactionID=o.txID AND a.assetID=asset.id
                       AND a.direction IN ('incoming','outgoing') AND
                       (a.id IS NOT o.localActivityID OR NOT EXISTS(SELECT 1 FROM visibleActivity observed
                           WHERE observed.accountID=o.accountID AND observed.transactionID=o.txID
                             AND observed.assetID=asset.id AND observed.id IS NOT o.localActivityID))) AS inputNet
                FROM signed o JOIN assets asset ON asset.networkID=o.network
                  AND CASE WHEN o.payReference IS NOT NULL THEN asset.reference=o.payReference
                      ELSE asset.symbol=o.pay COLLATE NOCASE AND
                          (SELECT COUNT(*) FROM assets candidate WHERE candidate.networkID=o.network AND candidate.symbol=o.pay COLLATE NOCASE)=1 END
                WHERE EXISTS(SELECT 1 FROM visibleActivity a WHERE a.accountID=o.accountID AND a.transactionID=o.txID AND a.assetID=asset.id)
                  AND (o.network<>'solana' OR o.solanaOwner=COALESCE(
                      (SELECT address FROM solanaReceiveAddresses WHERE accountID=o.accountID AND isSelected=1),
                      (SELECT address FROM walletAccounts WHERE id=o.accountID)))
            )
            SELECT o.*,CASE WHEN inputNet LIKE '-%' THEN substr(inputNet,2)
                       WHEN txState<>'confirmed' THEN scaledSignedAmount END AS spent,
                   output.id AS outputID,dst.id AS outputAccountID,COALESCE(json_extract(CAST(o.payout AS TEXT),'$.recipient'),dst.address) AS outputOwner,dt.id AS outputTxID,
                   CASE WHEN o.outcome IN ('complete','partial','refunded') AND output.id IS NOT NULL AND dst.id IS NOT NULL
                     AND output.decimals=o.payoutDecimals AND o.payoutAmount<>'0'
                     AND (dst.networkID<>'solana' OR COALESCE(json_extract(CAST(o.payout AS TEXT),'$.recipient'),dst.address)=
                         COALESCE((SELECT address FROM solanaReceiveAddresses WHERE accountID=dst.id AND isSelected=1),dst.address))
                     AND output.historyMetadataSafe=1 AND NOT EXISTS(SELECT 1 FROM tokenHistoryBlocks b
                         WHERE b.networkID=output.networkID AND b.reference=output.reference)
                     AND COALESCE(de.outcome,dt.state,'confirmed')='confirmed'
                     AND (NOT EXISTS(SELECT 1 FROM visibleActivity a WHERE a.accountID=dst.id AND a.transactionID=dt.id AND a.assetID=output.id)
                          OR (SELECT oath_history_net(a.amountAtomic,a.direction) FROM visibleActivity a
                              WHERE a.accountID=dst.id AND a.transactionID=dt.id AND a.assetID=output.id
                                AND a.direction IN ('incoming','outgoing') AND a.id IS NOT o.localActivityID)=o.payoutAmount)
                   THEN 1 ELSE 0 END AS payoutValid
            FROM inputs o LEFT JOIN assets output ON output.networkID=o.payoutNetwork AND output.reference=o.payoutReference
            LEFT JOIN walletAccounts dst ON dst.walletID=o.walletID AND dst.networkID=o.payoutNetwork
                AND dst.id=CASE WHEN o.outcome='refunded' AND o.payoutNetwork=o.network THEN o.accountID
                    ELSE COALESCE(o.recipientAccountID,CASE WHEN o.payoutNetwork=o.network THEN o.accountID
                        ELSE (SELECT MIN(id) FROM walletAccounts candidate WHERE candidate.walletID=o.walletID
                              AND candidate.networkID=o.payoutNetwork HAVING COUNT(*)=1) END) END
            LEFT JOIN transactions dt ON dt.networkID=o.payoutNetwork AND dt.hash=o.payoutHash
            LEFT JOIN transactionEvidence de ON de.accountID=dst.id AND de.transactionID=dt.id
            """
        let groups = """
            SELECT first.*,last.id AS lastID,last.payoutValid AS hasPayout,last.outputID AS finalAssetID,
                   last.outputAccountID AS finalAccountID,last.outputOwner AS finalOwner,last.outputTxID AS finalTxID,
                   last.payoutNetwork AS finalNetwork,last.payoutHash AS finalHash,last.payoutAmount AS received,
                   CASE WHEN first.source<>last.destination OR first.network<>last.network THEN first.tool END AS bridge,
                   CASE WHEN first.txState IN ('failed','canceled','replaced','reorged') THEN first.txState
                        WHEN last.payoutValid=1 AND (r.id IS NULL OR r.state IN ('completed','partial','refunded') OR
                          (last.payoutNetwork=json_extract(CAST(r.receiptDetails AS TEXT),'$.destinationAsset.network') AND
                           last.payoutReference=json_extract(CAST(r.receiptDetails AS TEXT),'$.destinationAsset.reference')))
                          THEN CASE WHEN r.state IN ('partial','refunded') THEN r.state ELSE last.outcome END
                        WHEN r.state='failed' OR last.outcome='failed' THEN 'failed'
                        ELSE 'pending' END AS historyOutcome
            FROM actions first
            JOIN actions last ON last.groupID=first.groupID AND last.walletID=first.walletID
            LEFT JOIN nativeSwapRoutes r ON r.id=first.routeID AND r.walletID=first.walletID
            WHERE first.spent IS NOT NULL AND first.spent<>'0'
              AND (first.source<>first.destination OR first.network<>last.network OR first.payoutValid=1 OR first.txState<>'confirmed')
              AND NOT EXISTS(SELECT 1 FROM signedNativeSwapOrders earlier WHERE earlier.walletID=first.walletID
                  AND COALESCE(earlier.routeID,earlier.id)=first.groupID AND earlier.stage='swap'
                  AND (COALESCE(earlier.routeLeg,0),earlier.createdAt,earlier.id)<(COALESCE(first.routeLeg,0),first.createdAt,first.id))
              AND NOT EXISTS(SELECT 1 FROM signedNativeSwapOrders later WHERE later.walletID=last.walletID
                  AND COALESCE(later.routeID,later.id)=last.groupID AND later.stage='swap'
                  AND (COALESCE(later.routeLeg,0),later.createdAt,later.id)>(COALESCE(last.routeLeg,0),last.createdAt,last.id))
              AND NOT EXISTS(SELECT 1 FROM signedNativeSwapOrders other WHERE other.walletID=first.walletID
                  AND other.accountID=first.accountID AND other.network=first.network AND other.hash=first.hash
                  AND COALESCE(other.routeID,other.id)<>first.groupID AND other.stage='swap')
            """
        let members = """
            SELECT DISTINCT g.groupID,g.walletID,a.accountID,a.transactionID,a.assetID,'source' AS role
            FROM groups g JOIN actions o ON o.groupID=g.groupID AND o.walletID=g.walletID
            JOIN visibleActivity a ON a.accountID=o.accountID AND a.transactionID=o.txID
            JOIN assets s ON s.id=a.assetID WHERE a.assetID=o.inputID OR s.reference='native'
            UNION
            SELECT g.groupID,g.walletID,o.outputAccountID,o.outputTxID,o.outputID,'payout'
            FROM groups g JOIN actions o ON o.groupID=g.groupID AND o.walletID=g.walletID
            WHERE o.payoutValid=1 AND o.outputTxID IS NOT NULL
            UNION
            SELECT g.groupID,g.walletID,o.accountID,t.id,a.assetID,'approval'
            FROM groups g JOIN signedNativeSwapOrders o ON o.routeID=g.routeID AND o.walletID=g.walletID
            JOIN transactions t ON t.networkID=o.network AND t.hash=o.hash
            JOIN visibleActivity a ON a.accountID=o.accountID AND a.transactionID=t.id
            JOIN assets s ON s.id=a.assetID WHERE o.stage IN ('approve','resetAllowance') AND a.amountAtomic='0' AND s.reference='native'
            UNION
            SELECT g.groupID,g.walletID,e.accountID,e.transactionID,a.assetID,'replacement'
            FROM groups g JOIN actions o ON o.groupID=g.groupID AND o.walletID=g.walletID
            JOIN transactionEvidence e ON e.accountID=o.outputAccountID AND e.replacementHash=o.payoutHash AND e.outcome='replaced'
            JOIN transactions t ON t.id=e.transactionID AND t.networkID=o.payoutNetwork
            JOIN visibleActivity a ON a.accountID=e.accountID AND a.transactionID=t.id AND a.assetID=o.outputID
            WHERE o.payoutValid=1 AND o.payoutNetwork='bitcoin' AND t.state<>'confirmed'
                AND a.direction='incoming' AND a.amountAtomic=o.payoutAmount
            """
        // Shared materialized CTEs prevent SQLite expanding the same route and
        // ledger joins once per member branch and once per visible activity row.
        return "WITH actions AS MATERIALIZED (\(actions)), groups AS MATERIALIZED (\(groups)), members AS MATERIALIZED (\(members)) "
    }

    static func nativeSwapActivitySQL(over ledger: String) -> String {
        """
            SELECT a.* FROM \(ledger) a WHERE NOT EXISTS (
                SELECT 1 FROM members m WHERE m.walletID=a.walletID
                    AND ((m.accountID=a.accountID AND m.transactionID=a.transactionID AND m.assetID=a.assetID)
                      OR (m.accountID=a.outputAccountID AND m.transactionID=a.outputTransactionID AND m.assetID=a.outputAssetID)))
            UNION ALL
            SELECT 'exchange:'||g.groupID,g.walletID,g.accountID,g.network,g.txID,g.inputID,
                   CASE WHEN g.bridge IS NULL THEN 'swap' WHEN g.hasPayout=1 THEN 'bridge' ELSE 'bridgeOutgoing' END,
                   g.spent,g.tool,g.txTime,COALESCE((SELECT MAX(sortTimestamp) FROM activity a WHERE a.transactionID=g.txID AND a.accountID=g.accountID),g.txTime),
                   CASE WHEN g.hasPayout=1 THEN g.finalAssetID END,CASE WHEN g.hasPayout=1 THEN g.received END,
                   CASE WHEN g.hasPayout=1 THEN g.finalAccountID END,CASE WHEN g.hasPayout=1 THEN g.finalTxID END,
                   CASE WHEN g.hasPayout=1 THEN g.finalNetwork END,g.bridge,
                   CASE WHEN g.hasPayout=1 THEN g.finalHash END,CASE WHEN g.hasPayout=1 THEN g.finalOwner END,g.historyOutcome
            FROM groups g
            """
    }
}

extension OathDatabase {
    static func storeSwapPayoutAsset(_ payout: NativeSwapPayout, db: Database) throws {
        let family = try String.fetchOne(db, sql: "SELECT family FROM networks WHERE id=?", arguments: [payout.network])
        let decimals = payout.reference == "native" && family == "evm" ? 18 : payout.decimals
        if let existing = try AssetRecord.fetchOne(db, sql: "SELECT * FROM assets WHERE networkID=? AND reference=?", arguments: [payout.network,payout.reference]) {
            guard existing.decimals == decimals else { throw StoreError.invalidValue("swap payout precision") }
        } else {
            try AssetRecord(id: payout.network + ":" + payout.reference, networkID: payout.network, reference: payout.reference,
                            name: payout.symbol, symbol: payout.symbol, decimals: decimals).insert(db)
        }
    }
}

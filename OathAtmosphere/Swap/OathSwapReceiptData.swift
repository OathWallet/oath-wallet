import OathDatabase
import Foundation

extension OathSwapAsset {
    func receiptAsset(currency: String, rate: Decimal?) -> NativeSwapReceiptAsset {
        .init(network: network.chain.id, reference: walletReference, symbol: symbol, decimals: token.decimals,
              unitPrice: unitPrice(currency: currency, exchangeRate: rate))
    }
}

enum OathSwapReceiptData {
    static func payoutPrice(_ payout: NativeSwapPayout?, snapshot: WalletSnapshot?, currency: String) -> Decimal? {
        guard let payout, let snapshot, snapshot.currency == currency else { return nil }
        return snapshot.holdings.first {
            $0.networkID == payout.network && $0.reference == payout.reference && $0.decimals == payout.decimals
        }?.price.flatMap { Decimal(string: $0, locale: Locale(identifier: "en_US_POSIX")) }
    }
    /// Pending transaction rows may contain fee estimates. Only a final indexed transaction
    /// supplies an actual paid fee; transactionDetails also resolves non-native Celo fee assets.
    static func fees(_ orders: [NativeSwapOrder], database: OathDatabase, currency: String) async throws -> OathSwapReceiptFeeTotal? {
        guard !orders.isEmpty, orders.allSatisfy({ ["confirmed", "failed"].contains($0.chainState) }) else { return nil }
        var fees: [OathSwapReceiptPaidFee] = []
        for order in orders {
            guard let id = order.transactionID,
                  let detail = try await database.transactionDetails(accountID: order.accountID, transactionID: id, currency: currency),
                  ["confirmed", "failed"].contains(detail.state), let asset = detail.feeAsset, let amount = detail.transaction.feeAtomic,
                  OathSendAmount.units(amount, decimals: asset.decimals) != nil else { return nil }
            fees.append(.init(id: order.network + ":" + id, asset: .init(network: asset.networkID, reference: asset.reference,
                symbol: asset.symbol, decimals: asset.decimals), amount: amount, fiat: detail.feeFiatValue))
        }
        guard let total = OathSwapReceiptFeeTotal(fees) else { throw StoreError.invalidValue("swap receipt fee total") }
        return total
    }

    static func payoutURL(_ payout: NativeSwapPayout?) -> URL? {
        guard let payout, payout.hash != String(repeating: "0", count: 64) else { return nil }
        return OathImportChain(rawValue: payout.network)?.transactionExplorerURL(hash: payout.hash)
    }
}

import Foundation
import OathAnkr
import OathBitcoin
import OathDatabase

/// An outbound can arrive after a restart or after a pool closes. Resolve the
/// original asset on the wallet's supported networks without fetching a new route.
extension OathThorchainSwap {
    @MainActor static func payout(_ order: NativeSwapOrder, database: OathDatabase,
                                  accounts: [AccountRecord], client: ThorchainClient,
                                  confirm: (BridgePayout, OathSwapNetwork) async throws -> BridgePayout?)
        async throws -> (payout: NativeSwapPayout?, refund: Bool) {
        guard order.tool == OathThorchainSwap.tool, order.stage == "swap", order.chainState == "confirmed",
              let details = order.receiptDetails, let from = details.sourceAsset, let to = details.destinationAsset,
              from.network == order.network, from.reference == order.payReference, to.reference == order.receiveReference,
              let pay = OathThorchainSwap.Asset(network: from.network, id: order.source, reference: from.reference, decimals: from.decimals),
              let receive = OathThorchainSwap.Asset(network: to.network, id: order.destination, reference: to.reference, decimals: to.decimals),
              let sender = accounts.first(where: { $0.id == order.accountID && $0.walletID == order.walletID && $0.networkID == from.network }),
              let recipient = accounts.first(where: { $0.id == (order.recipientAccountID ?? order.accountID) && $0.walletID == order.walletID && $0.networkID == to.network })
        else { return (nil, false) }
        let refundAddress: String
        if pay.utxo {
            guard let plan = try await database.bitcoinSendPlan(sendID: order.id), plan.chain.rawValue == from.network,
                  let first = plan.coins.first, first.accountID == order.accountID else { return (nil, false) }
            refundAddress = first.address.address
        } else if from.network == "solana" {
            // The selected derivation can change while the outbound is pending.
            guard let plan = try await database.solanaSendPlan(sendID: order.id), plan.network == .mainnet,
                  plan.reference == from.reference, String(plan.amount) == details.amount else { return (nil, false) }
            refundAddress = plan.sender
        } else { refundAddress = sender.address }
        let status = try await client.nativeSwapStatus(hash: order.hash)
        guard let delivery = try OathThorchainSwap.delivery(status, hash: order.hash, pay: pay, receive: receive,
            sender: refundAddress, recipient: recipient.address, input: details.amount) else {
            let refund = status["planned_out_txs"].array?.contains {
                $0["refund"] == .bool(true) && $0["to_address"].string.map(pay.address) == pay.address(refundAddress)
            } == true
            return (nil, refund)
        }
        let received = delivery.refund ? from : to
        let chainID = delivery.refund ? order.source : order.destination
        guard let network = OathThorchainSwap.catalogNetworks.first(where: { $0.id == chainID && $0.chain.id == received.network })
        else { return (nil, delivery.refund) }
        let hash = OathSwapSettlementIdentity.hash(delivery.hash, network: received.network, evm: network.chain.isEVM)
        guard network.chain == .thorchain || network.chain.transactionExplorerURL(hash: hash) != nil else { throw OathSwapFailure.changed }
        let asset = AssetRecord(id: received.network + ":" + received.reference, networkID: received.network,
            reference: received.reference, name: received.symbol, symbol: received.symbol, decimals: received.decimals)
        let address = delivery.refund ? refundAddress : recipient.address
        let credit = BridgePayout(asset: asset, recipient: network.addressKey(address), hash: hash, amount: delivery.amount)
        // The finalized THORNode outbound is the receiving ledger for a native
        // bank credit. Such transfers can have a blank protocol transaction ID.
        if network.chain == .thorchain { return (NativeSwapPayout(credit), delivery.refund) }
        if let chain = UTXONetwork(rawValue: received.network),
           try await database.confirmedBitcoinSwapCredit(accountID: delivery.refund ? sender.id : recipient.id,
               network: chain, hash: hash, recipient: address, amount: delivery.amount) {
            return (NativeSwapPayout(credit), delivery.refund)
        }
        guard let actual = try await confirm(credit, network),
              actual.asset.networkID == asset.networkID, actual.asset.reference == asset.reference,
              actual.asset.decimals == asset.decimals, actual.recipient == credit.recipient,
              actual.hash == credit.hash, actual.amount == credit.amount else { return (nil, delivery.refund) }
        return (NativeSwapPayout(actual), delivery.refund)
    }
}

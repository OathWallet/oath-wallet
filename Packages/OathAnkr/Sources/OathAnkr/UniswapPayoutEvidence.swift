import Foundation

extension EVMHistoryEvidence {
    private static func uniswapTopicAddress(_ value: String) -> String? {
        guard value.count == 66, value.lowercased().hasPrefix("0x" + String(repeating: "0", count: 24)) else { return nil }
        return try? EVMSendIdentity.address("0x" + value.suffix(40))
    }
    /// Only used for a locally signed Uniswap order. Amounts come from confirmed
    /// movements, never the quote. Missing indexing/tracing is an unknown outcome.
    public func uniswapPayout(hash: String, chainID: UInt64, sender: String, recipient: String,
                             reference: String, wrapped: String? = nil, kind: String = "swap") throws -> String? {
        let tx = transaction, r = receipt
        let sender = try EVMSendIdentity.address(sender), owner = try EVMSendIdentity.address(recipient)
        guard hash.count == 66, tx["hash"].string?.lowercased() == hash.lowercased(),
              r["transactionHash"].string?.lowercased() == hash.lowercased(), r["status"].string == "0x1",
              let block = r["blockHash"].string?.lowercased(), block.count == 66,
              tx["blockHash"].string?.lowercased() == block,
              tx["from"].string?.lowercased() == sender, r["from"].string?.lowercased() == sender,
              let target = tx["to"].string?.lowercased(), target == r["to"].string?.lowercased(),
              let logs = r["logs"].array, logs.count <= 2048 else { return nil }
        if let raw = tx["chainId"].string, try AnkrQuantity.decimal(raw) != String(chainID) { return nil }
        var credits = "0", debits = "0", wrapping = "0", seen: [String: SolanaJSON] = [:]
        let transferEmitter = Self.payoutTransferEmitter(reference: reference, chainID: chainID)
        let wrapped = wrapped?.lowercased()
        let isWrap = kind == "wrap" && target == wrapped && reference.lowercased() == wrapped && sender == owner && tx["input"].string == "0xd0e30db0"
        let isUnwrap = try kind == "unwrap" && target == wrapped && reference == "native" && sender == owner &&
            tx["input"].string?.hasPrefix("0x2e1a7d4d") == true && tx["input"].string?.count == 74 &&
            (try AnkrQuantity.decimal(tx["value"].string ?? "")) == "0"
        for log in logs {
            guard log["removed"] != .bool(true), log["transactionHash"].string?.lowercased() == hash.lowercased(),
                  log["blockHash"].string?.lowercased() == block, let rawIndex = log["logIndex"].string else { return nil }
            let index = try AnkrQuantity.decimal(rawIndex)
            if let previous = seen[index] { guard previous == log else { return nil }; continue }
            seen[index] = log
            let address = log["address"].string?.lowercased(), topics = log["topics"].array?.compactMap(\.string) ?? []
            guard let raw = log["data"].string, raw.count == 66 else { continue }
            if let transferEmitter, address == transferEmitter, topics.count == 3, topics[0] == EVMHistorySwap.transferTopic {
                let amount = try AnkrQuantity.decimal(raw)
                if Self.uniswapTopicAddress(topics[1]) == owner { debits = try EVMSendAmount.add(debits, amount) }
                if Self.uniswapTopicAddress(topics[2]) == owner { credits = try EVMSendAmount.add(credits, amount) }
            }
            if address == wrapped, topics.count == 2, Self.uniswapTopicAddress(topics[1]) == owner,
               isWrap && topics[0] == EVMHistorySwap.topic("Deposit(address,uint256)") ||
               isUnwrap && topics[0] == EVMHistorySwap.topic("Withdrawal(address,uint256)") {
                wrapping = try EVMSendAmount.add(wrapping, AnkrQuantity.decimal(raw))
            }
        }
        if isWrap || isUnwrap {
            let expected = try AnkrQuantity.decimal(isWrap ? tx["value"].string ?? "" : "0x" + String(tx["input"].string!.dropFirst(10)))
            if wrapping == expected && wrapping != "0" { return wrapping }
            // Some wrapped-native implementations emit only a mint Transfer.
            if isWrap, !EVMSendAmount.less(credits, debits), try EVMSendAmount.subtract(credits, debits) == expected, expected != "0" { return expected }
            return nil
        }
        if reference == "native", transferEmitter == nil || credits == "0" {
            guard let movement = try trace?.movements(transaction: tx, receipt: r, owner: owner, chainID: chainID) else { return nil }
            credits = movement.credits; debits = movement.debits
        }
        guard EVMSendAmount.less(debits, credits) else { return nil }
        return try EVMSendAmount.subtract(credits, debits)
    }
}

extension EVMSendClient {
    public func confirmedUniswapPayout(hash: String, sender: String, recipient: String, reference: String,
                                       wrapped: String? = nil, kind: String = "swap") async throws -> String? {
        var evidence = try await historyEvidence(hash: hash, includeExecution: false)
        var amount = try evidence.uniswapPayout(hash: hash, chainID: network.chainID, sender: sender, recipient: recipient,
                                                reference: reference, wrapped: wrapped, kind: kind)
        if amount == nil, reference == "native", evidence.receipt["status"].string == "0x1",
           let trace = try await historyTrace(evidence, owner: recipient) {
            evidence = .init(transaction: evidence.transaction, receipt: evidence.receipt, trace: trace)
            amount = try evidence.uniswapPayout(hash: hash, chainID: network.chainID, sender: sender, recipient: recipient, reference: reference)
        }
        guard let amount else { return nil }
        // Do not settle from a receipt replaced during these reads.
        return try await rpc("eth_getTransactionReceipt", [.string(hash)]) == evidence.receipt ? amount : nil
    }
}

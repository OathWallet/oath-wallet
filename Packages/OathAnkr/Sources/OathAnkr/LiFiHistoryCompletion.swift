import Foundation

/// History-only decoding of ILiFi.LiFiGenericSwapCompleted. Scope the emitter to
/// the deployed diamond on this chain and bind the indexed order ID to calldata.
struct LiFiHistoryCompletion {
    static let topic = EVMHistorySwap.topic("LiFiGenericSwapCompleted(bytes32,string,string,address,address,address,uint256,uint256)")
    let input: String
    let output: String
    let received: String

    init?(log: SolanaJSON, call: WalletConnectEVMRequest, owner: String) {
        guard let topics = log["topics"].array, topics.count == 2, let id = topics[1].string,
              call.call.bytes.count >= 36,
              id.lowercased() == "0x" + TronSendCrypto.hex(Data(call.call.bytes[4..<36])),
              let raw = log["data"].string, let data = try? TronIdentity.hex(raw),
              data.count >= 7 * 32, data.count.isMultiple(of: 32) else { return nil }
        let abi = WalletConnectCallDetails.ABI(Array(data))
        guard abi.integer(0) == 7 * 32, let integrator = abi.blob(7 * 32),
              abi.integer(1) == integrator.end, let referrer = abi.blob(integrator.end), referrer.end == data.count,
              abi.address(2) == owner, let from = abi.address(3), let to = abi.address(4),
              let paid = abi.uint(5), paid != "0", let received = abi.uint(6), received != "0" else { return nil }
        func reference(_ address: String) -> String? {
            address == EVMPermissionRemoval.zero ? "native" : try? EVMHistorySwap.reference(address, chainID: call.chainID)
        }
        guard let input = reference(from), let output = reference(to), input != output else { return nil }
        self.input = input
        self.output = output
        self.received = received
    }

    // LI.FI /v1/chains diamondAddress. A regression test checks every EVM
    // deployment in the wallet's shipping swap catalog against this list.
    static func router(chainID: UInt64) -> String? {
        switch chainID {
        case 1, 10, 56, 100, 137, 196, 480, 1329, 8453, 42161, 42220, 43114, 534352:
            "0x1231deb6f5749ef6ce6943a275a1d3e7486f4eae"
        case 14: "0x198fc70dfe05e755c81e54bd67bff3f729344b9b"
        case 40: "0xa7cd44521903c65915648385e3fe881e49171582"
        case 130: "0x864b314d4c5a0399368609581d3e8933a63b9232"
        case 143, 9745: "0x026f252016a7c47cdef1f05a3fc9e20c92a49c37"
        case 999: "0x0a0758d937d1059c356d4714e57f5df0239bce1a"
        case 4663: "0xb477751b76cf82d00a686a1232f5fcd772414af3"
        case 5031: "0x0bc413cae89c5b3ba3aa87fb98dca23425e1828f"
        case 5042: "0xa4072583658fae592a3506a42431cb6316a8d40b"
        case 16661: "0x213a83c67e1fc0334ef684571abcb820708a6536"
        case 59144: "0xde1e598b81620773454588b85d6b5d4eec32573e"
        case 99901: "0x24e6da91aa4a8fee2447f542c92e006243bd6dc5"
        default: nil
        }
    }
}

import CryptoKit
import Foundation
import OathSecp256k1

extension WalletConnectTronRequest {
    /// LI.FI returns the protobuf raw_data, while the vault's transaction reviewer accepts TRON's JSON representation.
    /// Passing raw_data_hex through the reviewer also verifies byte-for-byte equivalence after parsing.
    public static func swap(rawHex: String, owner: String, router: String, network: TronSendNetwork = .mainnet, now: Date = .now) throws -> Self {
        let raw = try TronIdentity.hex(rawHex)
        let fields = try Fields(raw)
        let contract = try Fields(fields.bytes(11))
        let parameter = try Fields(contract.bytes(2))
        let value = try Fields(parameter.bytes(2))
        let name = "type.googleapis.com/protocol.TriggerSmartContract"
        guard try contract.uint(1) == 31, try parameter.bytes(1) == Data(name.utf8),
              try value.bytes(1) == TronIdentity.bytes(owner), try value.bytes(2) == TronIdentity.bytes(router)
        else { throw TronSendError.changed }
        let trigger: [String: TronJSON] = [
            "owner_address": .string(owner), "contract_address": .string(router),
            "data": .string(try TronSendCrypto.hex(value.bytes(4))), "call_value": .number(String(try value.uint(3, optional: true))),
        ]
        let payload: [String: TronJSON] = [
            "ref_block_bytes": .string(try TronSendCrypto.hex(fields.bytes(1))),
            "ref_block_hash": .string(try TronSendCrypto.hex(fields.bytes(4))),
            "expiration": .number(String(try fields.uint(8))), "timestamp": .number(String(try fields.uint(14))),
            "fee_limit": .number(String(try fields.uint(18))), "data": .string(try TronSendCrypto.hex(fields.bytes(10, optional: true))),
            "contract": .array([.object(["type": .string("TriggerSmartContract"), "parameter": .object(["type_url": .string(name), "value": .object(trigger)])])]),
        ]
        return try Self(method: "tron_signTransaction", chain: network.walletConnectChain, account: owner,
            params: JSONEncoder().encode(TronJSON.object(["address": .string(owner), "transaction": .object([
                "raw_data": .object(payload), "raw_data_hex": .string(TronSendCrypto.hex(raw))])])), now: now)
    }

    /// Reuse the freshly reviewed TAPOS anchor and fee ceiling for an exact TRC20 approval.
    public func swapApproval(token: String, spender: String, amount: String, now: Date = .now) throws -> Self {
        guard var payload = transaction?["raw_data"].fields, destination == spender else { throw TronSendError.changed }
        let target = try TronIdentity.bytes(spender)
        let data = "095ea7b3" + String(repeating: "0", count: 24) + TronSendCrypto.hex(target.dropFirst()) + TronSendCrypto.hex(try TronSendCrypto.uint256(amount))
        let value: TronJSON = .object(["owner_address": .string(account), "contract_address": .string(token), "data": .string(data)])
        payload["contract"] = .array([.object(["type": .string("TriggerSmartContract"), "parameter": .object([
            "type_url": .string("type.googleapis.com/protocol.TriggerSmartContract"), "value": value])])])
        payload.removeValue(forKey: "data")
        return try Self(method: "tron_signTransaction", chain: network.walletConnectChain, account: account,
            params: JSONEncoder().encode(TronJSON.object(["address": .string(account), "transaction": .object(["raw_data": .object(payload)])])), now: now)
    }

    private struct Fields {
        private enum Field { case bytes(Data), number(UInt64) }
        private var entries: [UInt64: Field] = [:]
        init(_ input: Data) throws {
            guard !input.isEmpty, input.count <= 65_536 else { throw TronSendError.malformed }
            var i = input.startIndex
            func varint() throws -> UInt64 {
                var value: UInt64 = 0
                for shift in stride(from: 0, through: 63, by: 7) {
                    guard i < input.endIndex else { throw TronSendError.malformed }
                    let byte = input[i]; i += 1
                    guard shift < 63 || byte <= 1 else { throw TronSendError.malformed }
                    value |= UInt64(byte & 127) << shift
                    if byte < 128 { return value }
                }
                throw TronSendError.malformed
            }
            while i < input.endIndex {
                let tag = try varint(), key = tag >> 3
                guard key > 0, entries[key] == nil, entries.count < 32 else { throw TronSendError.malformed }
                switch tag & 7 {
                case 0: entries[key] = .number(try varint())
                case 2:
                    let length = try varint()
                    guard length <= UInt64(input.endIndex - i) else { throw TronSendError.malformed }
                    entries[key] = .bytes(input.subdata(in: i..<(i + Int(length)))); i += Int(length)
                default: throw TronSendError.malformed
                }
            }
        }
        func bytes(_ key: UInt64, optional: Bool = false) throws -> Data {
            if optional, entries[key] == nil { return Data() }
            guard case .bytes(let bytes) = entries[key] else { throw TronSendError.malformed }
            return bytes
        }
        func uint(_ key: UInt64, optional: Bool = false) throws -> UInt64 {
            if optional, entries[key] == nil { return 0 }
            guard case .number(let amount) = entries[key] else { throw TronSendError.malformed }
            return amount
        }
    }
}

public struct TronSignedSwap: Codable, Sendable {
    public let hash, owner: String
    public let raw, signature: Data
    public let expiration: UInt64
    public let network: TronSendNetwork

    public init(_ signed: TronJSON, request: WalletConnectTronRequest) throws {
        guard signed["raw_data_hex"].string == TronSendCrypto.hex(request.raw), signed["txID"].string == request.hash,
              let signatures = signed["signature"].array, signatures.count == 1, let hex = signatures[0].string
        else { throw TronSendError.changed }
        raw = request.raw; hash = request.hash; owner = request.account; network = request.network
        expiration = request.expiration; signature = try TronIdentity.hex(hex)
        try validate()
    }

    public func validate() throws {
        let digest = Data(SHA256.hash(data: raw))
        guard !raw.isEmpty, raw.count <= 65_536, TronSendCrypto.hex(digest) == hash, signature.count == 65,
              (27...30).contains(signature[64]) else { throw TronSendError.signing }
        var recoverable = signature
        recoverable[64] -= 27
        let publicKey = try OathSecp256k1.recover(recoverable, digest: digest)
        guard try TronSendCrypto.address(publicKey: publicKey) == owner else { throw TronSendError.wrongOwner }
    }
}

import Foundation

/// Translate the SDK's version 2 programmable transaction into the public Sui RPC schema.
/// The node resolves object versions and gas. User authorization is always over the resulting BCS.
enum SuiSwapTransaction {
    static func rpcInput(_ data: String, sender: String) throws -> SuiJSON {
        guard data.utf8.count <= 180_000 else { throw SuiSendError.malformed }
        let tx = try JSONDecoder().decode(SuiJSON.self, from: Data(data.utf8))
        let owner = try SuiIdentity.address(sender)
        guard tx["version"].integer == 2, let inputs = tx["inputs"].array, inputs.count <= 512,
              let commands = tx["commands"].array, (1...256).contains(commands.count) else { throw SuiSendError.malformed }
        for supplied in [tx["sender"], tx["gasData"]["owner"]] where !supplied.isNull {
            guard let text = supplied.string, try SuiIdentity.address(text) == owner else { throw SuiSendError.wrongOwner }
        }
        let program: SuiJSON = .object(["inputs": .array(try inputs.map(input)), "commands": .array(try commands.map(command))])
        var result: [String: SuiJSON] = ["version": .number("1"), "sender": .string(owner),
            "kind": .object(["kind": .string("PROGRAMMABLE_TRANSACTION"), "programmableTransaction": program])]
        var gas: [String: SuiJSON] = ["owner": .string(owner)]
        for field in ["budget", "price"] where !tx["gasData"][field].isNull { gas[field] = try uint64(tx["gasData"][field]) }
        if let payments = tx["gasData"]["payment"].array {
            gas["objects"] = .array(try payments.map { .object(try objectReference($0)) })
        } else if !tx["gasData"]["payment"].isNull { throw SuiSendError.malformed }
        result["gasPayment"] = .object(gas)
        if !tx["expiration"].isNull {
            let (kind, value) = try variant(tx["expiration"])
            switch kind {
            case "None" where value == .bool(true): result["expiration"] = .object(["kind": .string("NONE")])
            case "Epoch": result["expiration"] = .object(["kind": .string("EPOCH"), "epoch": try uint64(value)])
            default: throw SuiSendError.malformed
            }
        }
        return .object(result)
    }

    private static func variant(_ json: SuiJSON) throws -> (String, SuiJSON) {
        guard case .object(var fields) = json else { throw SuiSendError.malformed }
        let tag = fields.removeValue(forKey: "$kind")
        guard fields.count == 1, let field = fields.first,
              tag == nil || tag?.string == field.key else { throw SuiSendError.malformed }
        return (field.key, field.value)
    }

    private static func uint64(_ json: SuiJSON) throws -> SuiJSON {
        let text = json.string ?? json.integer.map(String.init)
        guard let text, let value = UInt64(text), String(value) == text else { throw SuiSendError.malformed }
        return .string(text)
    }

    private static func objectReference(_ json: SuiJSON) throws -> [String: SuiJSON] {
        guard let id = json["objectId"].string, let digest = json["digest"].string,
              try SuiSendCrypto.unbase58(digest).count == 32 else { throw SuiSendError.malformed }
        return ["objectId": .string(try SuiIdentity.address(id)), "version": try uint64(json["version"]), "digest": .string(digest)]
    }

    private static func input(_ json: SuiJSON) throws -> SuiJSON {
        let (kind, value) = try variant(json)
        switch kind {
        case "Pure":
            guard let bytes = value["bytes"].string, Data(base64Encoded: bytes) != nil else { throw SuiSendError.malformed }
            return .object(["kind": .string("PURE"), "pure": .string(bytes)])
        case "UnresolvedPure":
            guard !value["value"].isNull else { throw SuiSendError.malformed }
            return .object(["literal": value["value"]])
        case "UnresolvedObject":
            guard let id = value["objectId"].string else { throw SuiSendError.malformed }
            var input: [String: SuiJSON] = ["objectId": .string(try SuiIdentity.address(id))]
            if !value["initialSharedVersion"].isNull {
                input["kind"] = .string("SHARED")
                input["version"] = try uint64(value["initialSharedVersion"])
            } else if !value["version"].isNull { input["version"] = try uint64(value["version"]) }
            if !value["digest"].isNull { input["digest"] = value["digest"] }
            if !value["mutable"].isNull { input["mutable"] = value["mutable"] }
            return .object(input)
        case "Object":
            let (kind, object) = try variant(value)
            if kind == "SharedObject" {
                guard let id = object["objectId"].string, case .bool = object["mutable"] else { throw SuiSendError.malformed }
                return .object(["kind": .string("SHARED"), "objectId": .string(try SuiIdentity.address(id)),
                                "version": try uint64(object["initialSharedVersion"]), "mutable": object["mutable"]])
            }
            guard ["ImmOrOwnedObject", "Receiving"].contains(kind) else { throw SuiSendError.malformed }
            var fields = try objectReference(object)
            fields["kind"] = .string(kind == "Receiving" ? "RECEIVING" : "IMMUTABLE_OR_OWNED")
            return .object(fields)
        default: throw SuiSendError.malformed
        }
    }

    private static func argument(_ json: SuiJSON) throws -> SuiJSON {
        let (tag, value) = try variant(json)
        switch tag {
        case "GasCoin" where value == .bool(true): return .object(["kind": .string("GAS")])
        case "Input", "Result":
            guard let index = value.integer, index <= UInt16.max else { throw SuiSendError.malformed }
            return .object(["kind": .string(tag.uppercased()), tag.lowercased(): value])
        case "NestedResult":
            guard let indices = value.array, indices.count == 2,
                  indices.allSatisfy({ $0.integer.map { $0 <= UInt16.max } == true }) else { throw SuiSendError.malformed }
            return .object(["kind": .string("RESULT"), "result": indices[0], "subresult": indices[1]])
        default: throw SuiSendError.malformed
        }
    }

    private static func command(_ json: SuiJSON) throws -> SuiJSON {
        let (kind, value) = try variant(json)
        func arguments(_ field: String) throws -> SuiJSON {
            guard let values = value[field].array else { throw SuiSendError.malformed }
            return .array(try values.map(argument))
        }
        switch kind {
        case "MoveCall":
            guard let package = value["package"].string, value["module"].string != nil, value["function"].string != nil,
                  let types = value["typeArguments"].array, types.allSatisfy({ $0.string != nil }) else { throw SuiSendError.malformed }
            return .object(["moveCall": .object(["package": .string(try SuiIdentity.address(package)), "module": value["module"],
                "function": value["function"], "typeArguments": .array(types), "arguments": try arguments("arguments")])])
        case "SplitCoins": return .object(["splitCoins": .object(["coin": try argument(value["coin"]), "amounts": try arguments("amounts")])])
        case "MergeCoins": return .object(["mergeCoins": .object(["coin": try argument(value["destination"]), "coinsToMerge": try arguments("sources")])])
        case "TransferObjects": return .object(["transferObjects": .object(["objects": try arguments("objects"), "address": try argument(value["address"])])])
        case "MakeMoveVec":
            var fields = ["elements": try arguments("elements")]
            if !value["type"].isNull { fields["elementType"] = value["type"] }
            return .object(["makeMoveVector": .object(fields)])
        default: throw SuiSendError.malformed
        }
    }
}

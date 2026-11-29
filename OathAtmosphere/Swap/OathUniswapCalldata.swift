import Foundation
import OathAnkr

/// Bounded ABI reader. Offsets and lengths are checked before slicing untrusted calldata.
struct OathSwapABI {
    let bytes: [UInt8]
    init(_ hex: String) throws {
        guard hex.hasPrefix("0x"), hex.count <= 250_000, hex.count.isMultiple(of: 2) else { throw OathSwapFailure.changed }
        let chars = Array(hex.dropFirst(2).utf8)
        var result: [UInt8] = []; result.reserveCapacity(chars.count / 2)
        for n in stride(from: 0, to: chars.count, by: 2) {
            guard let value = UInt8(String(decoding: chars[n...n + 1], as: UTF8.self), radix: 16) else { throw OathSwapFailure.changed }
            result.append(value)
        }
        bytes = result
    }
    init(bytes: [UInt8]) { self.bytes = bytes }
    func part(_ offset: Int, _ count: Int) throws -> [UInt8] {
        guard offset >= 0, count >= 0, offset <= bytes.count, count <= bytes.count - offset else { throw OathSwapFailure.changed }
        return Array(bytes[offset..<offset + count])
    }
    func word(_ index: Int) throws -> String { try part(index * 32, 32).map { String(format: "%02x", $0) }.joined() }
    func amount(_ index: Int) throws -> String { try AnkrQuantity.decimal("0x" + word(index)) }
    func number(_ index: Int) throws -> UInt64 {
        guard let value = UInt64(try word(index), radix: 16) else { throw OathSwapFailure.changed }
        return value
    }
    func offset(_ index: Int) throws -> Int {
        let value = try number(index)
        guard value <= UInt64(bytes.count), value.isMultiple(of: 32) else { throw OathSwapFailure.changed }
        return Int(value)
    }
    func address(_ index: Int) throws -> String {
        let value = try word(index)
        guard value.prefix(24).allSatisfy({ $0 == "0" }) else { throw OathSwapFailure.changed }
        return "0x" + value.suffix(40)
    }
    func dynamic(_ index: Int) throws -> OathSwapABI {
        let start = try offset(index)
        let length = try OathSwapABI(bytes: part(start, 32)).number(0)
        guard length <= UInt64(bytes.count) else { throw OathSwapFailure.changed }
        return try .init(bytes: part(start + 32, Int(length)))
    }
    func array(_ index: Int) throws -> [OathSwapABI] {
        let start = try offset(index)
        let tail = try OathSwapABI(bytes: part(start, bytes.count - start))
        let count = try tail.number(0)
        guard count <= 64 else { throw OathSwapFailure.changed }
        let offsets = try OathSwapABI(bytes: tail.part(32, tail.bytes.count - 32))
        return try (0..<Int(count)).map { try offsets.dynamic($0) }
    }
    func call() throws -> (String, OathSwapABI) {
        (try part(0, 4).map { String(format: "%02x", $0) }.joined(), try .init(bytes: part(4, bytes.count - 4)))
    }
}

enum OathUniswapCalldata {
    private static let zero = EVMPermissionRemoval.zero
    private static let selfAddress = "0x0000000000000000000000000000000000000002"
    private static let senderAddress = "0x0000000000000000000000000000000000000001"
    private static func require(_ condition: Bool) throws { if !condition { throw OathSwapFailure.changed } }

    static func validate(_ data: String, metadata: OathUniswapQuote, intent: OathLiFiIntent,
                         minimum: String, router: String?, target: String, wrappingHook: String? = nil, wrappedNative: String? = nil) throws {
        let (selector, args) = try OathSwapABI(data).call()
        let nativeInput = OathUniswapQuote.nativeValue(intent.source), nativeOutput = OathUniswapQuote.nativeValue(intent.destination)
        let amount = try OathUniswapQuote.wireAmount(intent.amount, asset: intent.source)
        let minimum = try OathUniswapQuote.wireAmount(minimum, asset: intent.destination)
        let recipient = intent.recipient.lowercased()
        let tokenIn = nativeInput ? zero : intent.source.token.address.lowercased()
        let tokenOut = nativeOutput ? zero : intent.destination.token.address.lowercased()
        func atLeast(_ value: String) -> Bool { !EVMSendAmount.less(value, minimum) }
        switch metadata.version {
        case "wrap", "unwrap":
            try require(intent.sender.lowercased() == recipient && amount == minimum && intent.source.token.decimals == 18 && intent.destination.token.decimals == 18)
            if metadata.version == "wrap" {
                try require(nativeInput && tokenOut == target && selector == "d0e30db0" && args.bytes.isEmpty)
            } else {
                try require(nativeOutput && tokenIn == target && selector == "2e1a7d4d" && args.amount(0) == amount)
            }
        case "v1":
            switch selector {
            case "ad65d76d": // ethToTokenTransferInput
                try require(nativeInput && atLeast(args.amount(0)) && args.number(1) == metadata.deadline && args.address(2) == recipient)
            case "7237e031": // tokenToEthTransferInput
                try require(!nativeInput && nativeOutput && args.amount(0) == amount && atLeast(args.amount(1)) && args.number(2) == metadata.deadline && args.address(3) == recipient)
            case "f552d91b": // tokenToTokenTransferInput
                try require(!nativeInput && !nativeOutput && args.amount(0) == amount && atLeast(args.amount(1)) && args.number(3) == metadata.deadline && args.address(4) == recipient && args.address(5) == tokenOut)
            default: throw OathSwapFailure.changed
            }
        case "v2":
            let native = nativeInput, base = native ? 0 : 1
            try require(selector == (native ? "7ff36ab5" : nativeOutput ? "18cbafe5" : "38ed1739"))
            if !native { try require(args.amount(0) == amount) }
            try require(atLeast(args.amount(base)) && args.address(base + 2) == recipient && args.number(base + 3) == metadata.deadline)
            let start = try args.offset(base + 1)
            let path = try OathSwapABI(bytes: args.part(start, args.bytes.count - start))
            let count = try path.number(0)
            try require((2...4).contains(count))
            if !native { try require(path.address(1) == tokenIn) }
            if !nativeOutput { try require(path.address(Int(count)) == tokenOut) }
        case "v3":
            try require(selector == "5ae401dc" && args.number(0) == metadata.deadline)
            let calls = try args.array(1)
            try require((1...3).contains(calls.count))
            var swaps = 0, unwrapped = false
            for call in calls {
                let (function, fields) = try call.call()
                switch function {
                case "b858183f":
                    swaps += 1
                    let start = try fields.offset(0)
                    let p = try OathSwapABI(bytes: fields.part(start, fields.bytes.count - start))
                    try require(p.address(1) == (nativeOutput ? target : recipient) && p.amount(2) == amount && atLeast(p.amount(3)))
                    let path = try p.dynamic(0)
                    try require(path.bytes.count >= 43 && (path.bytes.count - 20).isMultiple(of: 23))
                    try require(hex(path.part(0, 20)) == (nativeInput ? wrappedNative : tokenIn))
                    try require(hex(path.part(path.bytes.count - 20, 20)) == (nativeOutput ? wrappedNative : tokenOut))
                case "49404b7c":
                    try require(nativeOutput && atLeast(fields.amount(0)) && fields.address(1) == recipient)
                    unwrapped = true
                case "12210e8a": try require(nativeInput)
                default: throw OathSwapFailure.changed
                }
            }
            try require(swaps == 1 && (!nativeOutput || unwrapped))
        case "api", "v4":
            guard let router else { throw OathSwapFailure.changed }
            let commands, inputs: OathSwapABI
            let list: [OathSwapABI]
            if nativeInput {
                try require(selector == "3593564c" && args.number(2) == metadata.deadline)
                commands = try args.dynamic(0); list = try args.array(1)
            } else {
                // SwapProxy.execute; a single exact input transfer, then bounded router commands.
                try require(selector == "2894adf9" && args.address(0) == router && args.address(1) == tokenIn && args.amount(2) == amount && args.number(5) == metadata.deadline)
                commands = try args.dynamic(3); list = try args.array(4)
            }
            inputs = commands // Keep the command stream immutable during validation.
            try require(inputs.bytes.count == list.count && !list.isEmpty)
            func isRecipient(_ a: String) -> Bool {
                a == recipient || nativeInput && intent.sender.lowercased() == recipient && a == senderAddress
            }
            func allowed(_ a: String) -> Bool { isRecipient(a) || a == router || a == selfAddress }
            var directMinimum = "0", finalMinimum = "0", swaps = 0
            for (command, p) in zip(inputs.bytes, list) {
                switch command {
                case 0, 8:
                    try require(allowed(p.address(0)) && p.number(4) == 0)
                    let destination: String
                    if command == 0 {
                        let path = try p.dynamic(3)
                        try require(path.bytes.count >= 43 && (path.bytes.count - 20).isMultiple(of: 23))
                        destination = try hex(path.part(path.bytes.count - 20, 20))
                    } else {
                        let start = try p.offset(3), path = try OathSwapABI(bytes: p.part(start, p.bytes.count - start))
                        let count = try path.number(0); try require((2...8).contains(count)); destination = try path.address(Int(count))
                    }
                    if try isRecipient(p.address(0)), destination == tokenOut { directMinimum = try EVMSendAmount.add(directMinimum, p.amount(2)) }
                    swaps += 1
                case 4:
                    let token = try p.address(0)
                    try require(isRecipient(p.address(1)) && ([tokenIn, tokenOut, zero].contains(token) || token == wrappedNative))
                    if token == tokenOut { finalMinimum = try maximum(finalMinimum, p.amount(2)) }
                case 11:
                    try require(nativeInput && allowed(p.address(0)) && !EVMSendAmount.less(amount, p.amount(1)))
                case 12:
                    try require(allowed(p.address(0)))
                    if try isRecipient(p.address(0)), nativeOutput { finalMinimum = try maximum(finalMinimum, p.amount(1)) }
                case 16:
                    let actions = try p.dynamic(0).bytes, params = try p.array(1)
                    try require(actions.count == params.count && actions.count <= 32)
                    var outputCredit = "0"
                    for (action, f) in zip(actions, params) {
                        switch action {
                        case 6:
                            let start = try f.offset(0), swap = try OathSwapABI(bytes: f.part(start, f.bytes.count - start))
                            // Hooks receive no extra allowance or authorization. The
                            // router's exact input and delivered minimum still apply.
                            try require(swap.dynamic(9).bytes.isEmpty)
                            let direction = try swap.number(5); try require(direction <= 1)
                            if try swap.address(direction == 1 ? 0 : 1) == tokenOut { outputCredit = "0" }
                            if try swap.address(direction == 1 ? 1 : 0) == tokenOut {
                                outputCredit = try EVMSendAmount.add(outputCredit, swap.amount(7))
                            }
                            swaps += 1
                        case 7:
                            let start = try f.offset(0), swap = try OathSwapABI(bytes: f.part(start, f.bytes.count - start))
                            let pathsStart = try swap.offset(1), paths = try OathSwapABI(bytes: swap.part(pathsStart, swap.bytes.count - pathsStart))
                            let count = try paths.number(0); try require((1...8).contains(count))
                            if try swap.address(0) == tokenOut { outputCredit = "0" }
                            let offsets = try OathSwapABI(bytes: paths.part(32, paths.bytes.count - 32))
                            for index in 0..<Int(count) {
                                let offset = try offsets.offset(index), hop = try OathSwapABI(bytes: offsets.part(offset, offsets.bytes.count - offset))
                                try require(hop.dynamic(4).bytes.isEmpty)
                                if try hop.address(0) == tokenOut {
                                    if index == Int(count) - 1 { outputCredit = try EVMSendAmount.add(outputCredit, swap.amount(4)) }
                                    else { outputCredit = "0" }
                                }
                            }
                            swaps += 1
                        case 11:
                            try require(f.number(2) == 0 || nativeInput && f.number(2) == 1 && f.address(0) == zero)
                            if try f.address(0) == tokenIn { try require(!EVMSendAmount.less(amount, f.amount(1))) }
                        case 12:
                            try require(nativeInput && f.address(0) == zero && !EVMSendAmount.less(amount, f.amount(1)))
                        case 14:
                            try require(allowed(f.address(1)))
                            if try f.address(0) == tokenOut {
                                if try isRecipient(f.address(1)), try f.amount(2) == "0" {
                                    directMinimum = try EVMSendAmount.add(directMinimum, outputCredit)
                                }
                                outputCredit = "0"
                            }
                        case 15:
                            try require(nativeInput && intent.sender.lowercased() == recipient && f.address(0) == tokenOut)
                            finalMinimum = try maximum(finalMinimum, f.amount(1))
                            outputCredit = "0"
                        default: throw OathSwapFailure.unsupported
                        }
                    }
                default: throw OathSwapFailure.unsupported
                }
            }
            try require(swaps > 0 && atLeast(EVMSendAmount.add(directMinimum, finalMinimum)))
        default: throw OathSwapFailure.unsupported
        }
    }
    private static func hex(_ bytes: [UInt8]) -> String { "0x" + bytes.map { String(format: "%02x", $0) }.joined() }
    private static func maximum(_ a: String, _ b: String) -> String { EVMSendAmount.less(a, b) ? b : a }
}

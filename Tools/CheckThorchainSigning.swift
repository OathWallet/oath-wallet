import CryptoKit
import Foundation
import GRDB
@testable import OathAnkr
import OathBitcoin
@testable import OathDatabase

/// macOS only. No application vault, funded accounts, RPC clients or submit calls.
/// Each execution uses disposable signing material and a temporary database.
enum CheckThorchainSigning {
    static let wallet = "local-signing-test"
    enum Failure: Error { case fixture, signature, journal, credit, outcome, history, coverage }
    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    struct Leg: Sendable {
        let asset: OathSwapAsset
        let identity: OathThorchainSwap.Asset
        let address, vault: String
        var chain: String { identity.chain }
        var network: String { asset.network.chain.id }
        var account: String { wallet + "-" + network }
        var symbol: String { asset.token.symbol }
        var label: String { chain + "." + symbol }
        var pool: String {
            asset.isNative || chain == "THOR" ? label : label + "-" + identity.reference.uppercased()
        }
        var record: AssetRecord {
            .init(id: network + ":" + identity.reference, networkID: network, reference: identity.reference,
                  name: symbol, symbol: symbol, decimals: identity.decimals)
        }
        var receipt: NativeSwapReceiptAsset {
            .init(network: network, reference: identity.reference, symbol: symbol, decimals: identity.decimals)
        }
        var router: String? {
            switch chain {
            case "ETH": "0xd37bbe5744d730a1d98d8dc97c42f0ca46ad7146"
            case "BSC": "0xb30ec53f98ff5947ede720d32ac2da7e52a5f56b"
            case "AVAX", "BASE": "0x00dc6100103bc402d490aee3f9a5560cbd91f1d4"
            default: nil
            }
        }
        func atomic(_ units: String) throws -> String {
            try OathSwapBudget.scale(units, from: 8, to: identity.decimals)
        }
        static func owner(_ key: Data, network: OathSwapNetwork) throws -> String {
            if let chain = UTXONetwork(rawValue: network.chain.id) {
                return try utxoAddress(key, chain).address
            }
            switch network.chain {
            case .thorchain:
                return try ThorchainSendCrypto.address(publicKey: ThorchainSendCrypto.publicKey(privateKey: key), network: .mainnet)
            case .xrpl: return try XrplSendCrypto.address(privateKey: key)
            case .solana: return try SolanaSendCrypto.address(privateKey: key)
            case .tron: return try TronSendCrypto.address(privateKey: key)
            default:
                guard network.chain.isEVM else { throw Failure.fixture }
                return try EVMSendCrypto.address(privateKey: key)
            }
        }
        static func utxoAddress(_ key: Data, _ chain: UTXONetwork) throws -> BitcoinDerivedAddress {
            let type: BitcoinAddressType = chain == .bitcoin || chain == .litecoin ? .nativeSegwit : .legacy
            let descriptor = try chain.singleKey(bytes: key, compressed: true)
            guard let branch = descriptor.branches.first(where: { $0.type == type }) else { throw Failure.fixture }
            return try BitcoinKeys.addresses(branch: branch, range: 0..<1)[0]
        }
    }

    /// Serve the same protocol requests that the production quote and status readers issue.
    struct LocalNode: AnkrTransport, OathThorchainQuoteSource {
        let from, to: Leg
        var status: Data?
        func swapMarkets() async throws -> ThorchainClient.SwapMarkets {
            try await ThorchainClient(transport: self).swapMarkets()
        }
        func nativeSwapQuote(from source: ThorchainSwapAsset, to destination: ThorchainSwapAsset,
                             amount: String, recipient: String) async throws -> SolanaJSON {
            let target = to.identity.address(to.address)
            guard source.id == from.pool, destination.id == to.pool, recipient == target,
                  amount == "200000000" else { throw Failure.fixture }
            var quote: [String: Any] = ["memo": "=:\(to.label):\(target):99500000", "expected_amount_out": "100000000",
                "expiry": Int(Date.now.timeIntervalSince1970) + 600, "recommended_min_amount_in": "1",
                "fees": ["asset": to.pool, "liquidity": "100", "outbound": "1", "affiliate": "0"]]
            if from.chain != "THOR" {
                quote["inbound_address"] = from.identity.address(from.vault)
                quote["router"] = from.router
                quote["gas_rate_units"] = from.identity.utxo ? "satsperbyte" : "gwei"
                quote["recommended_gas_rate"] = from.chain == "DOGE" ? "1000" : "10"
            }
            return try JSONDecoder().decode(SolanaJSON.self, from: JSONSerialization.data(withJSONObject: quote))
        }

        func send(_ request: URLRequest) async throws -> (Data, Int) {
            guard request.httpMethod == "GET", let url = request.url else { throw Failure.fixture }
            if url.path.contains("/tx/status/"), let status { return (status, 200) }
            let entries = (from.chain == to.chain ? [from] : [from, to]).filter { $0.chain != "THOR" }.map { leg in
                var item: [String: Any] = ["chain": leg.chain, "address": leg.identity.address(leg.vault),
                    "halted": false, "global_trading_paused": false, "chain_trading_paused": false, "dust_threshold": "1"]
                item["router"] = leg.router
                return item
            }
            let result: Any
            switch url.lastPathComponent {
            case "pools":
                result = [from, to].filter { $0.pool != "THOR.RUNE" }.map {
                    ["asset": $0.pool, "status": "Available", "trading_halted": false, "decimals": $0.identity.decimals] as [String: Any]
                }
            case "mimir": result = ["HALTTRADING": 0, "HALTSIGNING": 0]
            case "inbound_addresses": result = entries
            case "asgard": result = [["type": "AsgardVault", "status": "ActiveVault", "addresses": entries, "routers": entries]]
            default: throw Failure.fixture
            }
            return (try JSONSerialization.data(withJSONObject: result), 200)
        }
    }

    struct Route {
        let from, to: Leg
        let db: OathDatabase
        let serial: UInt64
        var name: String { from.label + ">" + to.label }
        func id(_ stage: String = "swap") -> String { "swap:" + digest(Data("\(serial)-\(stage)".utf8)) }

        func reserve(_ order: OathLiFiIntent, stage: String = "swap", recipient: String, amount: String) async throws {
            let request = id(stage)
            try await db.trackNativeSwap(id: request, walletID: wallet, accountID: from.account, network: from.network,
                source: from.asset.network.id, destination: to.asset.network.id, tool: OathThorchainSwap.tool,
                stage: stage, pay: from.symbol, receive: to.symbol, payReference: from.identity.reference,
                receiveReference: to.identity.reference, recipientAccountID: to.account,
                receiptDetails: .init(amount: order.amount, decimals: from.identity.decimals, fiat: nil, currency: "USD",
                    estimatedSeconds: nil, sourceAsset: from.receipt, destinationAsset: to.receipt, expectedReceive: try to.atomic("100000000")))
            let asset = from.asset.network.chain.isEVM ? from.network + ":native" : from.record.id
            let now = Date.now.timeIntervalSince1970
            try await db.saveDraft(.init(id: request, walletID: wallet, accountID: from.account, networkID: from.network,
                assetID: asset, idempotencyKey: request, recipient: recipient, amountAtomic: amount, state: "draft", createdAt: now, updatedAt: now))
        }

        func evm(_ order: OathLiFiIntent, _ quote: OathLiFiQuote, key: Data) async throws -> String {
            let calls = try OathLiFiEVMTransaction(quote: quote, intent: order)
            guard let network = EVMSendNetwork(rawValue: from.network), network.chainID == from.asset.network.id,
                  let deposit = ThorchainEVMDeposit(calls.swap), deposit.amount == order.amount,
                  deposit.memoText == quote.thorchain?.memo, deposit.vault == from.vault,
                  deposit.reference == from.identity.reference, deposit.router == from.router else { throw Failure.fixture }
            // Include the nonzero existing allowance path, with a new nonce for each signature.
            var steps: [(String, WalletConnectEVMRequest, EVMSwapSpend)] = []
            if !from.asset.isNative {
                guard let reset = calls.reset, let approve = calls.allowance else { throw Failure.fixture }
                steps = [("resetAllowance", reset, .approval), ("approve", approve, .approval)]
            }
            steps.append(("swap", calls.swap, calls.spend))
            let balance = "10000000000000000000"
            for (i, step) in steps.enumerated() {
                let (stage, request, spend) = step
                let plan = EVMSendPlan(network: network, sender: from.address, recipient: request.recipient, reference: "native",
                    decimals: 18, requestedAmount: request.value, amount: request.value, assetBalance: balance, nativeBalance: balance,
                    nonce: serial * 3 + UInt64(i), gasLimit: 250000, maxFeePerGas: 2000000000, maxPriorityFeePerGas: 100000000,
                    blockHeight: 100, call: request.call, swapSpend: spend)
                let token = id(stage)
                try await reserve(order, stage: stage, recipient: plan.recipient, amount: plan.amount)
                try await db.queueEVMSend(sendID: token, plan: plan)
                let signed = try EVMSendCrypto.sign(plan, privateKey: key)
                try EVMSendCrypto.verify(signed, plan: plan)
                try await db.journalEVMSignature(sendID: token, signed: signed)
                try await db.settleEVMSend(sendID: token, receipt: .init(hash: signed.hash, outcome: .confirmed,
                    fee: plan.fee, height: 101, timestamp: Date.now.timeIntervalSince1970))
                if stage == "swap" {
                    if !from.asset.isNative {
                        // The EVM send records the router call's native value. The
                        // token debit arrives separately from indexed Transfer logs.
                        try await db.pool.write { sql in
                            try ActivityRecord(id: "transfer-" + signed.hash, walletID: wallet, accountID: from.account,
                                networkID: from.network, transactionID: from.network + ":" + signed.hash, assetID: from.record.id,
                                direction: "outgoing", amountAtomic: order.amount, counterparty: from.vault, timestamp: 101).insert(sql)
                        }
                    }
                    return signed.hash
                }
                try await db.settleNativeSwap(id: token, outcome: "complete")
                guard let approval = try await db.nativeSwapOrders(walletID: wallet, id: token).first,
                      approval.chainState == "confirmed", approval.outcome == "complete", approval.payout == nil else { throw Failure.journal }
            }
            throw Failure.signature
        }

        func sign(_ order: OathLiFiIntent, quote: OathLiFiQuote, key: Data, coin: BitcoinSendCoin?) async throws -> String {
            guard let proof = quote.thorchain else { throw Failure.fixture }
            if proof.isEVM { return try await evm(order, quote, key: key) }
            let vault = from.chain == "BCH" ? "bitcoincash:" + proof.vault : proof.vault
            let request = id(), amount = order.amount, now = Date.now.timeIntervalSince1970
            try await reserve(order, recipient: vault, amount: amount)
            let balance: UInt64 = 10_000_000_000
            switch from.chain {
            case "THOR":
                var plan = ThorchainSendPlan(network: .mainnet, sender: from.address, recipient: vault,
                    reference: from.identity.reference, memo: proof.memo, publicKey: try ThorchainSendCrypto.publicKey(privateKey: key),
                    decimals: 8, requestedAmount: amount, amount: amount, assetBalance: String(balance), nativeBalance: String(balance),
                    accountNumber: 17, sequence: serial, fee: 2_000_000, height: 100, timeoutHeight: 150)
                plan.isSwapDeposit = true
                try await db.queueThorchainSend(sendID: request, plan: plan)
                let signed = try ThorchainSendCrypto.sign(plan, privateKey: key)
                try ThorchainSendCrypto.verify(signed, plan: plan)
                guard signed.bytes.range(of: Data("/types.MsgDeposit".utf8)) != nil else { throw Failure.signature }
                try await db.journalThorchainSignature(sendID: request, signed: signed)
                try await db.settleThorchainSend(sendID: request, receipt: .init(hash: signed.hash, outcome: .confirmed,
                    fee: plan.fee, height: 101, timestamp: now))
                return signed.hash
            case "XRP":
                let plan = try XrplSendPlan(network: .mainnet, sender: from.address, recipient: vault, reference: "native",
                    requestedAmount: amount, amount: amount, assetDebit: amount, assetBalance: String(balance), nativeBalance: balance,
                    reserve: 1_000_000, fee: 12, sequence: UInt32(serial), firstLedger: 100, lastLedger: 120).withSwapMemo(proof.memo)
                try await db.queueXrplSend(sendID: request, plan: plan)
                let signed = try XrplSendCrypto.sign(plan, privateKey: key)
                try XrplSendCrypto.verify(signed, plan: plan)
                guard signed.bytes.range(of: Data(proof.memo.utf8)) != nil else { throw Failure.signature }
                try await db.journalXrplSignature(sendID: request, signed: signed)
                try await db.settleXrplSend(sendID: request, receipt: .init(hash: signed.hash, outcome: .confirmed,
                    fee: plan.fee, ledger: 101, code: "tesSUCCESS", deliveredAmount: amount))
                return signed.hash
            case "SOL":
                guard let value = UInt64(amount) else { throw Failure.fixture }
                let blockhash = SolanaSendCrypto.encode(Data(SHA256.hash(data: Data(request.utf8))))
                let plan = SolanaSendPlan(network: .mainnet, sender: from.address, recipient: vault, requestedAmount: value,
                    amount: value, assetBalance: balance, nativeBalance: balance, blockhash: blockhash,
                    lastValidBlockHeight: 250, slot: 100, transactionFee: 5000, memo: proof.memo)
                try await db.queueSolanaSend(sendID: request, plan: plan)
                let signed = try SolanaSendCrypto.sign(plan, privateKey: key)
                try SolanaSendCrypto.verify(signed, plan: plan)
                guard signed.bytes.range(of: Data(proof.memo.utf8)) != nil else { throw Failure.signature }
                try await db.journalSolanaSignature(sendID: request, signed: signed)
                try await db.settleSolanaSend(sendID: request, receipt: .init(hash: signed.hash, outcome: .confirmed,
                    fee: plan.transactionFee, slot: 101, timestamp: now))
                return signed.hash
            case "TRON":
                let block = "0000000000000064" + digest(Data(request.utf8)).suffix(48)
                let time = UInt64(now * 1000)
                var plan = TronSendPlan(network: .mainnet, sender: from.address, recipient: vault, reference: from.identity.reference,
                    amount: amount, requestedAmount: amount, assetBalance: String(balance), decimals: 6,
                    nativeBalance: balance, fee: 30_000_000, estimatedFee: 20_000_000, feeLimit: from.asset.isNative ? 0 : 25_000_000,
                    energyPrice: 100, bandwidthPrice: 1000, blockID: block, blockNumber: 100, timestamp: time, expiration: time + 60000)
                plan.swapMemo = proof.memo
                try await db.queueTronSend(sendID: request, plan: plan)
                let signed = try TronSendCrypto.sign(plan, privateKey: key)
                try TronSendCrypto.verify(signed, plan: plan)
                guard signed.bytes.range(of: Data(proof.memo.utf8)) != nil else { throw Failure.signature }
                try await db.journalTronSignature(sendID: request, signed: signed)
                try await db.settleTronSend(sendID: request, receipt: .init(hash: signed.hash, outcome: .confirmed,
                    fee: plan.estimatedFee, block: 101))
                return signed.hash
            default:
                guard let chain = UTXONetwork(rawValue: from.network), let coin, let value = Int64(amount),
                      let rate = proof.satsPerByte else { throw Failure.fixture }
                let plan = try BitcoinSendPlan.make(coins: [coin], recipient: vault, amount: value, change: coin.address,
                    ratePerKVByte: rate * 1000, chain: chain, options: .init(message: Data(proof.memo.utf8)), returnToFirstInput: true)
                try await db.saveBitcoinSendPlan(sendID: request, plan: plan)
                _ = try await db.queueSend(request, outputs: [.init(hash: coin.txid, index: coin.vout)], restrictToAccount: true)
                let source = BitcoinPrivateKeySource.single(key, compressed: true)
                let signed = try chain == .bitcoincash ? BitcoinCashSendSigner.sign(plan) { _ in source } :
                    BitcoinSendSigner.sign(plan) { _ in source }
                try plan.validateSigned(signed)
                guard signed.raw.range(of: Data(proof.memo.utf8)) != nil, plan.recipientAmount == value,
                      plan.change == coin.address, !plan.options.replaceable else { throw Failure.signature }
                try await db.journalBitcoinSignature(sendID: request, signed: signed)
                try await db.settleBitcoinSend(request, confirmation: .init(raw: signed.raw, height: 102, timestamp: now))
                return signed.txid
            }
        }
    }

    struct Outputs: BitcoinAddressQuerying {
        let scriptHash: String
        let state: BitcoinAddressState
        func query(scriptHashes: [String]) async throws -> [BitcoinAddressState] {
            scriptHashes.map { $0 == scriptHash ? state : .init(confirmed: 0, unconfirmed: 0, history: [], unspent: []) }
        }
    }

    static func fundUTXO(_ leg: Leg, key: Data, db: OathDatabase, count: Int) async throws -> [BitcoinSendCoin] {
        guard let chain = UTXONetwork(rawValue: leg.network) else { return [] }
        let descriptor = try chain.singleKey(bytes: key, compressed: true)
        let address = try Leg.utxoAddress(key, chain)
        try await db.prepareBitcoin(accountID: leg.account, descriptor: descriptor)
        let value: Int64 = 300_000_000
        let script = try TronIdentity.hex(address.script)
        var parent = Data([2,0,0,0,1]) + Data(repeating: 17, count: 32)
        parent += Data([0,0,0,0,0,255,255,255,255,UInt8(count)])
        var little = value.littleEndian
        for _ in 0..<count {
            parent += withUnsafeBytes(of: &little) { Data($0) }
            parent.append(UInt8(script.count))
            parent += script
        }
        parent += Data(repeating: 0, count: 4)
        let hash = try BitcoinTransactions.txid(parent)
        let outputs = Outputs(scriptHash: address.scriptHash, state: .init(confirmed: Int64(count) * value, unconfirmed: 0,
            history: [.init(txid: hash, height: 80)], unspent: (0..<count).map { .init(txid: hash, vout: $0, value: value, height: 80) }))
        let scan = try await BitcoinDiscovery(query: outputs).scan(descriptor)
        let scanID = try await db.beginBitcoinScan(accountID: leg.account)
        try await db.commitBitcoinScan(accountID: leg.account, scanID: scanID, scan: scan, transactions: [hash: parent], tipHeight: 100)
        return (0..<count).map { .init(accountID: leg.account, txid: hash, vout: $0, value: value, address: address, previousTransaction: parent) }
    }

    static func catalog(key: Data) throws -> [Leg] {
        let other = Curve25519.Signing.PrivateKey().rawRepresentation
        return try OathThorchainSwap.catalogNetworks.flatMap { network -> [Leg] in
            let address = try Leg.owner(key, network: network)
            let vault = try Leg.owner(other, network: network)
            let tokens = [network.nativeToken] + OathThorchainSwap.tokens(chain: network.id).filter { !network.isNative($0.address) }
            return try tokens.map { token in
                let asset = OathSwapAsset(network: network, token: token,
                    walletReference: network.isNative(token.address) ? "native" : token.address)
                guard let identity = OathThorchainSwap.Asset(asset) else { throw Failure.fixture }
                return Leg(asset: asset, identity: identity, address: address, vault: vault)
            }
        }
    }

    static func seed(_ db: OathDatabase, legs: [Leg], source: Leg) async throws -> [AccountRecord] {
        let owners = legs.filter { $0.asset.isNative }
        // For SOL deposits use a selected address other than the account's
        // original one. Destination-only SOL tests use the default address.
        let original = try SolanaSendCrypto.address(privateKey: Curve25519.Signing.PrivateKey().rawRepresentation)
        let originalPath = try SolanaDerivation.trustWallet.path(accountIndex: 0)
        let accounts = owners.map { leg in
            let alternate = source.chain == "SOL" && leg.chain == "SOL"
            return AccountRecord(id: leg.account, walletID: wallet, networkID: leg.network,
                address: alternate ? original : leg.address, derivationPath: alternate ? originalPath : "")
        }
        try await db.seed(networks: owners.enumerated().map { i, leg in
            NetworkRecord(id: leg.network, name: leg.network,
                family: leg.identity.utxo ? "utxo" : leg.asset.network.chain.isEVM ? "evm" : leg.network,
                symbol: leg.symbol, decimals: leg.identity.decimals, derivationPath: "", logo: "", sortOrder: i)
        }, assets: legs.map(\.record))
        try await db.importWalletIfNeeded(.init(id: wallet, name: "Test", kind: "hd", vaultReference: "fixture", createdAt: 1), accounts: accounts)
        if source.chain == "SOL" {
            let selectedPath = try SolanaDerivation.phantom.path(accountIndex: 0)
            _ = try await db.prepareSolanaReceive(accountID: source.account, addresses: [
                .init(path: originalPath, address: original), .init(path: selectedPath, address: source.address)
            ], preferredPath: selectedPath)
        }
        return accounts
    }

    static func run() async throws {
        let key = Curve25519.Signing.PrivateKey().rawRepresentation
        let legs = try catalog(key: key)
        guard Set(legs.map(\.label)).count == 36, Set(legs.map(\.chain)).count == 12 else { throw Failure.coverage }
        var passed = 0, failed = 0
        let filter = Set(CommandLine.arguments.dropFirst(2))
        let sources = legs.filter { filter.isEmpty || filter.contains($0.label) }
        guard filter.isEmpty || sources.count == filter.count else { throw Failure.coverage }
        for source in sources {
            do {
                try await exercise(source: source, legs: legs, key: key)
                passed += legs.count - 1
            } catch {
                failed += 1
                // Never print an error payload or signed data, only a fixed stage and error type.
                print("FAIL", source.label, String(describing: type(of: error)), (error as? Failure).map { String(describing: $0) } ?? "")
            }
        }
        print("THORChain signing and settlement", passed, "directions passed,", failed, "source failures")
        if failed != 0 || passed != sources.count * (legs.count - 1) { exit(1) }
    }

    static func exercise(source: Leg, legs: [Leg], key: Data) async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("ledger.sqlite")
        try await signAndSettle(file, source: source, legs: legs, key: key)
        // Reopen without signing material to test receipt recovery and idempotency.
        let reopened = try await OathDatabase.open(at: file)
        let pending = try await reopened.pendingNativeSwapOrders(walletID: wallet)
        guard pending.isEmpty else { throw Failure.outcome }
        let deposits = (legs.count - 1) * 2
        let approvals = source.asset.network.chain.isEVM && !source.asset.isNative ? deposits : 0
        let totals = try await reopened.pool.read { sql in
            let mapped = try Int.fetchOne(sql, sql: """
                SELECT COUNT(*) FROM signedNativeSwapOrders o JOIN activity a ON a.id=o.localActivityID
                WHERE o.walletID=? AND a.accountID=o.accountID AND o.stage='swap'
                """, arguments: [wallet])
            guard mapped == deposits else { throw Failure.history }
            for (stage, expected) in [("swap", deposits), ("resetAllowance", approvals), ("approve", approvals)] {
                let count = try Int.fetchOne(sql, sql: """
                    SELECT COUNT(DISTINCT hash) FROM signedNativeSwapOrders
                    WHERE walletID=? AND stage=? AND chainState='confirmed'
                    """, arguments: [wallet, stage])
                guard count == expected else { throw Failure.journal }
            }
            return try String.fetchAll(sql, sql: "SELECT historyOutcome FROM nativeSwapHistoryGroups WHERE walletID=?", arguments: [wallet])
        }
        for outcome in ["complete", "refunded"] {
            let count = totals.filter { $0 == outcome }.count
            guard count == legs.count - 1 else {
                print("History mismatch", source.label, outcome, count, "of", legs.count - 1)
                throw Failure.history
            }
        }
        var serial: UInt64 = 0
        for target in legs where target.label != source.label {
            for refund in [false, true] {
                serial += 1
                let route = Route(from: source, to: target, db: reopened, serial: serial)
                try await route.verifyStored(refund: refund)
            }
            print("PASS", source.label + ">" + target.label)
        }
        print("SIGNED", source.label, deposits, approvals, approvals)
    }

    static func signAndSettle(_ file: URL, source: Leg, legs: [Leg], key: Data) async throws {
        let db = try await OathDatabase.open(at: file)
        let accounts = try await seed(db, legs: legs, source: source)
        let coins = try await fundUTXO(source, key: key, db: db, count: 2 * (legs.count - 1))
        var serial: UInt64 = 0
        for target in legs where target.label != source.label {
            var stage = "quote"
            do {
                let node = LocalNode(from: source, to: target)
                let intent = OathLiFiIntent(source: source.asset, destination: target.asset,
                    sender: source.address, recipient: target.address, amount: try source.atomic("200000000"), minimum: "0")
                let quote = try await OathThorchainSwap.quote(intent, client: node)
                let order = intent.withMinimum(quote.estimate.toAmountMin)
                guard let proof = quote.thorchain else { throw Failure.fixture }
                try quote.validate(order)
                for refund in [false, true] {
                    serial += 1
                    let route = Route(from: source, to: target, db: db, serial: serial)
                    stage = "revalidate"
                    try await proof.revalidate(order, client: ThorchainClient(transport: node))
                    stage = refund ? "refund-sign" : "payout-sign"
                    let hash = try await route.sign(order, quote: quote, key: key, coin: coins.isEmpty ? nil : coins[Int(serial) - 1])
                    stage = refund ? "refund" : "payout"
                    try await route.settle(hash: hash, accounts: accounts, refund: refund)
                }
            } catch {
                print("Failed at", stage, source.label + ">" + target.label)
                throw error
            }
        }
    }
}

private extension CheckThorchainSigning.Route {
    typealias Suite = CheckThorchainSigning
    typealias Failure = Suite.Failure

    func status(hash: String, target: Suite.Leg, outbound: String, refund: Bool, pending: Bool) throws -> Data {
        let inbound = from.chain == "SOL" ? hash : (hash.hasPrefix("0x") ? String(hash.dropFirst(2)) : hash).uppercased()
        let output: [String: Any] = ["id": outbound, "chain": target.chain, "to_address": target.identity.address(target.address),
            "memo": (refund ? "REFUND:" : "OUT:") + inbound,
            "coins": [["asset": target.pool, "amount": refund ? "190000000" : "100000000"]]]
        let data: [String: Any] = [
            "tx": ["id": inbound, "chain": from.chain, "from_address": from.identity.address(from.address),
                   "coins": [["asset": from.pool, "amount": "200000000"]]] as [String: Any],
            "stages": ["inbound_finalised": ["completed": true], "swap_finalised": ["completed": !refund && !pending]],
            "planned_out_txs": [["refund": refund, "to_address": target.identity.address(target.address)]],
            "out_txs": pending ? [] : [output]
        ]
        return try JSONSerialization.data(withJSONObject: data)
    }

    /// Supply a separate receiving-ledger row. The status response alone must
    /// never settle an external transfer, even if THORNode shows an outbound.
    func indexCredit(_ target: Suite.Leg, hash: String, amount: String) async throws {
        let transaction = target.network + ":" + hash
        try await db.pool.write { sql in
            try TransactionRecord(id: transaction, networkID: target.network, hash: hash, state: "confirmed",
                blockHeight: 111, timestamp: 111, updatedAt: 111).insert(sql)
            let activity = target.account + ":" + hash + ":" + target.identity.reference
            try ActivityRecord(id: activity, walletID: Suite.wallet, accountID: target.account, networkID: target.network,
                transactionID: transaction, assetID: target.record.id, direction: "incoming", amountAtomic: amount,
                counterparty: "", timestamp: 111).insert(sql)
            if target.network == "solana" {
                try sql.execute(sql: "INSERT INTO solanaActivity(activityID,owner) VALUES(?,?)", arguments: [activity, target.address])
            }
        }
    }

    @MainActor func settle(hash: String, accounts: [AccountRecord], refund: Bool) async throws {
        let target = refund ? from : to
        let amount = try target.atomic(refund ? "190000000" : "100000000")
        guard let saved = try await db.nativeSwapOrders(walletID: Suite.wallet, id: id()).first,
              saved.hash == hash, saved.chainState == "confirmed", saved.outcome == "pending", saved.payout == nil
        else { throw Failure.journal }
        let tx: String
        switch target.chain {
        case "SOL": tx = SolanaSendCrypto.encode(Data(SHA512.hash(data: Data(hash.utf8))))
        case "THOR": tx = String(repeating: "0", count: 64)
        default: tx = Suite.digest(Data(hash.utf8)).uppercased()
        }
        let reference = target.asset.network.chain.isEVM ? "0x" + tx.lowercased() :
            ["SOL", "XRP"].contains(target.chain) ? tx : tx.lowercased()
        func read(pending: Bool, unrelated: Bool = false) async throws -> (payout: NativeSwapPayout?, refund: Bool) {
            let payload = try status(hash: hash, target: target, outbound: tx, refund: refund, pending: pending)
            let client = ThorchainClient(transport: Suite.LocalNode(from: from, to: to, status: payload))
            return try await OathThorchainSwap.payout(saved, database: db, accounts: accounts, client: client) { request, network in
                guard network.id == target.asset.network.id else { throw Failure.credit }
                if unrelated {
                    return BridgePayout(asset: request.asset, recipient: target.vault, hash: request.hash, amount: request.amount)
                }
                return try await db.indexedBridgeCredit(request, sourceAccountID: from.account)
            }
        }
        let waiting = try await read(pending: true)
        guard waiting.payout == nil, waiting.refund == refund else { throw Failure.outcome }
        if target.chain != "THOR" {
            guard try await read(pending: false, unrelated: true).payout == nil else { throw Failure.credit }
            guard try await read(pending: false).payout == nil else { throw Failure.credit }
            try await indexCredit(target, hash: reference, amount: amount)
            if target.chain == "SOL", refund {
                guard let original = accounts.first(where: { $0.id == target.account }), original.address != target.address
                else { throw Failure.fixture }
                let wrongOwner = BridgePayout(asset: target.record, recipient: original.address, hash: reference, amount: amount)
                guard try await db.indexedBridgeCredit(wrongOwner, sourceAccountID: from.account) == nil else { throw Failure.credit }
            }
        }
        let result = try await read(pending: false)
        guard let payout = result.payout, result.refund == refund, payout.amount == amount,
              payout.hash == reference, payout.recipient == target.address,
              payout.network == target.network, payout.reference == target.identity.reference else { throw Failure.credit }
        try await db.settleNativeSwap(id: id(), outcome: refund ? "refunded" : "complete", payout: payout)
        // A delayed duplicate failure must never overwrite a settled credit.
        try await db.settleNativeSwap(id: id(), outcome: "failed")
        try await verifyStored(refund: refund)
    }

    func verifyStored(refund: Bool) async throws {
        let target = refund ? from : to
        let expected = try target.atomic(refund ? "190000000" : "100000000")
        guard let row = try await db.nativeSwapOrders(walletID: Suite.wallet, id: id()).first,
              row.outcome == (refund ? "refunded" : "complete"), row.settledAt != nil,
              row.payout?.amount == expected, row.payout?.network == target.network,
              row.payout?.reference == target.identity.reference, row.payout?.recipient == target.address,
              row.failureReason == nil else { throw Failure.outcome }
    }
}

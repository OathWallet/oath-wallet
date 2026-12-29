#!/usr/bin/env python3
"""Check the production native-deposit matchers and one-use vault grants on macOS.

The host replaces storage/authentication dependencies with disposable values. It
does not open a wallet, access Keychain, prompt for authentication or use a network.
"""
from pathlib import Path
import re
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "OathAtmosphere/Wallet/OathWalletVault.swift").read_text()


def member(name):
    start = source.index("    " + name)
    return source[start:source.index("\n    }", start) + len("\n    }")]


matchers = []
quotes = []
for family, kind in [("Bitcoin", "utxo"), ("Solana", "solana"), ("Tron", "tron"), ("Thorchain", "thor"), ("Xrpl", "xrpl")]:
    method = member("func sign" + family + "Send(")
    binding = re.search(r"if let approved = try swapSigningContents\((.*?)matches: \{(.*?)\n        \}\) \{\n            opened = approved\n        \} else if", method, re.S)
    assert binding and "sendID: sendID" in binding[1], family
    quote_source = (root / ('OathAtmosphere/Send/Oath' + family + 'SendService.swift')).read_text()
    start = quote_source.index('struct Oath' + family + 'Quote:')
    quotes.append(quote_source[start:quote_source.index('\n}', start) + 2])
    matchers.append('case "' + kind + '":\n    guard case .' + kind + '(let quote) = expected else { return false }\n' + binding[2])

swift = r'''
import Foundation
enum Failure: Error { case changed, expired, test }
typealias OathSwapFailure = Failure
typealias OathVaultContents = Int
typealias BitcoinSendPlan = Int
typealias SolanaSendPlan = Int
typealias TronSendPlan = Int
typealias ThorchainSendPlan = Int
typealias XrplSendPlan = Int
QUOTES
enum Deposit: Sendable {
    case utxo(OathBitcoinQuote), solana(OathSolanaQuote), tron(OathTronQuote), thor(OathThorchainQuote), xrpl(OathXrplQuote)
}
func quote(_ kind: String, wallet: String, account: String, asset: String, plan: Int) -> Deposit {
    switch kind {
    case "utxo": .utxo(.init(walletID: wallet, accountID: account, plan: plan))
    case "solana": .solana(.init(walletID: wallet, accountID: account, assetID: asset, plan: plan))
    case "tron": .tron(.init(walletID: wallet, accountID: account, assetID: asset, plan: plan))
    case "thor": .thor(.init(walletID: wallet, accountID: account, assetID: asset, plan: plan))
    default: .xrpl(.init(walletID: wallet, accountID: account, assetID: asset, plan: plan))
    }
}
enum OathSwapSigner { enum Plan: Sendable { case deposit(Deposit) } }
struct Sender: Sendable { let walletID, id: String }
struct Checkout: Sendable { let sender: Sender }
struct Prepared: Sendable { let id = "swap:fixture"; let plan: OathSwapSigner.Plan }
struct Draft: Sendable {
    let checkout: Checkout; let plan: Prepared; let current: Bool
    func matches(_ other: Checkout, maximumAge: Duration) -> Bool { current }
}
struct Terms: Sendable {
    struct Leg: Sendable { let senderID = "account" }
    let walletID: String; let legs = [Leg()]
    func check(now: Date) throws {}
}
struct OathSwapRouteTicket: Sendable {
    @TaskLocal static var current: Self?
    let record = "", account = "account", leg = 0, id = "swap:fixture"
    let plan: OathSwapSigner.Plan
}
func matches(_ kind: String, candidate: OathSwapSigner.Plan, expected: Deposit, permissionAuthorization: UUID? = nil) -> Bool {
    let check: (OathSwapSigner.Plan) -> Bool = { value in
        func evaluate(_ value: OathSwapSigner.Plan) -> Bool {
            switch kind {
MATCHERS
            default: return false
            }
        }
        return evaluate(value)
    }
    return check(candidate)
}
actor Vault {
    @TaskLocal static var directSwapID: UUID?
    struct Profile { let id = UUID() }
    let profile: Profile? = Profile(), contents: Int? = 1
    var directSwapGrants: [UUID: (draft: Draft, expiry: ContinuousClock.Instant?)] = [:]
    func verifiedSwapRoute(_ value: String) throws -> Terms { throw Failure.changed }
GRANT
    func run(_ kind: String, mutation: String) throws -> Int {
        let wallet = profile!.id.uuidString
        let original = quote(kind, wallet: wallet, account: "account", asset: "native", plan: 7)
        let expected = quote(kind, wallet: mutation == "wallet" ? UUID().uuidString : wallet,
            account: mutation == "account" ? "other" : "account", asset: mutation == "asset" ? "other" : "native",
            plan: mutation == "plan" ? 8 : 7)
        let family = kind == "utxo" ? "solana" : "utxo"
        let deposit = mutation == "family" ? quote(family, wallet: wallet, account: "account", asset: "native", plan: 7) : original
        let id = UUID()
        if mutation != "missing" {
            directSwapGrants[id] = (Draft(checkout: .init(sender: .init(walletID: wallet, id: "account")),
                plan: .init(plan: .deposit(deposit)), current: mutation != "stale"),
                mutation == "expired" ? .now.advanced(by: .seconds(-1)) : nil)
        }
        defer { directSwapGrants.removeValue(forKey: id) }
        let permission: UUID? = mutation == "permission" ? UUID() : nil
        let send = mutation == "send" ? "other" : "swap:fixture"
        return try Self.$directSwapID.withValue(id) {
            func consume() throws -> Int? {
                try swapSigningContents(walletID: mutation == "wallet" ? UUID().uuidString : wallet, accountID: mutation == "account" ? "other" : "account", sendID: send,
                    matches: { matches(kind, candidate: $0, expected: expected, permissionAuthorization: permission) })
            }
            if mutation == "exact" {
                guard try consume() == 1 else { throw Failure.test }
                do { _ = try consume(); throw Failure.test } catch Failure.changed {}
                return 2
            }
            do { _ = try consume(); throw Failure.test }
            catch Failure.changed { return 1 }
            catch Failure.expired { return 1 }
        }
    }
    func ordinarySigning() throws -> Bool {
        try swapSigningContents(walletID: profile!.id.uuidString, accountID: "account", sendID: "ordinary", matches: { _ in true }) == nil
    }
}
@main struct Check {
    static func main() async throws {
        let vault = Vault(); var count = 0
        for kind in ["utxo", "solana", "tron", "thor", "xrpl"] {
            for mutation in ["exact", "wallet", "account", "asset", "plan", "send", "family", "stale", "expired", "missing"] {
                if kind == "utxo" && mutation == "asset" { continue }
                count += try await vault.run(kind, mutation: mutation)
            }
            if kind == "solana" || kind == "tron" { count += try await vault.run(kind, mutation: "permission") }
        }
        let ordinary = try await vault.ordinarySigning()
        precondition(ordinary); count += 1
        print("Passed \(count) production native-swap grant checks: exact quote, wallet/account/asset/plan/send binding, permission isolation, expiry, stale drafts, missing grants, replay and ordinary signing.")
    }
}
'''
swift = swift.replace("MATCHERS", "\n".join(matchers).replace("$0", "value"))
swift = swift.replace("QUOTES", "\n".join(quotes))
swift = swift.replace("GRANT", member("private func swapSigningContents(").replace("private func", "func", 1))
with tempfile.TemporaryDirectory(prefix="oath-native-swap-authorization-") as directory:
    work = Path(directory)
    program = work / "Check.swift"
    program.write_text(swift)
    subprocess.run(["swiftc", "-swift-version", "6", "-parse-as-library", str(program), "-o", str(work / "check")], check=True)
    subprocess.run([str(work / "check")], check=True, timeout=30)

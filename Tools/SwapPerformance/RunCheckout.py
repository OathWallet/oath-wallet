"""Benchmark a checkout revision with synthetic funding, signing and RPC, and a durable SQLite journal."""
import argparse
import json
from pathlib import Path
import subprocess
import tempfile


HERE = Path(__file__).resolve().parent


def member(source, declaration):
    lines = source.splitlines(keepends=True)
    start = next(i for i, line in enumerate(lines) if line.startswith("    " + declaration))
    end = next(i for i in range(start + 1, len(lines)) if lines[i].rstrip() == "    }")
    return "".join(lines[start:end + 1]).replace("    private func ", "    func ", 1)


def swift_orchestration(root):
    def read(relative):
        return (root / "OathAtmosphere" / relative).read_text()

    editor = read("Swap/OathSwapEditor.swift")
    confirmation = read("Swap/OathNativeSwapConfirmation.swift")
    signer = read("Swap/OathSwapSigner.swift")
    evm = read("Send/OathEVMSendService.swift")
    optimized = "await didJournal()" in signer
    single_review = "enum OathSwapDirectExecution" in confirmation
    body = ["import Foundation\nimport OathDiagnostics\nextension CheckoutShell {"]
    body.append(member(editor, "private func assessFunding("))
    if single_review:
        body.append("}")
        body.append(confirmation[confirmation.index("@MainActor enum OathSwapDirectExecution"):confirmation.index("struct OathSwapReceipt:")])
        body.append("extension OathSwapCheckout {" + member(read("Swap/OathSwapCheckout.swift"), "func withMinimum(") + "}")
    else:
        body.extend(member(confirmation, "private func " + name + "(")
                    for name in ("prepare", "sign", "authorize", "showReceipt"))
        body.append("}")
    if optimized:
        funding = read("Swap/OathSwapFunding.swift")
        checkout = read("Swap/OathSwapCheckout.swift")
        transaction = read("Swap/OathLiFiTransaction.swift")
        body.extend([
            funding[funding.index("actor OathSwapBalanceReads"):],
            "actor OathSwapReadFlights" + read("Swap/OathLiFiCatalog.swift").split("actor OathSwapReadFlights", 1)[1].split("actor OathLiFiCatalog")[0],
            checkout[checkout.index("struct OathSwapPreparation"):],
            "extension OathSwapCheckout {" + member(checkout, "func matchesTerms(") + "}",
            transaction[transaction.index("final class OathSwapBroadcastGate"):],
        ])
    else:
        body.append("struct OathSwapPreparation { let checkout: OathSwapCheckout, plan: OathSwapSigner.Prepared, received: ContinuousClock.Instant }")

    body.append("""
    extension OathSwapSigner {
        @MainActor static func submit(_ prepared: Prepared, order: OathSwapCheckout, vault: Vault,
            digits: [UInt8]?, reason: String, didJournal: @escaping @MainActor @Sendable () async -> Void = {},
            authorize: @escaping @Sendable () async throws -> Void) async throws -> String {
            let db = vault, client = vault, walletID = order.sender.walletID, accountID = order.sender.id, id = prepared.id
    """)
    if optimized:
        start = signer.index("        guard OathSwapBroadcastGate.shared.claim(id)")
        end = signer.index("            return existing.hash", start)
        body.append(signer[start:signer.index("\n        }", end) + len("\n        }")])
    else:
        body.append("try await authorize()")

    # Substitute equal-duration reads for the real balance and adapter preflights.
    # EVM performs its network recheck inside the coordinator after the funding join.
    parallel = "async let funding: Void" in signer
    body.append("async let funding: Void = vault.finalBalance()" if parallel else "try await vault.finalBalance()")
    body.append("switch vault.family {")
    for family in ("evm", "solana", "bitcoin", "stellar", "sui", "tron"):
        body.append("case ." + family + ":")
        if parallel and family == "evm":
            body.append("try await funding")
        body.append("try await vault.finalNetworkPreflight()")
        if parallel and family != "evm":
            body.append("try await funding")
        body.append("try await authorize()")
        if family == "evm":
            body.append('let signed = JournalRow(), quote = prepared.quote; var committedSubmission: ReceiptResponse?, stage = ""')
            start = evm.index("            try await db.journalEVMSignature")
            end = evm.index("            let outcome:", start)
            body.append(evm[start:end].replace("await didJournal?()", "await didJournal()")
                        .replace("connection(quote.plan.network)", "client"))
            body.append("_ = (receipt, committedSubmission, stage); return signed.hash")
        else:
            name = {"solana": "Solana", "bitcoin": "Bitcoin", "stellar": "Stellar", "sui": "Sui", "tron": "Tron"}[family]
            body.append({"solana": "let bytes = 1, request = 1", "bitcoin": "let review = Review(), value = 1",
                         "stellar": "let signed = JournalRow(), review = 1", "sui": "let review = Review(), transaction = 1",
                         "tron": "let signed = JournalRow()"}[family])
            journal = "let stored = try await db.journalWalletConnect" + name if family != "tron" else "try await db.journalTronSwap"
            start = signer.index("            " + journal)
            end = signer.index("\n", signer.index("            return ", start))
            body.append(signer[start:end])
    body.append("} } }")
    # SwiftUI's production view is a value type. The host shell is a reference type.
    text = "\n".join(body).replace("MainActor.run { try authorize", "MainActor.run { [self] in try authorize")
    text = text.replace("reason: strings.text(title), didJournal: {", "reason: strings.text(title), didJournal: { [self] in")
    return text, optimized, single_review


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("source", "output", "diagnostics"):
        parser.add_argument("--" + name, type=Path, required=True)
    parser.add_argument("--iterations", type=int, default=20)
    args = parser.parse_args()
    if args.iterations < 1:
        parser.error("--iterations must be positive")
    source, optimized, single_review = swift_orchestration(args.source.resolve())
    diagnostics = args.diagnostics.resolve()
    with tempfile.TemporaryDirectory(prefix="oath-checkout-benchmark-") as directory:
        temp = Path(directory)
        (temp / "orchestration.swift").write_text(source)
        bundle = "OathDiagnostics_OathDiagnostics.bundle"
        (temp / bundle).symlink_to(diagnostics / bundle)
        command = ["swiftc", "-swift-version", "6", "-O"]
        if single_review:
            command.extend(["-D", "SINGLE_REVIEW"])
        if optimized:
            command.extend(["-D", "OPTIMIZED"])
        command.extend(["-I", str(diagnostics), str(HERE / "CheckoutFixture.swift"), str(HERE / "CheckoutBenchmark.swift"),
                        str(temp / "orchestration.swift"), str(diagnostics / "OathDiagnostics.o"), "-o", str(temp / "checkout")])
        subprocess.run(command, check=True)
        raw = subprocess.check_output([str(temp / "checkout"), str(args.iterations)])
        args.output.write_text(json.dumps(json.loads(raw), indent=2) + "\n")


if __name__ == "__main__":
    main()

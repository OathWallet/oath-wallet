"""Run the production swap handoff and vault grant on the host with controlled authentication and RPC."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
app = root / "OathAtmosphere"
sheet = (app / "Swap/OathSwapSheet.swift").read_text()
vault = (app / "Wallet/OathWalletVault.swift").read_text()


def member(text, declaration):
    start = text.index("    " + declaration)
    end = text.index("\n    }", start)
    return text[start:end + len("\n    }")]


# Keep one entry point for each supported signing family. Each closure verifies the actual
# transaction passed to that signer independently of the existence of an authenticated task.
assert vault.count("if let approved = try swapSigningContents(") == 11
assert "sendID: sendID, matches:" in vault
for family in ("sui", "stellar", "tron"):
    assert f"case .{family}(let plan) = $0 {{ return plan == review && plan.request == request }}" in vault
assert "case .solana(let approved, _) = $0 { return approved == request }" in vault
assert "case .bitcoin(let approved) = $0 { return address == nil && approved == plan && approved.request == request }" in vault
assert "case .evm(let approved) = $0 { return approved == quote }" in vault
session = (app / "Wallet/OathWalletSession.swift").read_text()
assert "foregroundVisit = UUID()" in member(session, "func enteredBackground(")
assert "directSwapGrants.removeAll()" in member(vault, "func lock()")
assert "didHandoff()" in member(sheet, "private func execute(")
assert "case OathWalletError.wrongPasscode: phase = .passcode" in sheet
assert "OathBiometricCredentialError.cancelled: cancelAuthorization()" in sheet
assert "saveNativeSwapRoute" in member((app / "Swap/OathSwapRouteExecution.swift").read_text(), "static func saveAuthorized(")
assert "OathSwapDirectExecution.submit" in member(sheet, "func start(digits:")

catalog = (app / "Swap/OathLiFiCatalog.swift").read_text()
timing = catalog[catalog.index("enum OathSwapTiming"):catalog.index("/// Share a read")]
extracted = "import Foundation\nimport os\n" + timing + "\nextension Vault {\n"
for name in ("func authenticateSecurityAccess(", "func authorizeSwapRoute(", "func withSwapConsent(", "func withValidatedSwap(", "func withDirectSwapAuthorization(",
             "private func swapSigningContents("):
    extracted += member(vault, name).replace("private func", "func", 1) + "\n"
extracted += "}\nextension Submission {\n"
for name in ("private func checkConsent(", "func start(digits:", "private func process("):
    extracted += member(sheet, name) + "\n"
quoted = sheet[sheet.index("@MainActor private struct OathQuotedSubmission"):]
extracted += "}\nextension Quoted {\n"
for name in ("private func checkSession(", "func start(digits:", "private func handoff("):
    extracted += member(quoted, name) + "\n"
activity = (app / "Swap/OathSwapActivityModel.swift").read_text()
extracted += "}\nextension Activity {\n" + member(activity, "func handoff(") + "\n}"
funding = (app / "Swap/OathSwapFunding.swift").read_text()
extracted += "\n" + funding[funding.index("@MainActor final class OathSwapWork"):funding.index("extension OathSwapFunding {")]
with tempfile.TemporaryDirectory(prefix="oath-handoff-") as tmp:
    path = Path(tmp)
    (path / "Production.swift").write_text(extracted)
    subprocess.run(["swiftc", "-swift-version", "6", str(root / "Tools/CheckSwapHandoff.swift"),
                    str(path / "Production.swift"), "-o", str(path / "check")], check=True)
    subprocess.run([str(path / "check")], check=True, timeout=30)

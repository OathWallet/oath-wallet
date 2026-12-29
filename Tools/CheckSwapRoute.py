"""Route checks on macOS. --thorchain-signing runs locally, separate from unsigned live checks."""
import json
import os
import re
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile


def main():
    root = Path(__file__).resolve().parents[1]
    signing = sys.argv[1:2] == ["--thorchain-signing"]
    sources = [
        "Swap/OathUniswapQuote", "Swap/OathThorchainSwap", "Swap/OathUniswapCalldata", "Swap/OathUniswapClient", "Swap/OathSwapProviderChoice",
        "Import/OathImportCatalog", "Localization/OathStringKey", "Send/OathSendAmount",
        "Swap/OathLiFiCatalog", "Swap/OathLiFiEVMTransaction", "Swap/OathLiFiTransaction",
        "Swap/OathSolanaSwap", "Swap/OathSwapCatalogStorage", "Swap/OathSwapMaximum",
        "Swap/OathSwapPreview", "Swap/OathSwapReceiptStatus", "Swap/OathSwapRoute", "Swap/OathSwapSelection",
    ]
    with tempfile.TemporaryDirectory(prefix="oath-route-check-") as directory:
        package = Path(directory)
        target = package / "Sources" / "RouteCheck"
        target.mkdir(parents=True)
        for name in sources:
            shutil.copy2(root / "OathAtmosphere" / (name + ".swift"), target)
        consent = (root / "OathAtmosphere/Swap/OathSwapCheckout.swift").read_text()
        selection = (root / "OathAtmosphere/Swap/OathSwapSheet.swift").read_text()
        (target / "Consent.swift").write_text("import Foundation\nimport OathAnkr\n" +
            consent[consent.index("struct OathSwapConsent:"):] +
            selection[selection.index("enum OathReviewedSwap:"):selection.index("struct OathSwapSheet:")])
        for check in ["CheckThorchainLive.swift", "CheckThorchainSwap.swift", "CheckSwapConsent.swift", "CheckSwapRoute.swift", "CheckSwapQuoteRecovery.swift", "CheckUniswap.swift", "CheckSwapChainMatrix.swift"]:
            shutil.copy2(root / "Tools" / check, target)
        products = ["OathAnkr", "OathDiagnostics"]
        settings = ""
        if signing:
            products += ["OathBitcoin", "OathDatabase"]
            settings = ', swiftSettings: [.define("THORCHAIN_SIGNING_TESTS")]'
            shutil.copy2(root / "Tools/CheckThorchainSigning.swift", target)
            shutil.copy2(root / "OathAtmosphere/Swap/OathThorchainSettlement.swift", target)
            shutil.copy2(root / "OathAtmosphere/Assets/OathTransactionExplorer.swift", target)
        dependencies = ", ".join(f".package(path: {json.dumps(str(root / 'Packages' / name))})"
                                 for name in products)
        (package / "Package.swift").write_text(f"""// swift-tools-version: 6.1
import PackageDescription
let package = Package(name: "RouteCheck", platforms: [.macOS("15.5")], dependencies: [{dependencies}],
    targets: [.executableTarget(name: "RouteCheck", dependencies: {json.dumps(products)}{settings})],
    swiftLanguageModes: [.v6])
""")
        # The signer uses a different package graph and test-only imports.
        scratch = "oath-thorchain-signing-host-build" if signing else "oath-swap-route-host-build"
        build = Path(tempfile.gettempdir()) / scratch
        arguments = ["--package-path", str(package), "--scratch-path", str(build), "--build-system", "native"]
        subprocess.run(["swift", "build", *arguments, "--product", "RouteCheck"], check=True)
        binary = Path(subprocess.check_output(["swift", "build", *arguments, "--show-bin-path"], text=True).strip())
        shutil.copy2(root / "OathApp/Resources/UniswapDeployments.json", binary)
        shutil.copy2(root / "OathApp/Resources/LiFiSwapDefaults.json", binary)
        if "--write-wallet-networks" not in sys.argv:
            shutil.copy2(root / "OathApp/Resources/SwapWalletNetworks.json", binary)
        registry = dict((chain_id, chain) for chain, chain_id in re.findall(
            r'\.init\(chain: \.(\w+), chainID: (\d+)',
            (root / "OathAtmosphere/Tokens/OathTokenNetwork.swift").read_text()))
        (binary / "SwapTestRegistry.json").write_text(json.dumps(registry))
        environment = dict(os.environ, OATH_UNISWAP_FIXTURES=str(root / "Tools/Fixtures/Uniswap"))
        subprocess.run([str(binary / "RouteCheck"), *sys.argv[1:]], check=True, env=environment)


if __name__ == "__main__":
    main()

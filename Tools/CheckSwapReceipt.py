#!/usr/bin/env python3
"""Exercise production receipt policy on the host, without wallets, signing, or a simulator."""
import json
from pathlib import Path
import shutil
import subprocess
import tempfile


def main():
    root = Path(__file__).resolve().parents[1]
    with tempfile.TemporaryDirectory(prefix="oath-receipt-check-") as folder:
        package = Path(folder)
        target = package / "Sources" / "ReceiptCheck"
        target.mkdir(parents=True)
        for name in ["Localization/OathStringKey", "Send/OathSendAmount", "Swap/OathSwapReceiptStatus", "Swap/OathSwapReceiptPresentation", "Swap/OathSwapSettlementLoop", "Swap/OathSwapActivityItem"]:
            shutil.copy2(root / "OathAtmosphere" / (name + ".swift"), target)
        shutil.copy2(root / "Tools/CheckSwapReceipt.swift", target)
        shutil.copy2(root / "Tools/CheckSwapSettlementLoop.swift", target)
        shutil.copy2(root / "Tools/CheckSwapActivity.swift", target)
        dependency = json.dumps(str(root / "Packages/OathDatabase"))
        (package / "Package.swift").write_text(f'''// swift-tools-version: 6.1
import PackageDescription
let package = Package(name: "ReceiptCheck", platforms: [.macOS("15.5")],
    dependencies: [.package(path: {dependency})],
    targets: [.executableTarget(name: "ReceiptCheck", dependencies: ["OathDatabase"])], swiftLanguageModes: [.v6])
''')
        subprocess.run(["swift", "run", "--package-path", folder, "--scratch-path", "/tmp/oath-receipt-policy-build",
                        "--build-system", "native", "--jobs", "4", "ReceiptCheck",
                        str(root / "OathApp/Resources/LiFiSwapDefaults.json")], check=True)


if __name__ == "__main__":
    main()

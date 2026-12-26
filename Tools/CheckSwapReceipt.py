#!/usr/bin/env python3
"""Exercise production receipt policy on the host, without wallets, signing, or a simulator."""
import json
from pathlib import Path
import shutil
import subprocess
import tempfile


def main():
    root = Path(__file__).resolve().parents[1]
    # All receipt states must share the same native, content-sized scroll container.
    sheet = (root / "OathAtmosphere/Swap/OathSwapActivitySheet.swift").read_text()
    assert "OathContentSizedSheet(" in sheet and "tracksIntrinsicHeight: true" in sheet
    assert ".presentationDetents(" not in sheet and "ScrollView {" not in sheet
    assert "model.item(selectedID)" in sheet and "model.acknowledge(current.id)" in sheet
    with tempfile.TemporaryDirectory(prefix="oath-receipt-check-") as folder:
        package = Path(folder)
        target = package / "Sources" / "ReceiptCheck"
        target.mkdir(parents=True)
        for name in ["Localization/OathStringKey", "Send/OathSendAmount", "Swap/OathSwapReceiptStatus", "Swap/OathSwapReceiptPresentation", "Swap/OathSwapSettlementLoop", "Swap/OathSwapActivityItem"]:
            shutil.copy2(root / "OathAtmosphere" / (name + ".swift"), target)
        shutil.copy2(root / "Tools/CheckSwapReceipt.swift", target)
        shutil.copy2(root / "Tools/CheckSwapSettlementLoop.swift", target)
        shutil.copy2(root / "Tools/CheckSwapActivity.swift", target)
        # Run the actual presentation/queue code. The host supplies receipt
        # snapshots directly, so omit only the vault and database readers.
        model = (root / "OathAtmosphere/Swap/OathSwapActivityModel.swift").read_text()
        (target / "ActivityModel.swift").write_text(
            "import Foundation\nimport Observation\n" +
            model[model.index("@MainActor @Observable final class OathSwapActivityModel"):model.index("    func checkUncertain(")] +
            model[model.index("    func dismissBanner("):model.index("    func observe(walletID:")] + "}\n")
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

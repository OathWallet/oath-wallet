#!/usr/bin/env python3
"""Render the production shared wallet summary on the Mac host; no simulator."""
from pathlib import Path
import re
import subprocess
import tempfile
import sys

root = Path(__file__).resolve().parents[1]


def declaration(path, name):
    text = (root / path).read_text()
    start = text.index(name)
    opening = text.index("{", start)
    depth = 1
    end = opening + 1
    while depth:
        depth += (text[end] == "{") - (text[end] == "}")
        end += 1
    return text[start:end]


# The app entry points must retain the common composition, not merely import it.
for path in ["Home/OathHomeScreen.swift", "Assets/OathAssetDetailScreen.swift"]:
    source = (root / "OathAtmosphere" / path).read_text()
    summary = source.split("private func summary(", 1)[1].split("\n    private ", 1)[0]
    assert re.search(r"OathWalletSummary(?:\([^)]*\))?\s*\{", summary) and "OathWalletBalance(" in summary
    assert ".font(.system(size:" not in summary and "OathWalletSummaryLayout(" not in summary
    assert "OathWalletHeaderBackground" not in source
    assert "OathSurfaceColors.groupedCanvas" in source
    prefix = "home" if path.startswith("Home/") else "asset"
    assert "actions:" not in summary and ".oathBottomActions { transferActions }" in source
    footer = declaration("OathAtmosphere/" + path, "private var transferActions:")
    assert f'OathWalletTransferActions(identifierPrefix: "{prefix}"' in footer
    assert "sheet = .send" in footer and "sheet = .receive" in footer
    if prefix == "home":
        assert "onSwap:" not in footer
        assert "OathWalletSummary(topInset: 16)" in summary
        assert "timing: .fixed(.seconds(2))" in source and "try await session.refresh()" in source
    else:
        assert "onSwap:" in footer and "await openSwap(holding)" in footer
        assert "receiveEnabled: receiveAddress != nil" in footer
        assert "scannedRecipient = nil" in footer and "scanUsesCurrentAsset = true" in footer
        assert "timing: .fixed(.milliseconds(1_500))" in source and "action: refresh" in source
        assert "OathBalanceText(value: strings.invariant(format.native(holding.nativeDisplayValue, ticker: holding.symbol))" in summary

actions = "OathAtmosphere/Shared/OathActionButton.swift"
glass = declaration(actions, "extension View {")
assert "#available(iOS 26.0" in glass
for style in ("glass", "glassProminent", "bordered", "borderedProminent"):
    assert f"buttonStyle(.{style})" in glass
buttons = declaration("OathAtmosphere/Home/OathWalletSummary.swift", "struct OathWalletTransferActions:")
send, remaining = buttons.split("OathButton(action: onReceive)", 1)
receive, swap = remaining.split("if let onSwap", 1)
assert ".oathGlassButton()" in send and ".oathGlassButton()" in swap
assert ".oathGlassButton(prominent: true)" in receive and ".disabled(!receiveEnabled)" in receive
assert buttons.count(".tint(") == 1 and ".tint(OathOnboardingColors.blue)" in receive
assert not any(style in buttons for style in ("Image(", ".oathFont(", ".font(", ".bold("))
assert buttons.count("systemImage:") == 1 and 'Label(strings.text(.historySwap), systemImage: "arrow.left.arrow.right")' in buttons
assert ".labelStyle(.iconOnly)" in buttons and ".buttonBorderShape(.circle)" in buttons
for action in ("send", "receive"):
    assert f'Text(strings.text(.{action})).fontWeight(.semibold)' in buttons

with tempfile.TemporaryDirectory(prefix="oath-wallet-summary-") as temporary:
    work = Path(temporary)
    styles = work / "Styles.swift"
    styles.write_text("\n".join([
        "import SwiftUI",
        declaration("OathAtmosphere/OathOnboardingScreen.swift", "enum OathOnboardingColors"),
        glass,
        declaration(actions, "enum OathActionAppearance"),
        declaration(actions, "private struct OathActionStyle:"),
        "extension View {", declaration(actions, "func oathActionStyle("), "}",
    ]))
    executable = work / "CheckWalletSummary"
    subprocess.run(["swiftc", str(styles),
                    str(root / "OathAtmosphere/Shared/OathActionMetrics.swift"),
                    str(root / "OathAtmosphere/Shared/OathBalanceConcealment.swift"),
                    str(root / "OathAtmosphere/Home/OathWalletSummary.swift"),
                    str(root / "Tools/CheckWalletSummary.swift"), "-o", str(executable)], check=True)
    subprocess.run([str(executable), *sys.argv[1:]], check=True)

#!/usr/bin/env python3
"""Host-only checks of production Home presentation. Synthetic balances only."""
from pathlib import Path
import json
import shutil
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
# The host builder cannot mount UIKit views. Check the production input wiring
# as well, so a device-locale regression cannot pass formatter-only tests.
home = (root / "OathAtmosphere/Home/OathHomeScreen.swift").read_text()
session = (root / "OathAtmosphere/Wallet/OathWalletSession.swift").read_text()
fallback = home.split("private var totalBalance: AttributedString {", 1)[1].split("private func summary(", 1)[0]
startup = session.split("private func prepareHomeDisplaySnapshot(", 1)[1].split("let prepared =", 1)[0]
assert "locale: strings.language.locale" in fallback and ".autoupdatingCurrent" not in fallback
assert "formattingLocale: strings.language.locale.identifier" in home
assert 'snapshot.settings["language"]' in startup and "preference.resolve().locale.identifier" in startup
assert "formattingLocale: locale, sortingLocale: locale" in startup
assert "formattingLocale: Locale.autoupdatingCurrent" not in home + session
swap = (root / "OathAtmosphere/Swap/OathSwapEditor.swift").read_text()
assert "observeSwapHoldings(" in swap
assert "assetFilter" not in swap and "homeHoldings(" not in swap and "hiddenAssetIDs" not in swap
picker = (root / "OathAtmosphere/Swap/OathSwapPickerBalances.swift").read_text()
assert "homeIDs" not in picker and "homeOrder" not in picker
filters = (root / "OathAtmosphere/Home/OathAssetFilterSheet.swift").read_text()
assert "OathDoneButton" not in filters and "onApply" not in filters
assert "filters.reset()" in filters and "assetFilterReset" in filters
assert "interactiveDismissDisabled" not in filters and ".disabled(saving)" not in filters
for field in ["sort", "networkIDs", "groupsTokensByChain", "hidesUnverifiedTokens", "hidesZeroBalances"]:
    assert "binding(\\." + field + ")" in filters
assert "filters.setMinimum($0)" in filters and "filters.setMaximum($0)" in filters
with tempfile.TemporaryDirectory(prefix="oath-home-portfolio-") as temporary:
    work = Path(temporary)
    source = work / "Sources/HomeChecks"
    source.mkdir(parents=True)
    for file in ["Home/OathHomePortfolioModel.swift", "Home/OathAssetAmountFormat.swift", "Home/OathAssetFilterModel.swift",
                 "Tokens/OathAssetSearchScope.swift", "Send/OathSendAmount.swift",
                 "Swap/OathSwapPreview.swift", "Swap/OathSwapPickerBalances.swift", "Swap/OathSwapScreenState.swift", "Scanner/OathScanAddress.swift",
                 "Swap/OathSwapSelection.swift", "Swap/OathLiFiCatalog.swift", "Swap/OathSwapCatalogStorage.swift",
                 "Swap/OathUniswapQuote.swift", "Swap/OathThorchainSwap.swift", "Swap/OathUniswapCalldata.swift", "Swap/OathSwapProviderChoice.swift", "Swap/OathLiFiTransaction.swift", "Swap/OathLiFiEVMTransaction.swift", "Swap/OathSolanaSwap.swift",
                 "Swap/OathSwapRoute.swift", "Swap/OathSwapMaximum.swift",
                 "Import/OathImportCatalog.swift", "Localization/OathLocalization.swift",
                 "Localization/OathLanguageCatalog.swift", "Localization/OathStringKey.swift"]:
        shutil.copyfile(root / "OathAtmosphere" / file, source / Path(file).name)
    shutil.copyfile(root / "Tools/CheckHomePortfolio.swift", source / "CheckHomePortfolio.swift")
    shutil.copyfile(root / "Tools/CheckLiveAssetFilters.swift", source / "CheckLiveAssetFilters.swift")
    shutil.copyfile(root / "Tools/CheckSwapWalletTokens.swift", source / "CheckSwapWalletTokens.swift")
    shutil.copyfile(root / "Tools/CheckSwapResponsiveness.swift", source / "CheckSwapResponsiveness.swift")
    restoration = (root / "OathAtmosphere/Wallet/OathWalletRestoration.swift").read_text()
    family = restoration[restoration.index("extension HDAccountFamily {"):restoration.index("extension HomeAccountSelection {")]
    (source / "HDAccountFamily.swift").write_text("import OathDatabase\n" + family)
    (work / "Package.swift").write_text('''// swift-tools-version: 6.1
import PackageDescription
let package = Package(name: "HomeChecks", platforms: [.macOS("15.5")],
    dependencies: [.package(path: %s), .package(path: %s)],
    targets: [.executableTarget(name: "HomeChecks", dependencies: ["OathDatabase", "OathDiagnostics"])],
    swiftLanguageModes: [.v6])
''' % (json.dumps(str(root / "Packages/OathDatabase")), json.dumps(str(root / "Packages/OathDiagnostics"))))
    subprocess.run(["swift", "run", "--package-path", str(work), "--scratch-path", "/tmp/oath-home-portfolio-host-build",
                    "--build-system", "native", "HomeChecks", str(root / "Tools/BalanceRefreshCoverage.json"),
                    str(root / "OathApp/Resources/LiFiSwapDefaults.json"), *sys.argv[1:]], check=True)

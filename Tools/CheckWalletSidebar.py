#!/usr/bin/env python3
"""Host checks: compile the production coordinator unchanged; no wallets/network."""
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
with tempfile.TemporaryDirectory(prefix="oath-sidebar-check-") as temporary:
    executable = str(Path(temporary) / "check")
    subprocess.run(["swiftc", "-swift-version", "6", "-parse-as-library",
        str(ROOT / "OathAtmosphere/Home/OathWalletSidebarModel.swift"),
        str(ROOT / "Tools/WalletSidebarTests.swift"), "-o", executable], check=True)
    subprocess.run([executable], check=True)

# Integration contracts complement behavioral tests, not runtime UI evidence.
home = (ROOT / "OathAtmosphere/Home/OathHomeScreen.swift").read_text()
change = home.split('.onChange(of: profile?.id)', 1)[1].split('.sheet(item:', 1)[0]
customization = 'if session.pendingCustomizationID != nil, currentWallet?.pendingBackupOffer != nil {\n                selectedTab = .wallet\n            }'
assert customization in change, 'Only a new wallet awaiting its editor returns to Home'
assert "selectedTab =" not in change.replace(customization, ''), "Ordinary wallet switches must retain the main tab"
for fragment in ['walletPath.removeAll()', 'historyQuery = ""', 'historyFilters = .init()', 'query = ""', 'searchScope = .all', 'tokenSearch.reset()']:
    assert fragment in change
account_change = home.split('.onChange(of: session.selectedHomeAccount?.identity)', 1)[1].split('.onChange(of: profile?.id)', 1)[0]
assert 'walletPath.removeAll()' in account_change, 'Account changes must clear pushed History and receipts'
assert 'startsAtAddWallet: true' in home
assert '.navigate(.support): openURL(OathSupportLinks.help)' in home
assert 'await session.selectWalletAccount(uuid, selection: selection)' in home
assert 'await sidebarBalances.observe(session: session)' in home
assert '!sidebar.isVisible' in home
assert '.id(accountScopeIdentity)' in home, 'History routes must be scoped to the selected wallet and accounts'
toolbar = (ROOT / "OathAtmosphere/Home/OathHomeHeaderSurface.swift").read_text()
assert 'OathWalletSidebarButton(accessibilityValue:' in toolbar.split('struct OathHomeToolbar:', 1)[1]
history_root = home.split('case .history:', 1)[1].split('private var searchNavigation:', 1)[0]
assert '.id(accountScopeIdentity)' in history_root
assert '.searchable(text: $historyQuery' in history_root
wallet = home.split('private var walletNavigation: some View {', 1)[1].split('private var swapNavigation:', 1)[0]
root, stack = wallet.split('.navigationDestination(for: OathHomeRoute.self', 1)
assert 'NavigationStack(path: $walletPath)' in root
assert '.tabBar' not in stack, 'The stack must not override the destination’s tab bar visibility'
assert '.toolbar(.visible, for: .tabBar)' in root
asset = (ROOT / "OathAtmosphere/Assets/OathAssetDetailScreen.swift").read_text()
detail, activity = asset.split('.navigationDestination(isPresented: $showsAllActivity)', 1)
assert '.toolbar(.visible, for: .tabBar)' in detail and detail.count('.tabBar') == 1
assert '.toolbar(.hidden, for: .tabBar)' in activity
history, receipt = history_root.split('case .receipt(let order):', 1)
assert all('.toolbar(.hidden, for: .tabBar)' in page for page in (history, receipt))
assert 'Tab(value: .history)' not in home and 'OathHomeTab.history' not in home
assert home.count('openHistory: openHistory') == 2 and '[.history, .receipt($0)]' in home
assert 'order.walletID == profile?.id.uuidString' in history_root
assert toolbar.index('"home.history"') < toolbar.index('ToolbarSpacer(.fixed, placement: .topBarTrailing)') < toolbar.index('"home.scanner"')
assert '.badge(pendingHistoryCount)' in toolbar
assert 'allowsOpeningSwipe: !session.changingWallet && walletPath.isEmpty' in home, 'Back swipes must not open the sidebar'
assert sum(path.read_text().count('OathWalletSidebarButton(')
           for path in (ROOT / "OathAtmosphere").rglob("*.swift") if not path.name.startswith("._")) == 1, \
    'Show the wallet switcher only on Home'
print("PASS: Home and Asset tabs, full-screen history and receipts, wallet switching and search clearing")

sidebar = (ROOT / "OathAtmosphere/Home/OathWalletSidebar.swift").read_text()
family = (ROOT / "OathAtmosphere/Home/OathWalletFamilyList.swift").read_text()
pages = (ROOT / "OathAtmosphere/Home/OathWalletManagementPages.swift").read_text()
switcher = (ROOT / "OathAtmosphere/Home/OathWalletSwitcherSheet.swift").read_text()
assert '.sidebarResort' not in sidebar and '.onMove(' not in sidebar
assert '.reorder(' not in family and '.reorderingHandlers' not in family
assert all('.reorderWallets(' not in view for view in (sidebar, family, pages, switcher))
icon = pages.split('struct OathWalletListIcon: View', 1)[1].split('private func coin(', 1)[0]
assert 'circle.dashed' not in icon
assert 'OathWalletSymbol(colorHex: colorHex, size: size)' in icon.split('if assets.isEmpty {', 1)[1].split('}', 1)[0]
print("PASS: Wallet lists omit reordering and empty rows use the colored wallet symbol")

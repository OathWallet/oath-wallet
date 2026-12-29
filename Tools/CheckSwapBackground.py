"""Host-only regression for background swap reads, display continuity and Max funding."""
import json
from pathlib import Path
import shutil
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
sources = [
    "Swap/OathUniswapQuote", "Swap/OathThorchainSwap", "Swap/OathUniswapCalldata", "Swap/OathSwapProviderChoice",
    'Import/OathImportCatalog', 'Localization/OathStringKey', 'Send/OathSendAmount',
    'Swap/OathLiFiCatalog', 'Swap/OathLiFiEVMTransaction', 'Swap/OathLiFiTransaction',
    'Swap/OathSolanaSwap', 'Swap/OathSwapCatalogStorage', 'Swap/OathSwapMaximum',
    'Swap/OathSwapPreview', 'Swap/OathSwapReceiptStatus', 'Swap/OathSwapRoute', 'Swap/OathSwapSelection',
]
# Verify the UI uses the tested policy rather than reintroducing a visual wait gate.
editor = (root / 'OathAtmosphere/Swap/OathSwapEditor.swift').read_text()
start = editor.index('    private func selectMaximum()')
end = editor.index('    private func resolveMaximum(', start)
max_action = editor[start:end]
assert 'await ' not in max_action
assert max_action.index('draft.input =') < max_action.index('maximumRequest = request')
quote_draft = editor[editor.index('    private var quoteDraft:'):editor.index('    private var quoteTask:')]
assert 'maximumRequest' not in quote_draft, 'Max must not suppress estimate discovery'
funding = (root / 'OathAtmosphere/Swap/OathSwapFunding.swift').read_text()
sheet = (root / 'OathAtmosphere/Swap/OathSwapSheet.swift').read_text()
receipt = (root / 'OathAtmosphere/Swap/OathSwapReceiptSpotlight.swift').read_text()
assert '.sendRefreshQuote' not in editor + sheet + receipt
assert 'quote.loadForEditor(' in editor and 'swap.catalogError' not in editor
assert 'if pay?.marksAmountInvalid == true { return (pay, nil) }' in editor
assert '!notice.refreshesAutomatically' in editor and '!issue.refreshesAutomatically' in sheet
funding_task = editor[editor.index('    private var fundingTask:'):editor.index('    private var balanceKey:')]
assert 'key.id.accounts != nil' in funding_task, 'Indicative estimates must not wait for funding before refreshing'
assert 'firstAvailable: true' in funding
assert 'private typealias FundingKey = OathSwapFundingIdentity' in editor
funding_identity = editor[editor.index('    private var fundingKey:'):editor.index('    private var fundingTask:')]
assert 'balanceObservedAt' not in funding_identity, 'Unchanged polling timestamps must not invalidate funding'
retry = editor[editor.index('    private func retryQuote()'):editor.index('    private func clearMaximum()')]
assert 'quote.reset' not in retry, 'Refreshing must preserve a still-fresh quote until replacement'
assert 'quote.seed(route' in editor, 'Max must keep provider comparison running'
assert 'quote.displayRoute(for: item)' in editor
assert 'isEnabled: canReview, isWorking: false' in editor
presentation = editor[editor.index('    private var canReview:'):editor.index('    private func canAuthorize(')]
assert 'quote.canOpenReview(for: item)' in presentation and 'payNotice?.blocksQuoteReview != true && receiveNotice?.blocksQuoteReview != true' in presentation
assert not any(wait in presentation for wait in ['fundingResult', 'maximumRequest', 'checkingFunding'])
authorization = editor[editor.index('    private func canAuthorize('):editor.index('    private func assessFunding(')]
assert all(check in authorization for check in ['maximumRequest == nil', 'key.id == item.id', 'result.key == key',
                                               'result.generation == quote.generation', 'result.attempt == fundingAttempt'])
assert 'presented.adjustingMaximum(to: accountReview)' in editor
assert 'canContinue: quote.canOpenReview(for: item) && issue == nil && canContinue' in editor
assert 'item.allowsCheckout(usesMaximum: usesMaximum, preparedAmount: preparedAmount)' in editor
assert 'usesMaximum ? nil : preparation(for: item, refresh: true)' in editor
assert '!usesMaximum || maximumCandidate != nil' in funding_task
footer = sheet[sheet.index('    private var footer:'):sheet.index('    var body: some View')]
assert 'beginQuoted()' in footer and '.sendChecking' not in footer
assert 'working || !canContinue || (notice ?? blockingNotice) != nil' in footer
assert 'saved.matches(order)' in funding and 'check(saved.plan' in funding
assert 'case .feeReserve: .sendMax' in editor and 'if notice == .feeReserve' in editor
assert 'maximumReprices < 2' in editor and 'maximumRequest = work.order' in editor
assert 'maximumError = issue.afterMaximumRetries' in editor and 'maximumError = .message(.sendFeeEstimateFailed)' not in editor
assert 'case .message(.wcQuoteUpdated): .message(.swapReceiptQuoteChanged)' in editor
signer = (root / 'OathAtmosphere/Swap/OathSwapSigner.swift').read_text()
assert 'latest.bridgeAccountRent == review.bridgeAccountRent' in signer
assert 'reviewed.plan.swapFeeBudget(' not in signer, 'A simulated swap must reserve its actual buffered fee'
funding = (root / 'OathAtmosphere/Swap/OathSwapFunding.swift').read_text()
assert 'upTo: ceiling' in funding and 'OathSwapBudget.minimum(funds.asset, inputLimit ?? funds.asset)' in funding
assert 'let limit = maximumReprices > 0 ? request.atomic : nil' in editor, 'A new Max uses fresh funds; automatic repricing cannot raise it'
for name in ['OathSwapEditor', 'OathSwapAssetPicker', 'OathSwapSheet', 'OathSwapReceiptSpotlight']:
    text = (root / 'OathAtmosphere/Swap' / (name + '.swift')).read_text()
    assert 'oathLoadingPlaceholder(' not in text and 'ProgressView(' not in text, name

with tempfile.TemporaryDirectory(prefix='oath-background-check-') as folder:
    package = Path(folder)
    target = package / 'Sources/BackgroundCheck'
    target.mkdir(parents=True)
    for name in sources:
        shutil.copy2(root / 'OathAtmosphere' / (name + '.swift'), target)
    for name in ['CheckSwapPreview', 'CheckSwapMaximum', 'CheckSwapBackground']:
        text = (root / 'Tools' / (name + '.swift')).read_text()
        if name != 'CheckSwapBackground':
            text = text.replace('@main struct', 'struct')
        (target / (name + '.swift')).write_text(text)
    fixture = target.parent / 'OathApp/Resources/LiFiSwapDefaults.json'
    fixture.parent.mkdir(parents=True)
    shutil.copy2(root / 'OathApp/Resources/LiFiSwapDefaults.json', fixture)
    dependencies = ', '.join('.package(path: ' + json.dumps(str(root / 'Packages' / name)) + ')'
                             for name in ['OathAnkr', 'OathDiagnostics'])
    (package / 'Package.swift').write_text(f'''// swift-tools-version: 6.1
import PackageDescription
let package = Package(name: "BackgroundCheck", platforms: [.macOS("15.5")], dependencies: [{dependencies}],
    targets: [.executableTarget(name: "BackgroundCheck", dependencies: ["OathAnkr", "OathDiagnostics"])],
    swiftLanguageModes: [.v6])
''')
    subprocess.run(['swift', 'run', '--package-path', str(package), '--scratch-path',
                    str(Path(tempfile.gettempdir()) / 'oath-swap-background-host-build'), '--build-system', 'native',
                    '--jobs', '4', 'BackgroundCheck'], check=True, cwd=root, timeout=600)

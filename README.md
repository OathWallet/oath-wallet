# Oath Wallet 5.1.7

A native multichain wallet for iPhone and iPad.

**Version 5.1.7 · Build 117** — [source release](https://github.com/OathWallet/oath-wallet/releases/tag/v5.1.7-build117) for iPhone and iPad, iOS/iPadOS 17 or later. [Get Oath on the App Store](https://apps.apple.com/app/id6780187283).

[Is Oath right for me?](https://oathwallet.org/about#wallet-fit) · [Dated wallet compatibility results](https://oathwallet.org/compatibility)

[Published security review](https://github.com/OathWallet/oath-wallet-security-review) · [Current release metadata](https://oathwallet.org/release-status.json)

[Release notes and verification](releases/5.1.7.md) · [Website](https://oathwallet.org) ·
[Security model](Documentation/SecurityModel.md) · [Reporting policy](SECURITY.md) · [Build configuration](Documentation/PublicBuild.md) ·
[MIT license](LICENSE)

## What's new in 5.1.7 (117)

- Find direct THORChain quotes alongside the existing swap providers, including supported native-asset routes for Bitcoin Cash, Litecoin, Dogecoin, XRP and RUNE.
- Prepare native deposits with the right memo, receiving account, fee reserve and current protocol-vault checks before signing.
- Follow the source transaction, destination payment and any refund as separate steps, with receiving-chain verification before a payout is marked complete.
- Keep signed native swaps in Activity and History across restarts and database upgrades.
- Reach Add Wallet, Preferences and Help together in the sidebar’s bottom toolbar.
- Use Apple’s age-declaration flow when required on supported iOS versions, with authenticated wallet backup access retained during a restriction.

Read the [release record](releases/5.1.7.md) for completed checks and their scope. Available routes depend on the network, asset pair, account, provider and liquidity; a quote is not a completed transfer.

## Public source boundaries

This public repository includes the app, bundled assets, local packages, patched
Reown dependency, tests, and the complete [website, Help Center and articles](Website/README.md).
Website service implementations and [deployment workflows](Distribution/README.md) are also public.
Credentials, provider API keys, signing material, personal data, and local validation
outputs remain outside Git. Website services are separate from the self-custodial iOS app. Recovery input stays local; signing happens on the device.

Optional encrypted iCloud backup requires your own Apple capability configuration. Never put real wallet material in tests, issues, or support reports.

## Release verification

The [release records](releases/) document the checks for each build, including
source review, secret scanning, compilation and focused tests.

## Build

Use Xcode 27 and Swift 6. The app deployment target is iOS 17; individual visual
features use availability checks for newer system versions.

```sh
git clone https://github.com/OathWallet/oath-wallet.git
cd oath-wallet
sh Tools/PreparePublicBuild.sh
open OathAtmosphere.xcodeproj
```

Select the **OathAtmosphere** scheme, which builds **Oath Wallet**. Dependencies are
pinned by package manifests and `Package.resolved`. The checked-in project can be
regenerated with XcodeGen using `project.yml`.

The preparation script only creates an empty, ignored local provider configuration.
No API key is needed to compile. Network-backed features and WalletConnect require
your own provider configuration; see [PublicBuild.md](Documentation/PublicBuild.md).
Device signing and iCloud require your own Apple development team.

Compile without launching a simulator or installing on a device:

```sh
xcodebuild -project OathAtmosphere.xcodeproj -scheme OathAtmosphere \
  -configuration Release -destination 'generic/platform=iOS' \
  -derivedDataPath /tmp/oath-public-build CODE_SIGNING_ALLOWED=NO build
```

## Validation

```sh
python3 Tools/ValidatePublicRelease.py --scan
python3 Tools/CheckDiagnosticsCoverage.py
swift test --package-path Packages/OathDiagnostics
python3 Tools/CheckMultiWallet.py --lifecycle
```

Secret-scanner exceptions are restricted to reviewed public fixtures and syntax
false positives. Their file hashes are checked by the release validator; changes
require renewed review. Live network tests are opt-in. Simulator, device, and
App Store results must be reported separately from source and host tests.

For security issues, use [private vulnerability reporting](https://github.com/OathWallet/oath-wallet/security/advisories/new).
See the bundled third-party notices and dependency licenses for attribution.

## Security review

Oath’s maintainers commissioned an ongoing [Codex-led review](https://github.com/OathWallet/oath-wallet-security-review).
It documents each finding, fix and test against the source revision it covers.
See the [security policy](SECURITY.md) for the scope and private reporting process.

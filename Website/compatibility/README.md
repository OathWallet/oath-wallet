# Oath release compatibility evidence

The current edition checks Oath **5.1.3 (113)** at source tag `v5.1.3-build113`.
Accepted evidence is in `../content/compatibility/2026-12-02-build113.json`: 18 original reference/source checks, 14 passing Mac host tests with the funded test skipped, and 21 additional scoped checks.

Images are historical captures. No installed third-party app, simulator, physical device or funded-transfer check is claimed.

```sh
git worktree add --detach ../oath-release v5.1.3-build113
npm ci --prefix Website/compatibility --ignore-scripts
node Website/compatibility/run.mjs ../oath-release ../oath-lab-results
```

The runner requires the exact clean tagged source and a new output directory. It keeps dependency versions, source hashes, run times, skipped tests and coverage limits in its report. Earlier editions remain in Git history.

The additional cases execute Rabby HD keyring 4.3.7 (the dependency pinned by
Rabby 0.94.18) for EVM indexes 0, 1 and 5, with and without a public test
passphrase. Phantom's documented Solana `bip44Change` and `bip44` paths use the
same indexes, compared through Wallet Core and independent SLIP-0010 derivation.
The released `SolanaDerivation` enum is compiled unchanged in an isolated Swift
harness with a replacement error type; this does not execute the database.

For Sparrow's reviewed single-signature BIP84 policy, a separate Mac executable
links the unchanged released OathBitcoin package. It compares eight public
addresses (accounts 0 and 1, receive and change, indexes 0 and 1) against a
separate BIP32/BIP84 implementation and three published BIP84 address vectors.
Sparrow itself is not executed. None of these checks establishes installed-app
recovery, automatic account discovery, hardware signing or spending.

`results.json` includes the additional case IDs, public test addresses, library
versions and tool hashes. Public test addresses must never receive funds.
Only public fixtures already in the released tests are used; no user wallet
input is accepted. Dependency installation may use the network. The runner's
derivation and host checks do not call chain providers or launch a simulator.

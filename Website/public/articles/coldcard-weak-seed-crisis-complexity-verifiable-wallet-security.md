# What happened to Coldcard

Oath Research · September 3, 2026

https://oathwallet.org/articles/coldcard-weak-seed-crisis-complexity-verifiable-wallet-security

Coinkite: Coldcard security advisory — affected versions, entropy scope, fixed releases, and migration guidance.

Coinkite’s [official advisory](https://blog.coinkite.com/coldcard-mk3-seed-generation-warning/) says affected firmware used a faulty seed-generation path. Wallet seeds created on Mk2 or Mk3 firmware 4.0.1 through 4.1.9 were at risk unless sufficient private, independent dice entropy had been added or a strong, unique BIP39 passphrase created an additional barrier. The advisory also covers seeds generated on Mk4, Mk5, and Q devices before their fixed standard or Edge releases. For those later devices, Coinkite reported about 72 bits of entropy rather than the intended 128 bits.

The failure originated in firmware released in March 2021 and remained latent for years. Hardware protection worked on the secret it was given; the problem was that the secret-generation process did not provide the expected uncertainty. Once an attacker could enumerate plausible seeds at feasible cost, the public blockchain supplied a perfect membership test: derive addresses, look for value, and sign with any recovered key. No phishing prompt, USB session, stolen package, or physical access was required.

A wallet seed is not secure because it looks random to a person. It is secure when no adversary can feasibly distinguish or enumerate the underlying possibilities. Each bit of entropy doubles the search space. Moving from 128 bits to 72 bits does not make a seed “a little weaker”; it removes 56 doublings of work. An even smaller effective search space changes an astronomically impossible search into an engineering project.

The recovery words remain syntactically valid. The addresses look ordinary. The hardware signs normally. Backups restore correctly. This is a silent failure: every visible ritual can succeed while the security premise has already collapsed. That is precisely why random-number generation needs deterministic tests around the wiring, real-device instrumentation around the entropy source, and release evidence that connects reviewed source to shipped firmware.

## Updating firmware does not repair an old seed

Fixed firmware corrects future seed generation; it cannot add entropy retroactively to a seed that already exists. A wallet restored from that seed onto new hardware remains controlled by the same vulnerable secret. Replacing the metal enclosure, installing a mobile app, or moving the words to another brand does not change the key. Funds have to move to addresses derived from a newly generated, independently protected seed.

As verified on September 3, 2026, Coldcard’s status page listed Mk4/Mk5 standard 5.6.1 and Q standard 1.5.1Q as the recommended standard releases. Its minimum fixed versions were Mk2/Mk3 4.2.0 or later; Mk4/Mk5 standard 5.6.0 or later; Q standard 1.5.0Q or later; Mk4/Mk5 Edge 6.6.0X or later; and Q Edge 6.6.0QX or later. Release tracks matter: a numerically higher Edge version is not automatically equivalent to a fixed standard release.

### If you may be affected

- 

Determine the model, release track, firmware used when the seed was generated, and whether the official independent-dice exception clearly applies. If you are unsure, treat the seed as affected.

- 

Use only official instructions. Open the Coldcard advisory and security-status page directly, verify signed firmware and published hashes, and reject unsolicited “migration help.” No legitimate helper needs your recovery phrase.

- 

Create an entirely new seed in a fixed environment. Do not edit, shuffle, or append words to the old phrase. A new wallet needs new entropy. For a material balance, consider an independent implementation or a properly designed multisignature policy so one vendor’s seed path is not the only root of trust.

- 

Verify recovery before funding. Record the backup privately, recover it in a controlled process, and confirm the expected public fingerprint or receive address. A backup that was never tested is an assumption.

- 

Move a small test, then the remainder. Verify the destination and confirmation before moving the full balance. Avoid rushed improvisation, but do not confuse calm procedure with permission to delay an exposed seed.

- 

Retire the old seed. A firmware update and a strong passphrase added later do not repair it. Keep records needed for tax or legal purposes without retaining unnecessary copies of the secret.

Coinkite says at least 50 fair, independent, private dice rolls in the affected Add Dice Rolls workflow contributed at least 128 bits from the dice alone; 99 or more contributed about 256 bits. The exact conditions matter. If the sequence was recorded, observed, biased, non-independent, or uncertain, do not invent safety from the count. A strong pre-existing BIP39 passphrase may add a barrier, but Coinkite still advises migration and does not describe a passphrase as repairing the seed.

## How Oath protects your keys

Oath is built around a different custody architecture: a source-available iPhone and iPad application rather than a dedicated hardware signer. The [public repository](https://github.com/OathWallet/oath-wallet) exposes the mobile client and build instructions under the MIT license. The [published security model](https://oathwallet.org/data/security-model.json) states that wallet secrets are stored through the app-scoped iOS Keychain using this-device-only protection, while the local database keeps opaque references rather than recovery phrases or private keys. Transactions are constructed and signed on the device before signed data is sent to network infrastructure.

Apple’s [platform-security documentation](https://support.apple.com/guide/security/intro-app-security-ios-ipados-visionos-secf49cad4db/web) describes mandatory code signing, identified developers, automated and human App Store review, sandboxing, and runtime signature enforcement. Its [Keychain documentation](https://support.apple.com/guide/security/secb0694df1a/1/web/1) describes per-item protection and Secure Enclave involvement in Keychain key handling. These are real platform controls. They are not a claim that Oath’s blockchain private keys themselves are Secure Enclave keys, and Oath does not make that claim.

### Release records

Oath’s [security page](https://oathwallet.org/security) explains key storage and links to release records.

Each review identifies the source version, the checks performed and the results.

Compare the version you use with the one listed in the review.

In Oath, you review and sign transactions on your device.

Continue with Oath’s guides to [Create your first wallet](https://help.oathwallet.org/articles/create-wallet), [BIP39 passphrases](https://oathwallet.org/articles/add-bip39-passphrase-oath-wallet), [the self-custody security model](https://oathwallet.org/articles/what-never-leaves-iphone-oath-self-custody-security-model), and [app passcode and privacy controls](https://oathwallet.org/articles/lock-oath-down-passcode-face-id-auto-lock-app-switcher-privacy).

## Primary and technical sources

- 

[Coinkite: Coldcard security advisory](https://blog.coinkite.com/coldcard-mk3-seed-generation-warning/) — affected versions, entropy scope, fixed releases, and migration guidance.

- 

[Coldcard: current security status](https://coldcard.com/security/status) — current releases, independent-validation scope, limitations, and postmortem status.

- 

[Apple Platform Security: app security and code signing](https://support.apple.com/guide/security/intro-app-security-ios-ipados-visionos-secf49cad4db/web) — iOS distribution, sandboxing, and runtime integrity controls.

# Oath’s Current Security Model: Local Keys and Explicit Network Boundaries

Oath Editorial · Originally published 2026-08-31 · Updated November 2, 2026

https://articles.oathwallet.org/what-never-leaves-iphone-oath-self-custody-security-model

Understand the protected local vault, password-encrypted backups, and what public network requests reveal.

## Guide source version

Checked against [Oath 5.1.6 (116) source](https://github.com/OathWallet/oath-wallet/tree/fbd404de890aeadd486bdf46d9a1c5746aad7f2c). Older screenshots are illustrative.

## Local credentials

The 5.1.6 source keeps recovery input and signing material in an authenticated AES-GCM vault. Storage uses device-only Keychain items plus an installation key in a protected, backup-excluded app-container file. When enabled, the app passcode protects the vault key with PBKDF2-HMAC-SHA256 using 600,000 rounds.

## What network services receive

To show balances, history and fees, Oath sends queries to blockchain and price providers. Providers can see public addresses and request metadata. Network activity is not anonymous. Oath broadcasts a signed transaction after you review it.

## Explicit backup and export

An eligible iCloud backup is encrypted locally with a separate password before upload. A deliberate phrase or key export reveals recovery material to the owner and may create a copy outside the protected vault. Never put that copy in a support message.

## WalletConnect

A dApp connection can share public accounts and signatures through an encrypted relay. Before signing, check the network, destination and permissions. Disconnecting a session leaves existing on-chain approvals in place. Revoke unwanted approvals separately.

## Release checks

Oath has no operator upload path for credentials, recovery input, wallet records or diagnostics. The release record lists the checks on the source, archive and upload. Keep your device updated and protect access to it.

Read the [security model](https://oathwallet.org/security), [Help Center](https://help.oathwallet.org/), and [release verification record](https://github.com/OathWallet/oath-wallet/releases/tag/v5.1.6-build116).

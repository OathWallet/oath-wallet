# Security

The core invariant is that an operator cannot obtain a wallet's private keys or
recovery phrase through this application's network services. Secrets are created,
imported, decrypted and used for signing on the device. User-authorized export,
and client-encrypted iCloud backup are explicit
boundaries; see the [current security model](Documentation/SecurityModel.md) and [public build configuration](Documentation/PublicBuild.md).

## Report a vulnerability privately

Use [GitHub private vulnerability reporting](https://github.com/OathWallet/oath-wallet/security/advisories/new).
Reports go to the repository maintainers and are not public issues. A GitHub account is required.
Include the affected app version or source commit, a description of the impact,
and reproduction steps using an unfunded test wallet. Do not include a real recovery
phrase, private key, passkey, wallet backup, or unnecessary personal data.

Do not post exploit details in public issues. If private reporting is unavailable,
request a private contact route without disclosing the vulnerability publicly.
Private reporting is open now. Reports received on or after February 10, 2027 at
00:00 UTC can qualify for a reward under the
[Oath bug bounty program](https://oathwallet.org/bug-bounty). See the program
policy for eligible targets, testing rules and current reward amounts.
Response and fix times vary by report.

Use the public fixtures only for testing. Never send funds to their addresses or use their keys in a real wallet.

## Security review

Oath’s maintainers commissioned a [Codex-led review](https://github.com/OathWallet/oath-wallet-security-review).
The review is in progress. Its [report](https://github.com/OathWallet/oath-wallet-security-review/blob/main/review/REPORT.md)
lists the source revisions tested, findings, fixes and remaining work.
The review does not provide independent certification.

[Release records](https://github.com/OathWallet/oath-wallet/releases) list the checks for each build.

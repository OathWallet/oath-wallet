# How to Store Your Recovery Phrase Safely: A Practical Guide

Protect your seed phrase with offline storage, accurate backups and recovery checks. Learn about paper, metal, passphrases and encrypted Oath backups.

**To store a recovery phrase safely, make an accurate offline copy, protect it from both unwanted access and physical damage, and verify that your recovery plan works before you need it.** Keep the original words in their exact order. Avoid photos, screenshots, email and ordinary cloud notes. If the wallet uses an additional passphrase, preserve that exact credential too.

A backup must solve two different problems: keeping someone else from using it and keeping you from losing access. A sheet left in a drawer may be easy to recover but easy to steal. A secret hidden so well that nobody can find it after an emergency may fail at its only job. [Trezor’s backup safety guidance](https://trezor.io/guides/backups-recovery/general-standards/keeping-your-wallet-backup-safe)

This guide explains how to choose storage, record words correctly, check recovery, use Oath’s documented backup options and respond if a phrase may have been exposed. It never requires you to send your words to a website, support agent or another person.

## Understand what you are protecting

A **recovery phrase**, also called a **seed phrase** or **mnemonic**, lets compatible wallet software reconstruct the keys derived from it. BIP39 is one widely used format. Its words represent computer-generated randomness with a checksum; they are not a password you should invent from a favorite quotation or a memorable sentence. [BIP39 specification](https://github.com/bitcoin/bips/blob/master/bip-0039.mediawiki)

For a conventional phrase-based wallet, someone who obtains the complete phrase and any required passphrase can recreate its signing access elsewhere. They do not need your original phone. Your app passcode protects access to the installed app; it does not turn a stolen recovery phrase into unusable words. [Oath’s recovery-phrase guide](https://help.oathwallet.org/articles/view-recovery-phrase)

Your crypto remains recorded on its blockchain. The backup restores access, rather than containing a downloadable copy of the coins. Restoring a phrase also does not reverse transactions already made by someone else. Read our [self-custody guide](https://articles.oathwallet.org/what-is-a-self-custody-wallet) for the wider distinction between controlling keys and controlling every risk associated with an asset.

## Keep four different credentials straight

Your recovery plan should identify which of these you actually use:

- **Recovery phrase:** the ordered words used to reconstruct a phrase-based wallet.
- **Wallet passphrase:** an optional additional input that derives a different wallet from the phrase. It is required to recover that specific passphrase wallet.
- **App passcode or device PIN:** a local access control. It does not substitute for the phrase when recovering elsewhere.
- **Encrypted-backup password:** the credential used to decrypt a particular backup file. A usable restore needs the file and its correct password.

In Oath, the app passcode, BIP39 passphrase and iCloud backup password are separate credentials. Changing one does not automatically change the others. A newly chosen backup password cannot decrypt a file encrypted with an older password. [Oath’s backup-password explanation](https://help.oathwallet.org/articles/backup-password)

Avoid vague notes such as “wallet password” when you have several different credentials. Write a clear recovery procedure that identifies each credential’s purpose, while keeping the actual secrets protected.

## Start with a genuine wallet and a private recording session

Use the wallet’s official setup flow and independently verify where you obtained the app or hardware. Never fund a wallet based on recovery words supplied by a seller, a stranger, a tutorial or a supposed support representative. A hardware device arriving with a completed recovery sheet is a warning sign, not a convenient setup service. [Ledger’s official recovery guidance](https://support.ledger.com/article/4404382560913-zd)

Record the words where other people, cameras and screen-sharing tools cannot observe them. Stop recording or presenting your screen before opening recovery controls. Do not dictate the words into a voice assistant. These precautions matter even if your eventual storage medium is entirely offline. [Trezor’s recording precautions](https://trezor.io/blog/security/best-practices-for-securing-your-wallet-backup)

**Never use a real phrase in a practice exercise.** If you want to learn a wallet’s workflow first, create a separate unfunded practice wallet. Its recovery material must never become the backup for your main funds by accident.

## Paper storage: simple, readable and physically vulnerable

A handwritten paper backup can be a practical starting point. Use clear, durable writing and number every position so the sequence remains unambiguous. Copy the full words and compare them against the wallet’s display before you close it. A correct set of words in the wrong order is not the same backup. Ledger’s [recovery-sheet guidance](https://www.ledger.com/academy/glossary/recovery-sheet) emphasizes careful transcription and protecting the sheet from loss and damage.

Paper needs protection from water, fire, fading, tearing and accidental disposal. A protective sleeve can reduce everyday wear, but it does not make the sheet fireproof or protect it from someone who can open the enclosure.

Keep the sheet in a controlled location rather than a bag carried alongside your phone. If the phone and its only backup travel together, one loss can remove both. Label your private records clearly enough that you will recognize them later without advertising your holdings on the outside of the container.

## Metal storage: durability still needs correct setup

A purpose-built metal backup can improve resistance to environmental damage, but “metal” is not a guarantee. Check the product’s documented material, construction, supported phrase format and damage resistance. Make sure its recording system is understandable without relying on a website you may not be able to access later.

Before making permanent marks, check every word and position. After recording, read the completed backup back independently. A durable transcription error is still an unusable backup. Trezor’s [metal-backup instructions](https://trezor.io/guides/backups-recovery/general-standards/set-up-your-trezor-keep-metal) illustrate why format matching and verification must happen before irreversible punching.

Some products encode word prefixes or indexes. Follow the documented scheme for your exact word list and language; do not invent an abbreviation system. For an ordinary handwritten backup, full words are easier to interpret.

Metal protects against certain kinds of damage. It does not prevent copying, theft or misuse by someone who can read it. Keep the finished backup secure, and never send the phrase to an engraving service to have it made for you.

## Choose locations that address different failure scenarios

Evaluate a location with concrete questions: Who can open it? Could a household move or cleanup discard it? Would the same fire or flood affect your other copy? Could you reach it if your phone, keys or usual travel route were unavailable?

A locked container can control casual access, but its suitability depends on its construction, placement and who holds access credentials. A tamper-evident seal may reveal disturbance; it cannot prove that nobody has read the contents. Protect your privacy as well as the material. [Trezor’s threat-model guidance](https://trezor.io/guides/backups-recovery/general-standards/keeping-your-wallet-backup-safe)

**A second protected copy in a genuinely separate location can reduce the risk of losing every copy in one event.** It also creates another location where the phrase must remain private. More copies are not automatically safer. Bitcoin’s [wallet security guidance](https://bitcoin.org/en/secure-your-wallet) recommends avoiding a single point of failure in backup storage.

For example, two copies in different drawers of the same apartment may help with a misplaced sheet, but they still share the apartment’s disaster risk. A separate location should be selected for its security and realistic availability, not merely its distance. Decide on the smallest set of copies that covers your needs and keep track of each one.

## Avoid casual digital copies of the raw words

Do not photograph or screenshot the phrase, email it to yourself, paste it into a chat or AI assistant, or save it in an ordinary notes document. A convenience copy can create another place the words are stored, synchronized, accessed or later forgotten. Trezor’s [backup best practices](https://trezor.io/blog/security/best-practices-for-securing-your-wallet-backup) specifically warn against these digital copies.

A password manager is a different security system from a plain note, but it still changes the phrase’s exposure and recovery dependencies. This guide’s default is to keep the **raw phrase offline**, rather than adding it to your everyday digital accounts. A purpose-built encrypted wallet backup should be evaluated separately: what is encrypted, where encryption occurs, which password is needed, and whether a restore has been verified.

If the phrase has already appeared in a screenshot or message, deleting that item is sensible cleanup, but it does not prove that every synchronized, retained or previously accessed copy disappeared. Use the exposure-response guidance below if you cannot establish that the phrase stayed private.

## Verify the backup without destroying your working wallet

Checking spelling is necessary, but you also need confidence that the material recovers the intended account. Use the official verification process documented for your wallet. Where a hardware wallet offers a backup check, follow that device’s procedure instead of typing its phrase into a web checker or importing it into a phone merely to test it. For example, Trezor documents an [on-device backup check](https://trezor.io/guides/backups-recovery/general-standards/check-backup-on-trezor-safe-7).

For a software-wallet recovery check, use only an authentic, supported restore flow in a trusted environment. Compare a known full public address on the same network, account and address path. A valid phrase or an empty wallet screen alone does not establish success. Different passphrases, account choices or recovery formats can produce different results. [Oath’s import guide](https://help.oathwallet.org/articles/import-recovery-phrase)

**Do not erase the existing wallet, uninstall the app or reset your device as the first step of testing a backup.** Keep the working access intact until the recovery method is verified. If you do not have a safe way to perform an independent restore check yet, record that limitation instead of treating an untested plan as proven.

![Three checks for a recovery plan: keep the words private, preserve a correct and durable copy, and verify that the required material restores the intended wallet.](https://articles.oathwallet.org/assets/articles/editorials/how-to-store-recovery-phrase-safely/recovery-backup-checks.png)

This is an explanatory checklist, not an app screenshot or a sample recovery phrase.

## Make an offline recovery copy in Oath Wallet

For a phrase-based Oath wallet:

1. Open **Settings → Wallets** and choose the intended wallet.
2. Select **View Recovery Phrase**.
3. Read and acknowledge the warning in a private setting, then complete the requested authentication.
4. Write the words in their displayed order and check your copy carefully.
5. Leave the recovery screen when you finish and put the physical copy in its protected location.

Private-key imports do not have a recovery phrase to display. A passphrase wallet also requires its exact passphrase. Follow the [official Oath recovery controls](https://help.oathwallet.org/articles/view-recovery-phrase) for the wallet type you selected.

Oath’s sensitive-copy controls limit clipboard exposure, but clipboard expiry cannot remove information you have already pasted elsewhere. Avoid using another app as a temporary notepad for the words. Oath documents this boundary in its [security model](https://oathwallet.org/security).

## How Oath’s encrypted iCloud backups fit into the plan

Oath offers optional encrypted backups for eligible wallets. Its backup flow encrypts the wallet material on the device before saving the backup file to iCloud Drive. Restoring needs the encrypted file and the password used for that file. Apple Account access, the app passcode or a passkey alone does not decrypt it. [Oath’s backup security model](https://oathwallet.org/security)

If you use this option, open **Settings → Backup** and follow the backup flow. Choose a strong, unique backup password that you can recover without the original phone. The app’s minimum password length is an acceptance rule, not a recommendation to choose the weakest password it allows. [Back up wallets in Oath](https://help.oathwallet.org/articles/backup-all-wallets)

Check the result **for every wallet**. Preparing, uploading, unavailable and failed states are not completed backups. A successful upload also does not prove that you retain the correct password. [Check backup completion](https://help.oathwallet.org/articles/backup-status)

In Oath 5.1.4, Electrum and aezeed wallets are excluded from iCloud backup. Back Up All Wallets covers eligible active wallets and excludes Recently Deleted wallets. An all-wallet backup creates separate files that are restored individually. Preserve unsupported recovery material independently. [Restore an Oath iCloud backup](https://help.oathwallet.org/articles/restore-icloud)

An encrypted backup can be an additional recovery route. It does not justify leaving the raw phrase in a screenshot, or keeping the only copy of the backup password inside the phone you might lose.

## Treat an optional passphrase as a separate recovery requirement

A BIP39 passphrase derives a different wallet from the same phrase. Exact characters matter: a mistyped passphrase can lead to a different, apparently empty wallet instead of a clear “wrong password” warning. This makes passphrases powerful but unforgiving. [Trezor’s passphrase explanation](https://trezor.io/guides/backups-recovery/advanced-wallets/what-is-a-passphrase)

A weak passphrase may be guessable if someone obtains the underlying words. A strong one can still lock you out if you lose it. Use the feature only if you understand its recovery requirements, can preserve the exact value, and can verify the resulting account. Storage that separates the phrase and passphrase can reduce some theft risks, but your recovery plan must still make both available when needed.

In Oath, **Add Passphrase creates a separate wallet; it does not password-protect the funds already held in the original wallet.** Creating it does not transfer assets automatically. Back up and verify the intended passphrase wallet independently. [Oath’s passphrase guide](https://help.oathwallet.org/articles/add-passphrase)

Oath’s encrypted backup of a passphrase wallet includes that passphrase with its wallet recovery material. The file and its backup password therefore form another recovery route, even if you store your handwritten phrase and passphrase separately. Include that route in your access plan. [Oath’s published backup implementation](https://github.com/OathWallet/oath-wallet/blob/08ad3f1e00c5a8b22af3b21fcfd2a2ee854639a9/OathAtmosphere/Wallet/OathWalletVault.swift#L1500)

## Do not invent a way to split, scramble or encrypt the words

Dividing a phrase into arbitrary halves, changing the order, replacing words with personal clues or keeping one word only in memory creates a custom recovery scheme. Its security may be weaker than expected, and its instructions may be forgotten when you most need them.

Standardized secret sharing is different. **SLIP39** defines mnemonic shares and thresholds for reconstructing a secret; it is not made by cutting a BIP39 list into pieces. A properly configured threshold can tolerate specified missing shares, but losing too many still prevents recovery. Verify support in the exact wallet and recovery tools before adopting it. [SLIP39 specification](https://github.com/satoshilabs/slips/blob/master/slip-0039.md)

Multisignature is different again: it changes how transactions are authorized, rather than simply creating several backups of one secret. Such setups can require configuration records in addition to individual keys. Advanced arrangements deserve their own tested recovery procedure; do not add them casually to a basic phrase backup. Our [self-custody guide](https://articles.oathwallet.org/what-is-a-self-custody-wallet) explains the distinction.

## Record recovery context as well as the secret

A useful private inventory identifies which wallet a backup belongs to, its recovery format, whether an additional passphrase is required, and the networks and account choices you used. A known public receiving address can help confirm the result of a later restore; treat that address as privacy-sensitive context even though it cannot spend funds by itself.

Do not assume all word lists are interchangeable. Oath distinguishes BIP39, Electrum and aezeed recovery formats. Electrum and aezeed imports restore supported Bitcoin accounts, and aezeed recovery does not recreate Lightning channels or arbitrary custom LND accounts. [Oath’s supported import formats](https://help.oathwallet.org/articles/import-recovery-phrase)

Keep separate imported private keys and specialized wallet configurations in the recovery inventory too. The phrase for one wallet is not automatically a backup of every unrelated wallet visible in the same app. A wallet label or a familiar color is not evidence that the backup covers the correct accounts.

## Plan for emergencies and future access

Consider a situation in which you cannot explain your setup yourself. An authorized person may need to know that a recovery plan exists, which wallet software and format it concerns, and how the required material can be accessed under your intended arrangements. Bitcoin’s [security guidance](https://bitcoin.org/en/secure-your-wallet) includes planning for future access after death.

Keep procedural instructions separate from publicly shared documents and casual messages containing secrets. Do not distribute complete spending credentials simply to make an emergency plan sound comprehensive. For estate arrangements, obtain qualified advice appropriate to your circumstances and coordinate the practical access process with that plan.

Review the instructions after a move, a change in trusted contacts, a new wallet, a changed backup password or damage to a storage location. Rehearse the procedure with a separate unfunded practice wallet when teaching someone unfamiliar with recovery. Never demonstrate it by exposing your funded wallet’s words.

## What to do if your recovery phrase may be exposed

Treat a phrase entered into a phishing site, sent to someone else or found in an uncontrolled place as potentially compromised. Restoring it on a new phone does not make it a new secret. Neither changing Oath’s app passcode nor changing the password of a backup file revokes another person’s copy of the original recovery material. [Oath’s credential boundaries](https://oathwallet.org/security)

Prepare a **new wallet with newly generated recovery material in a trusted environment**, verify its backup and destination addresses, and plan how to move any remaining accessible assets safely. Review every affected network and account. Adding another account under the same compromised phrase does not solve the exposure. MetaMask’s [compromised-wallet guidance](https://support.metamask.com/stay-safe/protect-yourself/fighting-back-against-sweeper-bots/) explains this distinction.

If incoming funds are being moved out automatically, stop adding money to “try again” or pay gas. An attacker’s sweeper can take those deposits too. Use verified official support channels to understand network-specific options; do not trust unsolicited recovery messages or promises of guaranteed rescue. Remaining funds may not be recoverable, and already completed transfers cannot simply be canceled through the wallet.

After addressing immediate exposure, update saved receiving addresses and payment instructions so future funds do not arrive in the old wallet. Retain relevant public transaction records without sending anyone your phrase.

## What if the backup is missing but the wallet still opens?

Loss and exposure are different problems. If your backup is missing but you still have trusted working access, avoid deleting the app or resetting the device. Use the wallet’s documented recovery controls to make a verified replacement backup where available. If the old copy may have been found by someone else, follow the exposure procedure instead.

If all signing access and the required recovery material are gone, a public address, wallet name or transaction history is not enough to reconstruct the secret. Oath support cannot replace a missing recovery credential. [Oath’s recovery limits](https://oathwallet.org/security)

Recently Deleted is also not an independent backup: it is a time-limited local recovery feature. Do not rely on it to survive device loss, a reset or permanent deletion. [Recover a recently deleted Oath wallet](https://help.oathwallet.org/articles/recover-deleted-wallet)

## A final recovery-plan checklist

Before relying on a backup, confirm that:

- Every word is readable, complete and in its original position.
- You know which wallet and recovery format the material belongs to.
- Any required passphrase or backup password is preserved and recoverable independently of the original phone.
- Storage controls both access and the physical risks relevant to each location.
- Extra copies are intentional and tracked, rather than scattered through devices and accounts.
- Your verification checks identified the intended wallet, with any remaining limitations clearly understood.
- Your emergency instructions explain the process without broadcasting the secrets.

The strongest practical plan is one you can maintain and carry out accurately under stress. Start with a correct private copy, protect it deliberately, and test the recovery method before an emergency makes that test unavoidable.

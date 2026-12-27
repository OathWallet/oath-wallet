# Was bei Coldcard geschah

Oath Research · September 3, 2026

https://oathwallet.org/de/articles/coldcard-weak-seed-crisis-complexity-verifiable-wallet-security

Coinkite: Coldcard-Sicherheitswarnung – betroffene Versionen, Entropieumfang, korrigierte Releases und Migrationsanleitung.

In seiner [offiziellen Sicherheitswarnung](https://blog.coinkite.com/coldcard-mk3-seed-generation-warning/) erklärt Coinkite, dass die betroffene Firmware einen fehlerhaften Pfad zur Seed-Erzeugung verwendete. Wallet-Seeds, die auf Mk2- oder Mk3-Geräten mit Firmware 4.0.1 bis 4.1.9 erzeugt wurden, waren gefährdet, sofern nicht genügend private, unabhängige Würfelentropie hinzugefügt worden war oder eine starke, eindeutige BIP39-Passphrase eine zusätzliche Barriere geschaffen hatte. Die Warnung umfasst auch Seeds, die auf Mk4-, Mk5- und Q-Geräten vor deren korrigierten Standard- oder Edge-Versionen erzeugt wurden. Für diese späteren Geräte meldete Coinkite etwa 72 Bit Entropie statt der vorgesehenen 128 Bit.

Der Fehler entstand in einer im März 2021 veröffentlichten Firmware und blieb jahrelang latent. Der Hardwareschutz erfüllte seine Funktion für das ihm übergebene Geheimnis; das Problem bestand darin, dass der Prozess zur Erzeugung dieses Geheimnisses nicht die erwartete Unvorhersagbarkeit lieferte. Sobald Angreifer plausible Seeds mit vertretbarem Aufwand systematisch durchprobieren konnten, bot die öffentliche Blockchain einen perfekten Zugehörigkeitstest: Adressen ableiten, auf Guthaben prüfen und mit jedem rekonstruierten Schlüssel signieren. Weder eine Phishing-Aufforderung noch eine USB-Sitzung, ein gestohlenes Paket oder physischer Zugriff waren erforderlich.

Ein Wallet-Seed ist nicht deshalb sicher, weil er auf einen Menschen zufällig wirkt. Er ist sicher, wenn kein Angreifer die zugrunde liegenden Möglichkeiten mit vertretbarem Aufwand unterscheiden oder vollständig durchprobieren kann. Jedes Bit Entropie verdoppelt den Suchraum. Der Rückgang von 128 Bit auf 72 Bit macht einen Seed nicht nur „etwas schwächer“; er beseitigt 56 Verdopplungsstufen des Arbeitsaufwands. Ein noch kleinerer effektiver Suchraum verwandelt eine astronomisch unmögliche Suche in ein Ingenieurprojekt.

Die Wiederherstellungswörter bleiben syntaktisch gültig. Die Adressen sehen gewöhnlich aus. Die Hardware signiert normal. Backups lassen sich korrekt wiederherstellen. Dies ist ein stiller Fehler: Jedes sichtbare Ritual kann gelingen, obwohl die Sicherheitsgrundlage bereits zusammengebrochen ist. Genau deshalb erfordert die Zufallszahlenerzeugung deterministische Tests der Verdrahtung, Instrumentierung der Entropiequelle auf realen Geräten und Release-Nachweise, die den geprüften Quellcode mit der ausgelieferten Firmware verbinden.

## Ein Firmware-Update repariert keinen alten Seed

Korrigierte Firmware berichtigt die künftige Seed-Erzeugung; sie kann einem bereits bestehenden Seed nicht rückwirkend Entropie hinzufügen. Ein Wallet, das aus diesem Seed auf neuer Hardware wiederhergestellt wird, bleibt unter der Kontrolle desselben anfälligen Geheimnisses. Weder ein Austausch des Metallgehäuses noch die Installation einer mobilen App oder das Übertragen der Wörter zu einer anderen Marke ändert den Schlüssel. Die Guthaben müssen auf Adressen verschoben werden, die von einem neu erzeugten und unabhängig geschützten Seed abgeleitet sind.

Wie am 3. September 2026 verifiziert, führte Coldcards Statusseite Mk4/Mk5 Standard 5.6.1 und Q Standard 1.5.1Q als empfohlene Standardversionen auf. Die Mindestversionen mit Korrektur waren Mk2/Mk3 4.2.0 oder höher; Mk4/Mk5 Standard 5.6.0 oder höher; Q Standard 1.5.0Q oder höher; Mk4/Mk5 Edge 6.6.0X oder höher; und Q Edge 6.6.0QX oder höher. Die Release-Kanäle sind relevant: Eine numerisch höhere Edge-Version ist nicht automatisch einer korrigierten Standardversion gleichzusetzen.

### Falls Sie betroffen sein könnten

- 

Stellen Sie fest, welches Modell, welcher Release-Kanal und welche Firmware bei der Seed-Erzeugung verwendet wurden und ob die offizielle Ausnahme für unabhängige Würfelentropie eindeutig greift. Behandeln Sie den Seed im Zweifel als betroffen.

- 

Nutzen Sie ausschließlich offizielle Anleitungen. Rufen Sie die Coldcard-Warnung und die Seite zum Sicherheitsstatus direkt auf, prüfen Sie signierte Firmware und veröffentlichte Hashes und weisen Sie unaufgeforderte „Migrationshilfe“ zurück. Kein seriöser Helfer benötigt Ihre Wiederherstellungsphrase.

- 

Erzeugen Sie in einer korrigierten Umgebung einen vollständig neuen Seed. Bearbeiten Sie die alte Phrase nicht, mischen Sie ihre Wörter nicht neu und hängen Sie keine Wörter an. Ein neues Wallet benötigt neue Entropie. Bei einem erheblichen Guthaben sollten Sie eine unabhängige Implementierung oder eine sachgerecht konzipierte Multisignatur-Richtlinie erwägen, damit der Seed-Pfad eines einzelnen Anbieters nicht die einzige Vertrauenswurzel bleibt.

- 

Überprüfen Sie die Wiederherstellung vor der Einzahlung. Halten Sie das Backup vertraulich fest, stellen Sie es in einem kontrollierten Verfahren wieder her und bestätigen Sie den erwarteten öffentlichen Fingerabdruck oder die Empfangsadresse. Ein nie getestetes Backup ist eine bloße Annahme.

- 

Übertragen Sie zunächst einen kleinen Testbetrag und dann den Rest. Prüfen Sie Zieladresse und Bestätigung, bevor Sie den vollständigen Betrag übertragen. Vermeiden Sie übereilte Improvisation, aber verwechseln Sie ruhiges Vorgehen nicht mit der Erlaubnis, die Migration eines offengelegten Seeds aufzuschieben.

- 

Nehmen Sie den alten Seed außer Betrieb. Ein Firmware-Update und eine später hinzugefügte starke Passphrase reparieren ihn nicht. Bewahren Sie Aufzeichnungen auf, die für steuerliche oder rechtliche Zwecke erforderlich sind, ohne unnötige Kopien des Geheimnisses zu behalten.

Coinkite zufolge lieferten mindestens 50 faire, unabhängige und private Würfe im betroffenen Arbeitsablauf „Add Dice Rolls“ allein aus den Würfeln mindestens 128 Bit; 99 oder mehr Würfe lieferten etwa 256 Bit. Auf die genauen Bedingungen kommt es an. Wurde die Folge aufgezeichnet, beobachtet, verzerrt oder nicht unabhängig erzeugt oder bestehen Zweifel, darf aus der bloßen Anzahl keine Sicherheit abgeleitet werden. Eine starke, bereits zuvor bestehende BIP39-Passphrase kann eine zusätzliche Barriere bilden; Coinkite empfiehlt dennoch die Migration und beschreibt eine Passphrase nicht als Reparatur des Seeds.

## Wie Oath deine Schlüssel schützt

Oath beruht auf einer anderen Verwahrungsarchitektur: einer iPhone- und iPad-Anwendung mit öffentlich einsehbarem Quellcode anstelle eines dedizierten Hardware-Signers. Das [öffentliche Repository](https://github.com/OathWallet/oath-wallet) stellt den mobilen Client und Build-Anleitungen unter der MIT-Lizenz bereit. Das [veröffentlichte Sicherheitsmodell](https://oathwallet.org/data/security-model.json) besagt, dass Wallet-Geheimnisse über den app-spezifischen iOS-Schlüsselbund mit der Schutzklasse „nur dieses Gerät“ gespeichert werden, während die lokale Datenbank opake Referenzen statt Wiederherstellungsphrasen oder privater Schlüssel enthält. Transaktionen werden auf dem Gerät erstellt und signiert, bevor signierte Daten an die Netzwerkinfrastruktur gesendet werden.

Apples [Dokumentation zur Plattformsicherheit](https://support.apple.com/guide/security/intro-app-security-ios-ipados-visionos-secf49cad4db/web) beschreibt verpflichtende Codesignierung, identifizierte Entwickler, automatische und menschliche App-Store-Prüfung, Sandboxing und die Erzwingung von Signaturen zur Laufzeit. Die [Keychain-Dokumentation](https://support.apple.com/guide/security/secb0694df1a/1/web/1) beschreibt den Schutz einzelner Einträge und die Beteiligung der Secure Enclave an der Handhabung von Keychain-Schlüsseln. Dies sind reale Plattformkontrollen. Sie stellen nicht die Behauptung auf, Oaths private Blockchain-Schlüssel seien selbst Secure-Enclave-Schlüssel; Oath erhebt diese Behauptung ebenfalls nicht.

### Versionsnachweise

Die [Sicherheitsseite](https://oathwallet.org/security) von Oath erklärt die Schlüsselspeicherung und verlinkt die Versionsnachweise.

Jeder Prüfbericht nennt den geprüften Quellstand, die Prüfungen und ihre Ergebnisse.

Vergleiche deine Version mit der im Bericht genannten Version.

Mit Oath prüfst und signierst du Transaktionen auf deinem Gerät.

Lesen Sie als Nächstes Oaths Leitfäden zum [Create your first wallet](https://help.oathwallet.org/articles/create-wallet), zu [BIP39-Passphrasen](https://oathwallet.org/articles/add-bip39-passphrase-oath-wallet), zum [Sicherheitsmodell der Selbstverwahrung](https://oathwallet.org/articles/what-never-leaves-iphone-oath-self-custody-security-model) und zu [App-Passcode und Datenschutzkontrollen](https://oathwallet.org/articles/lock-oath-down-passcode-face-id-auto-lock-app-switcher-privacy).

## Primärquellen und technische Quellen

- 

[Coinkite: Coldcard-Sicherheitswarnung](https://blog.coinkite.com/coldcard-mk3-seed-generation-warning/) – betroffene Versionen, Entropieumfang, korrigierte Releases und Migrationsanleitung.

- 

[Coldcard: aktueller Sicherheitsstatus](https://coldcard.com/security/status) – aktuelle Releases, Umfang der unabhängigen Validierung, Einschränkungen und Status des Post-Mortem-Berichts.

- 

[Apple Platform Security: App-Sicherheit und Codesignierung](https://support.apple.com/guide/security/intro-app-security-ios-ipados-visionos-secf49cad4db/web) – iOS-Distribution, Sandboxing und Kontrollen der Laufzeitintegrität.

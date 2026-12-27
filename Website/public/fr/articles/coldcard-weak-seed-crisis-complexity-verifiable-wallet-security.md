# Ce qui est arrivé à Coldcard

Oath Research · September 3, 2026

https://oathwallet.org/fr/articles/coldcard-weak-seed-crisis-complexity-verifiable-wallet-security

Coinkite : avis de sécurité Coldcard — versions concernées, portée de l’entropie, versions corrigées et consignes de migration.

La [avis officiel de Coinkite](https://blog.coinkite.com/coldcard-mk3-seed-generation-warning/) indique que les micrologiciels concernés empruntaient un chemin défectueux de génération de la graine. Les graines de portefeuilles créées sur des Mk2 ou Mk3 avec les micrologiciels 4.0.1 à 4.1.9 étaient exposées, sauf si une entropie suffisante, privée et indépendante, avait été ajoutée au moyen de dés, ou si une phrase secrète BIP39 robuste et unique avait créé une barrière supplémentaire. L’avis vise également les graines générées sur des appareils Mk4, Mk5 et Q avant leurs versions Standard ou Edge corrigées. Pour ces appareils ultérieurs, Coinkite a fait état d’environ 72 bits d’entropie au lieu des 128 bits prévus.

La défaillance provenait d’un micrologiciel publié en mars 2021 et est demeurée latente pendant des années. La protection matérielle a bien opéré sur le secret qui lui avait été confié ; le problème tenait à ce que le processus de génération du secret n’offrait pas l’incertitude attendue. Dès lors qu’un attaquant pouvait énumérer des graines plausibles à un coût praticable, la blockchain publique fournissait un test d’appartenance parfait : dériver des adresses, y rechercher de la valeur et signer avec toute clé retrouvée. Aucune invite d’hameçonnage, session USB, colis volé ni aucun accès physique n’était nécessaire.

Une graine de portefeuille n’est pas sûre parce qu’elle paraît aléatoire à une personne. Elle l’est lorsqu’aucun adversaire ne peut, en pratique, distinguer ou énumérer les possibilités sous-jacentes. Chaque bit d’entropie double l’espace de recherche. Passer de 128 bits à 72 bits ne rend pas une graine « un peu plus faible » ; cela retranche 56 doublements de travail. Un espace de recherche effectif encore plus restreint transforme une recherche astronomiquement impossible en projet d’ingénierie.

Les mots de récupération restent syntaxiquement valides. Les adresses paraissent ordinaires. Le matériel signe normalement. Les sauvegardes se restaurent correctement. C’est une défaillance silencieuse : chaque rituel visible peut réussir alors que le postulat de sécurité s’est déjà effondré. C’est précisément pourquoi la génération de nombres aléatoires exige des tests déterministes du câblage, une instrumentation sur appareils réels autour de la source d’entropie et des preuves de publication qui relient le code source examiné au micrologiciel distribué.

## La mise à jour du micrologiciel ne répare pas une ancienne graine

Un micrologiciel corrigé rectifie la génération future de graines ; il ne peut ajouter rétroactivement de l’entropie à une graine qui existe déjà. Un portefeuille restauré à partir de cette graine sur un nouveau matériel reste contrôlé par le même secret vulnérable. Remplacer le boîtier métallique, installer une application mobile ou transférer les mots vers une autre marque ne change pas la clé. Les fonds doivent être déplacés vers des adresses dérivées d’une graine nouvellement générée et protégée de manière indépendante.

À la date de vérification du 3 septembre 2026, la page d’état de Coldcard indiquait Mk4/Mk5 Standard 5.6.1 et Q Standard 1.5.1Q comme versions Standard recommandées. Les versions corrigées minimales étaient Mk2/Mk3 4.2.0 ou ultérieure ; Mk4/Mk5 Standard 5.6.0 ou ultérieure ; Q Standard 1.5.0Q ou ultérieure ; Mk4/Mk5 Edge 6.6.0X ou ultérieure ; et Q Edge 6.6.0QX ou ultérieure. Les canaux de publication ont leur importance : une version Edge portant un numéro supérieur n’équivaut pas automatiquement à une version Standard corrigée.

### Si vous êtes susceptible d’être concerné

- 

Déterminez le modèle, le canal de publication, le micrologiciel employé lors de la génération de la graine et si l’exception officielle relative à des dés indépendants s’applique sans ambiguïté. En cas de doute, considérez la graine comme concernée.

- 

Ne suivez que les instructions officielles. Ouvrez directement l’avis Coldcard et la page de suivi de la sécurité, vérifiez le micrologiciel signé et les empreintes publiées, et refusez toute « aide à la migration » non sollicitée. Aucun intervenant légitime n’a besoin de votre phrase de récupération.

- 

Créez une graine entièrement nouvelle dans un environnement corrigé. Ne modifiez pas l’ancienne phrase, n’en réordonnez pas les mots et n’y ajoutez rien. Un nouveau portefeuille exige une nouvelle entropie. Pour un solde important, envisagez une implémentation indépendante ou une politique multisignature convenablement conçue, afin que le chemin de génération de graine d’un seul fournisseur ne soit pas l’unique racine de confiance.

- 

Vérifiez la récupération avant de déposer des fonds. Consignez la sauvegarde de manière confidentielle, restaurez-la selon une procédure maîtrisée et confirmez l’empreinte publique ou l’adresse de réception attendue. Une sauvegarde jamais testée n’est qu’une hypothèse.

- 

Effectuez d’abord un petit transfert d’essai, puis transférez le reste. Vérifiez la destination et la confirmation avant de déplacer l’intégralité du solde. Évitez toute improvisation précipitée, mais ne confondez pas une procédure calme avec l’autorisation de différer le traitement d’une graine exposée.

- 

Mettez l’ancienne graine hors service. Une mise à jour du micrologiciel et une phrase secrète robuste ajoutée ultérieurement ne la réparent pas. Conservez les documents nécessaires à des fins fiscales ou juridiques sans garder de copies superflues du secret.

Coinkite indique qu’au moins 50 lancers de dés équitables, indépendants et privés, effectués dans le processus Add Dice Rolls concerné, apportaient au moins 128 bits provenant des seuls dés ; 99 lancers ou davantage en apportaient environ 256. Les conditions exactes sont déterminantes. Si la séquence a été enregistrée, observée, biaisée, non indépendante ou demeure incertaine, ne déduisez pas sa sûreté du seul décompte. Une phrase secrète BIP39 robuste et préexistante peut ajouter une barrière, mais Coinkite recommande néanmoins la migration et ne présente pas une phrase secrète comme un moyen de réparer la graine.

## Comment Oath protège vos clés

Oath repose sur une architecture de conservation différente : une application iPhone et iPad dont le code source est accessible, plutôt qu’un dispositif de signature matériel dédié. Le [dépôt public](https://github.com/OathWallet/oath-wallet) expose le client mobile et les instructions de compilation sous licence MIT. Le [modèle de sécurité publié](https://oathwallet.org/data/security-model.json) indique que les secrets du portefeuille sont stockés par l’intermédiaire du trousseau iOS propre à l’application, avec une protection limitée à cet appareil, tandis que la base de données locale conserve des références opaques plutôt que des phrases de récupération ou des clés privées. Les transactions sont construites et signées sur l’appareil avant l’envoi des données signées à l’infrastructure réseau.

La [documentation d’Apple sur la sécurité de la plateforme](https://support.apple.com/guide/security/intro-app-security-ios-ipados-visionos-secf49cad4db/web) décrit la signature obligatoire du code, l’identification des développeurs, l’examen automatisé et humain de l’App Store, le cloisonnement applicatif et l’application des signatures à l’exécution. Sa [documentation relative au trousseau](https://support.apple.com/guide/security/secb0694df1a/1/web/1) décrit une protection propre à chaque élément et l’intervention de la Secure Enclave dans la gestion des clés du trousseau. Il s’agit de véritables contrôles de plateforme. Ils ne reviennent pas à affirmer que les clés privées de blockchain d’Oath sont elles-mêmes des clés de la Secure Enclave, et Oath ne formule pas cette affirmation.

### Historique des versions

La [page de sécurité](https://oathwallet.org/security) d’Oath explique comment les clés sont stockées et renvoie aux fiches des versions.

Chaque rapport indique la version du code examinée, les contrôles effectués et leurs résultats.

Comparez votre version à celle du rapport.

Avec Oath, vous vérifiez et signez les transactions sur votre appareil.

Poursuivez votre lecture avec les guides d’Oath sur [Create your first wallet](https://help.oathwallet.org/articles/create-wallet), [les phrases secrètes BIP39](https://oathwallet.org/articles/add-bip39-passphrase-oath-wallet), [le modèle de sécurité de l’auto-conservation](https://oathwallet.org/articles/what-never-leaves-iphone-oath-self-custody-security-model) et [le code d’accès de l’application et les contrôles de confidentialité](https://oathwallet.org/articles/lock-oath-down-passcode-face-id-auto-lock-app-switcher-privacy).

## Sources primaires et techniques

- 

[Coinkite : avis de sécurité Coldcard](https://blog.coinkite.com/coldcard-mk3-seed-generation-warning/) — versions concernées, portée de l’entropie, versions corrigées et consignes de migration.

- 

[Coldcard : état actuel de la sécurité](https://coldcard.com/security/status) — versions actuelles, périmètre de la validation indépendante, limites et état du rapport post-mortem.

- 

[Sécurité des plateformes Apple : sécurité des applications et signature du code](https://support.apple.com/guide/security/intro-app-security-ios-ipados-visionos-secf49cad4db/web) — distribution iOS, cloisonnement applicatif et contrôles d’intégrité à l’exécution.

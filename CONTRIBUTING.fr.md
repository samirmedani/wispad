# Contribuer à Wispad

*In English: [CONTRIBUTING.md](CONTRIBUTING.md)*

Merci de vouloir aider. Toute modification passe par une pull request, relue et fusionnée par le mainteneur. Ouvre une
issue avant d'écrire une fonction, un changement de comportement, un moteur de voix ou une dépendance : une pull
request non annoncée peut être refusée même si elle fonctionne.

## Préparer ton Mac

Il te faut macOS 15.6 ou plus récent, Xcode 26 ou plus récent et [XcodeGen](https://github.com/yonaskolb/XcodeGen).
Aucun compte développeur Apple n'est nécessaire.

```sh
brew install xcodegen
git clone https://github.com/samirmedani/wispad.git
cd wispad
scripts/install-hooks.sh
```

La dernière ligne active des garde-fous Git : ils refusent les secrets, les fichiers privés et les envois directs sur
`main`.

## Construire et ouvrir ta copie

```sh
scripts/build.sh
open "build/DerivedData/Build/Products/Debug/Wispad Dev.app"
```

Wispad Dev vit à côté du Wispad de tous les jours, avec ses propres autorisations, réglages, clés et historique (dans
`~/Library/Application Support/Wispad Dev`). Les deux écoutent le même raccourci : quitte d'abord l'autre, ou choisis un
autre raccourci dans l'un des deux.

Pour travailler dans Xcode, lance `xcodegen generate`, puis ouvre `Wispad.xcodeproj`. Git ignore ce projet : c'est
`project.yml` qu'il faut modifier.

**Les autorisations après une nouvelle compilation.** Sans compte Apple, chaque compilation est une nouvelle app pour
macOS. Si le raccourci ne répond plus, retire Wispad Dev de Réglages Système › Confidentialité et sécurité ›
Accessibilité, puis ajoute-le à nouveau. Un compte Apple gratuit évite cela : connecte-toi dans Xcode › Settings ›
Accounts, puis crée `Signing.local.xcconfig` à la racine du dépôt (Git l'ignore).

```
DEVELOPMENT_TEAM = YOUR_TEAM_ID
CODE_SIGN_IDENTITY = Apple Development
ENABLE_HARDENED_RUNTIME = YES
```

## Tester

```sh
scripts/test.sh
scripts/test.sh --filter SnapshotTests
scripts/check.sh
```

- `scripts/test.sh` joue tous les tests, sans micro, réseau, clé ni fenêtre. `--filter` en joue une partie.
- `scripts/check.sh` est ce que GitHub lance sur une pull request : tests, traductions, compilation Release.
- Pour voir les écrans sans ouvrir l'app : `WISPAD_APERCU=/tmp/wispad scripts/test.sh --filter SnapshotTests` écrit une
  image de chacun.
- Pour dicter sans clé : sur une puce Apple, une copie neuve utilise la reconnaissance vocale de ton Mac. Elle
  télécharge son modèle une fois : 335 Mo, puis 1,4 Go de plus sur un Mac de 16 Go de mémoire ou plus.
- Les tests qui appellent des services en ligne demandent des clés créées pour eux (`scripts/test-keys.sh`), jamais
  celles de l'app. Ils coûtent quelques centimes, et personne ne te demande de les lancer.
- Pour essayer toute la fabrication d'une release sans compte Apple et sans rien publier :
  `WISPAD_RELEASE_REHEARSAL=1 WISPAD_SIGNING_IDENTITY=- scripts/release.sh`.

## Envoyer une pull request

1. Fais un fork du dépôt, puis une branche par sujet : `fix/collage-chrome`, `feat/listes-numerotees`.
2. Ajoute un test pour ce que tu ajoutes ou corriges. Il échoue avant ton changement et passe après.
3. Si le comportement change, mets à jour [docs/COMPORTEMENT.md](docs/COMPORTEMENT.md) dans la même pull request.
4. Lance `scripts/check.sh`.
5. Garde la pull request petite, sur un seul sujet. Elle devient un seul commit sur `main`, avec son titre pour message.

Règles des commits, vérifiées par GitHub :

- Première ligne de 72 caractères au plus : « Corrige le collage dans Chrome ». Puis une ligne vide et le pourquoi, s'il
  n'est pas évident.
- Signés avec `git commit -s` : tu certifies avoir le droit de proposer ce code sous la licence du projet
  ([Developer Certificate of Origin](https://developercertificate.org)). En cas d'oubli, lance
  `git rebase --signoff main`, puis `git push --force-with-lease` sur ta branche.
- Pas de commit de fusion : remets ta branche sur `main` avec un rebase.

## Ajouter un moteur ou une langue

[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) donne le détail (section « Ajouter… »).

- **Moteur de voix en ligne** : un cas dans `ProviderID` (`Sources/WispadCore/Speech/Catalog.swift`). Le compilateur montre
  ensuite ce qui manque : flux, enregistrement, prix.
- **Service de correction** : une entrée dans `CleanupProvider.all` (`Sources/WispadCore/Proofreading/CleanupProvider.swift`).
- **Modèle sur le Mac** : une entrée dans `Sources/LocalVoice/VoiceModel.swift`, pour un fichier que transcribe.cpp sait
  lire et dont la licence permet la redistribution. Crédite-le dans `THIRD-PARTY-NOTICES.md`.
- **Langue de dictée** : un cas dans `DictationLanguage` (`Sources/WispadCore/Speech/Language.swift`), puis ses consignes de
  correction, ses dates et ses nombres. Teste-la avec des phrases inventées.
- **Texte d'interface** : écrit en français dans le code, puis traduit en anglais avec `scripts/localize.sh export` et
  `scripts/localize.sh import`. Pour une autre langue d'interface, ouvre d'abord une issue.

## Ce qui est refusé

- Journaliser ou envoyer un texte dicté, le texte autour du curseur, l'audio ou une clé. Wispad n'a aucune télémétrie.
- Prendre le focus, montrer une fenêtre ou ouvrir le micro sans qu'on l'ait demandé. Un appui court sur le raccourci ne
  fait rien.
- Des clés API traitées hors d'`APIKeys`, ou rangées dans le Trousseau de macOS.
- Une dépendance ajoutée sans issue, ou du code pris dans une autre app de dictée.

## Ce qui ne doit jamais entrer dans le dépôt

- Clés, jetons, certificats, identifiants d'équipe Apple.
- Noms, adresses e-mail, chemins de ton Mac, voix enregistrées, historique de dictée, journaux.
- Une phrase vraiment dictée par quelqu'un, même pour montrer un bug. Inventes-en une avec la même erreur.

Un secret envoyé par erreur doit être révoqué là où il a été créé, même après sa suppression.

## Conduite, sécurité et licence

En participant, tu acceptes de suivre le [code de conduite](CODE_OF_CONDUCT.md). Une faille se signale en privé, comme
l'explique [SECURITY.md](SECURITY.md). Ta contribution est publiée sous la [licence MIT](LICENSE).

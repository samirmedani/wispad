# Wispad — consignes pour contribuer (humains et agents)

Dictée vocale open source pour macOS. Lire [README.md](README.md), puis [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)
avant d'ajouter un fournisseur, un réglage ou un écran.

## Réponses au mainteneur

- Courtes et simples : le résultat d'abord, en quelques phrases. Pas de tableau, de liste de chiffres ni
  d'explication technique sans demande.

## Règles

- Ne jamais journaliser les transcriptions, le contexte autour du curseur ni les clés API.
- Clés API, seulement via `APIKeys` : fichier de l'app, ou coffre de secrets configuré par l'utilisateur. Jamais le
  Trousseau macOS, jamais une clé dans le code, les tests, les journaux ou Git.
- Tests réseau seulement avec des clés de test dédiées `WISPAD_TEST_*` (`scripts/test-keys.sh`), jamais celles de l'app.
- Un appui simple sur le raccourci ne doit ni ouvrir le micro, ni afficher la bulle, ni démarrer une dictée.
- Observer d'autres apps de dictée seulement comme comportement visible : ne pas extraire leur code.
- Builds et tests en arrière-plan : ne jamais activer, mettre au premier plan ni afficher à l'écran une fenêtre, une
  bulle ou une démo de test (`--show-window`) sans demande explicite : le Mac sert pendant ce temps. Images des
  écrans par les tests, relance technique avec `--background`.
- Tests visuels uniquement hors écran : `WISPAD_APERCU=<dossier> scripts/test.sh --filter SnapshotTests` écrit les images
  des écrans et de la bulle, sans rien afficher (tests `*SnapshotTests`).
- Exemples inventés seulement, partout (code, tests, bancs, docs, CHANGELOG, notes de version, PR, commits) : jamais
  une phrase dictée ou écrite par un utilisateur ou le mainteneur, même pour illustrer un bug réel. Reproduire la même
  erreur dans une phrase neutre ; une paire de mots mal entendus (« mots » → « mope ») suffit souvent.
- Aucune donnée personnelle dans le dépôt : ni nom, e-mail, chemin de machine, serveur, identifiant d'équipe Apple
  (il va dans `Signing.local.xcconfig`, ignoré par Git), ni enregistrement de voix.

## Développement

- Mac à puce Apple seulement (`arm64`) : ne rien écrire, compiler ni tester pour les Mac Intel. `MacRequirement` garde leur
  nom, pour ne pas leur proposer une mise à jour qu'ils n'ouvriraient pas.
- Pas de petite version à chaque correction : elles s'accumulent sur la branche de la prochaine version, que le mainteneur
  essaie au quotidien. Fusion et release quand il le demande.
- Jamais de push sur `main` : une branche par sujet, puis une pull request relue et fusionnée par le mainteneur
  (squash). Commits signés `git commit -s`, première ligne de 72 caractères au plus. Détails : [CONTRIBUTING.md](CONTRIBUTING.md).
  Garde-fous Git : `scripts/install-hooks.sh` ; ne jamais les contourner (`--no-verify`).
- La vérification GitHub compile avec Xcode 26 : un code qui passe seulement avec un Xcode plus récent échoue.
  Ne fusionner qu'avec les trois vérifications vertes.
- Mettre à jour `docs/COMPORTEMENT.md` dans le même commit qu'un changement de comportement.
- Banc du texte (`scripts/text-bench.sh`, [docs/BANC-TEXTE.md](docs/BANC-TEXTE.md)) : facultatif, la release ne
  l'exige plus. Un nouveau fichier qui transforme le texte s'ajoute à `scripts/text-paths.txt`.
- Textes d'interface en français dans le code (littéral SwiftUI ou `String(localized:)`), traduits en anglais avec
  `scripts/localize.sh` ; `scripts/localize.sh check` doit passer. `WispadCore` ne porte aucun texte d'interface.
- Outils de développement (aperçus, démos, sondes, autotests) en `#if DEBUG` uniquement.
- `scripts/check.sh` (tests, traductions, compilation Release) avant une pull request.

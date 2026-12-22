# Architecture

Wispad est une app macOS en Swift 6 (SwiftUI et AppKit, macOS 14 au minimum). Ce document dit où vit chaque chose et
pourquoi certains choix surprennent. Les règles visibles par la personne sont dans [COMPORTEMENT.md](COMPORTEMENT.md).

## Modules

| Cible | Dossier | Rôle |
| --- | --- | --- |
| `WispadCore` | `Sources/WispadCore` | Logique pure : texte, services, base, synchro. macOS et iOS, aucun texte d'interface. |
| `LocalVoice` | `Sources/LocalVoice` | Transcription sur ce Mac : modèles, téléchargement, moteur. Dépend de `WispadCore`. |
| `WispadApp` | `Sources/Wispad` | L'app : micro, raccourci, collage, écrans. Dépend des deux autres. |

- `App/AppMain.swift` est hors de `WispadApp` dans `Package.swift`, pour que l'app se compile et se teste comme une
  bibliothèque. Xcode l'ajoute pour faire l'app.
- `Wispad.xcodeproj` est généré par `xcodegen` depuis `project.yml` ; il ne se modifie pas à la main.
- Une seule dépendance externe : `CTranscribe` (transcribe.cpp, MIT), un binaire dont la version et l'empreinte sont
  figées dans `Package.swift`.

### `Sources/WispadCore`

| Dossier | Contenu |
| --- | --- |
| `Audio` | Seuils de la voix, pauses, fin de voix, WAV et FLAC, découpe d'un long fichier |
| `Speech` | Langues, catalogue des modèles en ligne, flux, envoi d'un fichier |
| `Text` | Assemblage du flux, vote entre écoutes, consigne, garde-fou, formats, finitions |
| `Proofreading` | Services de relecture, relais, délais, tarifs |
| `Dictionary` | Mots, origine, apprentissage, suggestions |
| `Insertion`, `Shortcuts` | Décisions pures du collage et du raccourci, sans appel à macOS |
| `Storage` | Base SQLite, copies, réparation, fichier de configuration |
| `Sync`, `Updates`, `Statistics`, `Support` | Synchro, versions, calculs, réseau et outils communs |

### `Sources/Wispad`

| Dossier | Contenu |
| --- | --- |
| `App` | Lancement, dépendances, autorisations, rangement dans Applications, secours |
| `Audio` | Micro, conversion, enregistrement sur le disque |
| `Dictation` | `DictationCoordinator`, qui mène une dictée du début à la fin |
| `Voice` | Choix entre ce Mac et le mode en ligne, suivi du modèle |
| `Insertion` | Lecture du champ, collage, presse-papiers |
| `Shortcuts` | Écoute du clavier, enregistrement d'un raccourci |
| `Model` | `AppModel` (état de l'app) et `AppSettings` |
| `Services` | Clés, réseau, santé des services, modèles proposés |
| `Interface` | `Brand`, `Bubble`, `Controls`, `Main`, `MenuBar`, `Settings`, `Welcome`, `Windows` |
| `Sync`, `Updates`, `Help` | Côté Mac de la synchro et des mises à jour, aide |

## Parcours d'une dictée

1. **Touche.** `KeyboardTap` reçoit les événements, `HotkeyMonitor` les passe à `HotkeyLogic`, qui reconnaît le geste.
   Sans accès aux autres apps, `PlainShortcuts` enregistre un raccourci ordinaire auprès de macOS.
2. **Démarrage.** `DictationCoordinator` crée une `Capture`, lit le contexte du champ (`ContextProbe`) et ouvre le micro.
3. **Son.** `AudioCapture` écoute, `CapturePipeline` convertit en 16 kHz mono. Le même son part vers le fichier
   (`AsyncWAVWriter`), la bulle et la transcription.
4. **Transcription.** Selon `VoiceSource` :
   - sur ce Mac, `LocalVoiceSession` alimente `LocalTranscriber`, que `SpeechWindows` découpe dans les silences ;
   - en ligne, `LiveSpeechSession` ouvre un flux, et `BatchTranscriber` envoie le fichier si besoin.
5. **Relecture préparée.** À chaque pause, `DictationCoordinator+EarlyCorrection` prépare la relecture.
   `SegmentedCorrection` relit une longue dictée phrase par phrase.
6. **Arrêt.** `VoiceTail` attend la fin du dernier mot. La `Capture` devient un `FinishJob` : le micro est libre et une
   autre dictée peut commencer.
7. **Texte retenu.** En ligne, `TranscriptConsensus` et `ListeningVote` départagent les écoutes. Sur ce Mac, il n'y en a
   qu'une.
8. **Mise au propre.** `TextCleaner` interroge le service, `FidelityGuard` (ou `PlainGuard`) compare la réponse à ce qui a
   été entendu, `LocalFinish` (ou `PlainFinish`) applique les formats.
9. **Collage.** `TextInserter` crée un `InsertionAttempt`, qui vérifie l'app visée, envoie ⌘V, relit le champ, puis
   `ClipboardKeeper` rend le presse-papiers.
10. **Suite.** La dictée est rangée par `HistoryStore`. `CorrectionWatcher` regarde si un mot est corrigé.

Les étapes 6 à 10 tiennent dans un `FinishJob` par dictée. Les textes se collent dans l'ordre des dictées, quel que soit
celui des réponses.

## Choix qui surprennent

### Un appel qui attend n'utilise jamais un fil de Swift concurrency

Ces fils sont aussi nombreux que les cœurs, et macOS n'en ajoute pas quand l'un d'eux est bloqué. Une app figée,
interrogée par l'accessibilité, arrêtait ainsi jusqu'aux minuteries de la dictée. Ces appels passent par `BlockingQueue` :

- **file partagée** quand l'ordre compte : fichier des clés, autorisations, installation d'une mise à jour ;
- **file neuve** quand un appel ne doit en retarder aucun autre : champ d'une autre app, presse-papiers, accès au micro.

La dictée n'attend la réponse qu'un temps borné. `BlockingWorkTests` vérifie la file utilisée.

### Les frontières du système sont remplaçables

Micro, réseau, clés, collage et sons passent par `AppDependencies`. Les tests n'ouvrent jamais le vrai micro ni le vrai
réseau. `DictationCoordinatorPropertyTests` joue des séquences tirées au hasard (graine fixe) et vérifie que tout revient
au repos : un seul collage, jamais après une annulation, micro fermé. Une séquence qui a révélé un défaut reste dans
`DictationSequenceRegressionTests`.

### La voix locale est refusée par le code en ligne

`LiveSpeechSession` et `BatchTranscriber` lèvent `SpeechError.staysHere` pour une demande locale. La promesse « ta voix
ne part pas » ne dépend donc pas d'un écran ni du coordinateur.

### Le garde-fou n'a pas confiance dans le modèle

Une consigne ne suffit pas à empêcher un modèle d'inventer. Chaque réponse est comparée mot à mot à la transcription, sur
le Mac. Le français et l'anglais ont des règles fines, qui réparent. Les autres langues n'ont que `PlainGuard`, qui accepte
ou refuse : une règle française ou anglaise abîmerait leur texte. C'est ce que dit `DictationLanguage.hasGrammar`.

### Le collage passe par ⌘V

L'accessibilité sait écrire dans un champ, mais toutes les apps ne la prennent pas en charge. ⌘V marche presque
partout ; l'accessibilité puis la frappe servent de secours. Le prix est un passage par le presse-papiers, d'où
`ClipboardKeeper`, qui ne rend l'ancien contenu que si personne n'a copié autre chose.

### Une seule autorisation pour écrire et entendre la touche

`KeyboardTap` est un filtre actif. Il n'a besoin que de l'accès aux autres apps, jamais de la surveillance de l'entrée.
Les noms des volets de macOS changent d'une version à l'autre : `SystemLabels` les lit dans le système.

### Les réglages se lisent un par un et s'écrivent par fusion

Un seul bloc JSON, sous `wispad.settings.v1`. Une mise à jour ne doit rien faire perdre, un retour en arrière non plus :

- une valeur illisible reprend son défaut sans toucher aux autres ;
- `StoredJSON.merged` ne récrit que ce qui a changé, et garde les clés inconnues d'une version plus récente ;
- `SettingsWriter` regroupe les écritures hors du fil principal ;
- les clés de `AppSettings.retiredKeys` sont les seules effacées, après une copie ;
- `AppSettings.deviceOnlyKeys` ne quittent jamais le Mac (export, synchro).

L'identifiant de l'app, son dossier et les noms des clés ne changent pas : `StorageIdentityTests` le vérifie.

### La base n'évolue que par ajout

`HistoryStore` ajoute des colonnes, sans jamais en retirer ni en renommer : une version précédente peut rouvrir la base.
`HistoryStore.schemaVersion` augmente à chaque évolution ; `HistoryBackup` fait alors une copie saine avant d'ouvrir.

### Une commande de coffre demande un accord

Un processus lancé par Wispad hérite de ses autorisations. `KeyCommandApprovals` garde l'empreinte de la commande
acceptée ; `APIKeys` n'en lance pas d'autre.

### Une release se déclare

Seul `scripts/release.sh` pose la clé `WispadRelease` dans `Info.plist`. Sans elle, l'app est une compilation des sources :
elle montre son retard sur `main` et ne se remplace pas elle-même.

### Une mise à jour est à l'essai

`UpdateInstaller` échange l'ancienne app et la nouvelle en une opération du système de fichiers. `UpdateTrial` garde
l'ancienne une minute. La surveillance est faite par de petits processus à part, car une app qui plante au lancement ne
peut pas se réparer elle-même.

### Une seule session réseau

Tout passe par `Network.session` ou `Network.configuration()`. Les autres sessions gardent textes et clés dans un cache sur
le disque ; `scripts/check.sh` les refuse.

## Ajouter…

### Un fournisseur de relecture

1. Une entrée dans `CleanupProvider.all` : compte, nom, adresse, forme et page des clés, réglages de la requête.
2. Un cas dans `UsageAPI` et son tarif dans `Pricing.tokenRate`.
3. Le rôle de sa clé dans `APIKeys.purpose`.
4. Le nom lisible de ses modèles dans `CleanupModelText.name`.

Le choix du modèle, la vérification de la clé, sa reconnaissance et son nom dans un coffre en découlent. Une API qui n'a
pas le format d'OpenAI a son propre type, comme `AnthropicAPI`.

### Un fournisseur de voix en ligne

1. Un cas dans `ProviderID`, avec ses modèles et ses prix dans `Catalog.swift`.
2. Le flux dans `LiveSpeechSession`, le fichier dans `BatchTranscriber`.
3. Ses appels dans `UsageAPI`.

### Un modèle de voix sur ce Mac

1. Une entrée dans `VoiceModel.swift` : fichier, taille, empreinte, révision figée, mémoire conseillée.
2. Une copie du fichier dans la release GitHub des modèles, qui sert de seconde source.
3. Sa licence dans [THIRD-PARTY-NOTICES.md](../THIRD-PARTY-NOTICES.md), affichée par l'app.

### Une langue

1. Un cas dans `DictationLanguage`, avec son nom dans sa propre langue.
2. Son code dans `VoiceModel.languages` si le modèle local l'écrit.
3. Ses hésitations, négations et mots de reprise dans `LanguageWords`, sa ligne dans `PlainPrompt`.
4. Sa reconnaissance automatique dans `LanguageGuess`.
5. Vingt phrases inventées dans `WorldPhrases` (tests), et un exemple dans `WritingSample`.

`hasGrammar` reste faux tant que la langue n'a pas ses règles de nombres, de dates et de fidélité.

### Un réglage

1. Une propriété dans `AppSettings`, avec le défaut d'une nouvelle installation.
2. Sa lecture dans `init(from:)` par `value`, `number` (avec ses bornes) ou `table`. Si une installation existante doit
   garder l'ancien comportement, c'est là que la valeur change.
3. Dans `deviceOnlyKeys` s'il est propre à ce Mac.
4. Une rangée `SettingRow` ou `SettingToggle` dans le volet concerné.
5. Une valeur dans la fixture `customized` de `SettingsUpgradeTests`, et un test qui lit un ancien bloc sans la clé.

Ne jamais reprendre le nom d'un réglage retiré. Pour en retirer un, supprimer la propriété suffit ; l'ajouter à
`retiredKeys` si son ancienne valeur doit être effacée.

### Un écran

- Dans la fenêtre : un cas dans l'énumération de `MainScreen.swift` et une page dans `Interface/Main`.
- Dans les réglages : un cas dans `SettingsPane` et un volet dans `Interface/Settings`.
- Couleurs, polices et animations viennent de `Interface/Brand`, contrôles communs de `Interface/Controls`.
- Une image dans le test `*SnapshotTests` correspondant.

L'identité est décrite dans [design/README.md](../design/README.md).

### Un texte d'interface

1. L'écrire en français, comme littéral SwiftUI ou avec `String(localized:)`.
2. `scripts/localize.sh export`, traduire, puis `scripts/localize.sh import`.
3. `scripts/localize.sh check` doit passer.

### Un outil de développement

Dans `DevTools` ou un fichier entouré de `#if DEBUG`. Il ne doit jamais être dans la version publiée.

## Synchro

- `SyncCrypto` chiffre, `SyncTransports` parle au stockage, `SyncEngine` échange les lots, `SyncPace` et `SyncRetry`
  décident du rythme. Tous sont dans `WispadCore`.
- `HistoryStore+Sync` garde ce qui reste à envoyer et la position de chaque appareil, dans la même base que les dictées.
- `SyncController` relie le tout à l'app et range l'accès au stockage dans `sync-config.json`, lisible par le seul compte.
- Le format est dans [SYNC-PROTOCOL.md](SYNC-PROTOCOL.md).

## Vérifier

| Commande | Ce qu'elle vérifie |
| --- | --- |
| `scripts/test.sh` | Tests locaux, sans micro, réseau, clé ni fenêtre |
| `scripts/check.sh` | Tests, traductions et compilation Release ; `--fast` sans la compilation |
| `WISPAD_APERCU=<dossier> scripts/test.sh --filter SnapshotTests` | Images des écrans, clair et sombre, sans rien afficher |
| `scripts/live-test.sh <filtre>` | Vrais services, avec des clés de test |
| `scripts/text-bench.sh` | Qualité du texte, voir [BANC-TEXTE.md](BANC-TEXTE.md) |
| `scripts/voice-bench.py` | Voix sur ce Mac : mots faux et attente, voir [BANC-VOIX.md](BANC-VOIX.md) |
| `scripts/screens.sh` | Images de tous les écrans, sans fenêtre, en français ou en anglais |
| `scripts/franglais-bench.sh`, `scripts/model-bench.sh`, `scripts/report-bench.sh` | Franglais, modèles de relecture, erreurs signalées |
| `WISPAD_REPLAY=60 swift test --filter DictationReplayTests` | Temps entre l'arrêt et le collage, services simulés |
| `WISPAD_PROBE_FIELDS=<app> swift test --filter ProbableInputProbeTests` | Champ probable d'une vraie fenêtre, en lecture seule |

- `scripts/dev.sh` compile et relance « Wispad Dev », à côté de l'app installée ; `scripts/build.sh` compile seulement.
- L'app de développement accepte des sondes (`DevTools.swift`). `--self-test` affiche une vraie fenêtre : il exige
  `--show-window` et une demande explicite.
- `WISPAD_RELEASE_REHEARSAL=1 scripts/release.sh` répète une publication sans rien publier.

<p align="center">
  <img src="docs/images/hero.jpg" alt="Wispad sur macOS : le fil des Dictées au premier plan, avec les Statistiques derrière" width="100%">
</p>

<p align="center">
  <img src="docs/images/icon.png" alt="Icône de Wispad" width="112" height="112">
</p>

<h1 align="center">Wispad</h1>

<p align="center">
  <b>Parle, Wispad écrit.</b><br>
  La dictée vocale open source uniquement pour macOS : double appui sur fn, et ton texte, déjà corrigé, s'écrit là où tu tapes.
</p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-14%2B-111111?logo=apple&logoColor=white" alt="macOS 14 ou plus récent">
  <img src="https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white" alt="Swift 6">
  <a href="LICENSE"><img src="https://img.shields.io/badge/licence-MIT-e5483f" alt="Licence MIT"></a>
  <a href="#versions"><img src="https://img.shields.io/badge/maintenu-activement-2ea44f" alt="Maintenu activement"></a>
  <a href="https://github.com/samirmedani/wispad/actions/workflows/ci.yml"><img src="https://img.shields.io/github/actions/workflow/status/samirmedani/wispad/ci.yml?branch=main&label=v%C3%A9rification" alt="Vérification GitHub Actions"></a>
  <a href="https://github.com/samirmedani/wispad/stargazers"><img src="https://img.shields.io/github/stars/samirmedani/wispad?logo=github&label=%C3%A9toiles" alt="Étoiles GitHub"></a>
  <a href="#téléchargements"><img src="https://img.shields.io/github/downloads/samirmedani/wispad/total?label=t%C3%A9l%C3%A9chargements&color=e5483f" alt="Téléchargements"></a>
</p>

<p align="center">
  <a href="https://github.com/samirmedani/wispad/releases/latest/download/Wispad.dmg"><img src="https://img.shields.io/github/v/release/samirmedani/wispad?label=T%C3%A9l%C3%A9charger%20pour%20macOS&logo=apple&logoColor=white&color=e5483f&style=for-the-badge" alt="Télécharger Wispad pour macOS"></a>
</p>

<p align="center">
  <a href="#versions">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/samirmedani/wispad/metrics/status-dark.svg">
      <img src="https://raw.githubusercontent.com/samirmedani/wispad/metrics/status-light.svg" alt="État de Wispad : maintenu activement, dernière version avec sa date et son heure de publication, nombre de versions" width="720">
    </picture>
  </a>
</p>

<p align="center">
  <a href="#installer"><b>Installer</b></a> ·
  <a href="#fonctionnalités"><b>Fonctionnalités</b></a> ·
  <a href="#fournisseurs"><b>Clés API</b></a> ·
  <a href="#confidentialité"><b>Confidentialité</b></a> ·
  <a href="#versions"><b>Versions</b></a> ·
  <a href="#contribuer"><b>Contribuer</b></a> ·
  <a href="https://yatofix.com/wispad"><b>Site</b></a>
</p>

> *Note sur les plateformes : Wispad est uniquement disponible sur macOS pour le moment. Les versions Windows, iPhone et
> iPad sont en cours de construction : pour le moment, je ne suis pas satisfait de ce que ça donne, donc je ne les
> propose pas tant que le résultat n'est pas propre et au niveau de la version Mac.*
>
> *English: Wispad is open-source voice dictation for macOS only for now (Windows, iPhone and iPad versions are still
> under construction, as I'm not satisfied with their quality yet). Double-press fn, speak, and the text is typed
> wherever your cursor is, in any app, with automatic cleanup (punctuation, technical terms, spoken self-corrections,
> bullet lists) in French and English. Bring your own API keys (xAI, OpenAI, DeepSeek) and pay each provider directly:
> no Wispad server, no account, no telemetry. Actively maintained: new versions ship every week, and the app updates
> itself in one click.*

<p align="center">
  <img src="docs/images/demo.svg" alt="Animation : double appui sur fn, la bulle de Wispad écoute « On se voit mardi… euh non, mercredi à quatorze heures », puis « On se voit mercredi à 14 h. » s'écrit lettre par lettre" width="100%">
</p>

<p align="center"><sub>Tu te reprends à voix haute, Wispad écrit ce que tu voulais dire.</sub></p>

## Comment ça marche

<p align="center">
  <img src="docs/images/comment.svg" alt="Trois étapes : double appui sur fn, tu parles, le texte s'écrit là où tu tapes" width="100%">
</p>

| Raccourci | Effet |
| :--- | :--- |
| <kbd>fn</kbd> <kbd>fn</kbd> | Dictée mains libres ; un appui suivant l'arrête. |
| <kbd>fn</kbd> maintenu | Dictée tant que la touche est tenue. |
| <kbd>⇧</kbd> pendant la dictée | **Maj pour envoyer** : la dictée s'arrête, le texte se colle, puis Entrée part toute seule (désactivable). |
| <kbd>esc</kbd> | Annule l'écoute, rien n'est inséré. |

Le raccourci se change dans Réglages › Raccourci.

Un appui simple au repos ne fait rien : ni micro, ni bulle. La bulle, en verre noir au-dessus du Dock, montre le
spectre de ta voix pendant l'écoute ; le texte transcrit, corrigé puis collé arrive dans l'app où se trouve ton
curseur : messagerie, e-mail, éditeur de code, terminal, navigateur.

## Fonctionnalités

<table>
  <tr>
    <td colspan="2" align="center">
      <img src="docs/images/ecran-home.png" alt="Écran Dictées de Wispad : fil continu des dictées classées par jour, avec l'app, le nombre de mots et le statut">
      <br><b>Dictées</b> · tout est gardé sur ton Mac dans un fil continu, cherchable ; une longue dictée s'ouvre en entier au survol, une dictée ratée se retranscrit. Le défilement reste fluide même avec des milliers d'entrées.
    </td>
  </tr>
  <tr>
    <td width="50%" align="center">
      <img src="docs/images/ecran-profile.png" alt="Statistiques, onglet Profil : rythme, mots et tics, et carte Ton cerveau en 3D avec un portrait écrit">
      <br><b>Statistiques · Profil</b> · tes chiffres, ton rythme, tes mots et tes tics ; en option, ton cerveau en 3D, par mots ou par sujets lus par une IA, avec le coût annoncé avant.
    </td>
    <td width="50%" align="center">
      <img src="docs/images/ecran-usage.png" alt="Statistiques, onglet Consommation : dépense des 7 derniers jours, part de chaque fournisseur, coût par mois face aux abonnements">
      <br><b>Statistiques · Consommation</b> · ce que tu as dépensé, chez qui, et combien tu économises face aux abonnements ; chaque appel s'exporte en CSV.
    </td>
  </tr>
  <tr>
    <td width="50%" align="center">
      <img src="docs/images/ecran-dictionary.png" alt="Écran Dictionnaire : suggestions tirées des dictées avec « Tout ajouter », puis une seule liste de noms et d'expressions">
      <br><b>Dictionnaire</b> · tes noms, marques et expressions ; il en apprend aussi tout seul, et te suggère les autres.
    </td>
    <td width="50%" align="center">
      <img src="docs/images/ecran-providers.png" alt="Écran Fournisseurs : une vue d'ensemble, le modèle de la voix et celui de la correction, puis les clés API">
      <br><b>Fournisseurs</b> · ce qui marche et ce qui manque d'un coup d'œil ; chaque modèle se choisit sur une carte, avec son prix.
    </td>
  </tr>
</table>

### Nouveau dans la 0.8

<table>
  <tr>
    <td width="40%" align="center">
      <img src="docs/images/nouveau-modeles.png" alt="Choix du modèle de la voix sur des cartes : xAI et OpenAI, prix par heure de dictée, badges Recommandé et Économique">
      <br><b>Modèles en cartes</b> · chaque modèle avec son prix, sa rapidité et l'état de ta clé.
    </td>
    <td width="25%" align="center">
      <img src="docs/images/nouveau-profil.png" alt="Panneau Personnaliser du Profil : une carte par ligne avec son interrupteur">
      <br><b>Profil à ta façon</b> · masque les cartes inutiles : elles ne sont même plus calculées.
    </td>
    <td width="35%" align="center">
      <img src="docs/images/nouveau-aide.png" alt="Réglages, Aide : Copier le diagnostic à côté de Signaler un problème, et Copier le prompt pour enquêter avec ton agent IA">
      <br><b>Aide en un clic</b> · copie le diagnostic, ou un prompt pour que ton agent IA cherche la cause et prépare un ticket anonyme.
    </td>
  </tr>
</table>

### Une dictée qui écrit comme toi

- **Correction automatique** : ponctuation, majuscules, nombres en chiffres ; hésitations, bégaiements et faux
  départs retirés. Les **autocorrections orales** sont comprises : « mardi, ah non, mercredi » devient « mercredi ».
- **Français, anglais et franglais technique** : langue choisie ou devinée, vocabulaire technique intégré,
  « services functions » réécrit en « serverless functions ».
- **Garde-fou de fidélité** : la correction ne traduit pas tes mots, n'invente ni marque ni nom, ne répond jamais à
  ta place. Sinon, c'est ta transcription qui est collée.
- **Listes et paragraphes** : trois éléments courts deviennent une liste à puces ; « première puce »,
  « nouveau paragraphe » ou « à la ligne » mettent en page à la voix.
- **Dates et heures à ton format** : « le vingt-quatre octobre » devient « 24/10 », « 10/24 » ou « 24 octobre »,
  « à quatorze heures trente » devient « à 14h30 », « à 14 h 30 » ou « à 2:30 PM ». Jamais d'année inventée, et
  « deux heures de route » reste une durée.
- **Montants, pourcentages et unités** : « vingt-cinq euros » devient « 25 € », « quinze pour cent » « 15 % »,
  « cinq kilomètres » « 5 km » ; les grands nombres sont groupés (« 1 500 € ») et les numéros de téléphone
  écrits par paires (« 06 12 34 56 78 »). Années, codes postaux, références et numéros de version ne bougent pas.
- **Ton selon l'app** : « Comme dicté », « Soigné » ou « Détendu », par catégorie (e-mails, messageries, documents,
  notes, code et terminal, navigateur). Le registre change, jamais les mots ni le sens.
- **Réécrire une sélection** : sélectionne un texte et dis « reformule plus poliment », « traduis en anglais » ou
  « rends-le plus court ».
- **Quand tu parles de toi** (Réglages › Mise en forme) : au féminin ou au masculin, Wispad écrit « je suis allée »
  ou « je suis allé ». Seuls les mots qui se rapportent à toi et se prononcent pareil changent ; par défaut, comme
  entendu.

### Rapide et fiable

- **Transcription en direct** pendant que tu parles, et correction préparée à chaque pause : le texte se colle sans
  attendre à la fin.
- **Vérification sur l'enregistrement complet** (réglable) pour fiabiliser les fins de phrase et les mots techniques, avec envoi sans perte en FLAC et évitement automatique quand l'écoute locale du Mac confirme déjà le direct.
- **Relais en cas de panne** : si un fournisseur ne répond pas, la même demande part chez un autre qui a une clé ;
  le spectre passe au vert pendant le relais.
- **Rien n'est perdu** : sans connexion ou en cas d'erreur, l'audio reste dans l'historique pour **Retranscrire** ;
  un collage raté laisse le texte prêt à **Copier**.
- **Une bulle discrète** : les messages apparaissent à l'endroit du spectre, en cartes compactes de Liquid Glass ;
  la bulle se place à la main dans Réglages › Bulle, en noir profond, en verre transparent ou en verre dépoli.
- **Pas de champ sélectionné ?** Wispad écrit dans le champ vide évident de la fenêtre active ; sinon, le texte reste
  prêt à **Coller** ou **Copier** (désactivable dans Réglages › Général).
- **Contexte facultatif** : Wispad peut lire la fenêtre active pour bien écrire les noms d'une conversation
  (désactivé par défaut, jamais enregistré).

### Il apprend de toi

- Tu corriges à la main un nom mal entendu (« Sidance » → « Seedance ») : Wispad te propose de le **garder** dans
  le dictionnaire, d'un simple Oui / Non dans la bulle.
- Il **apprend seul** les noms que la correction répare souvent et ceux que tu écris de plusieurs façons
  (« TestFlight » / « Testflight »), après l'avis d'un juge ; la bulle te le dit, et un clic les retire.
- Ses **suggestions** (mots mal entendus, mal écrits) s'ajoutent une par une ou toutes d'un coup.
- **Signaler une erreur** depuis le détail d'une dictée garde, sur ton Mac, de quoi mesurer les progrès.

### Ton profil

- **Tes chiffres** : mots dictés (en pages ou en romans), temps gagné, séries de jours, ton rythme par heure et par
  jour, tes mots favoris, tes tics de langage et ce que Wispad corrige le plus. Tout est calculé sur ton Mac.
- **À ta façon** : « Personnaliser » masque les cartes dont tu n'as pas besoin ; une carte masquée n'est pas
  calculée, et le Profil s'ouvre tout de suite.
- **Ton cerveau en 3D** (à afficher dans « Personnaliser ») : tes mots reliés quand tu les dis ensemble, à faire
  tourner et zoomer. En option, une IA relit ton historique avec ta clé de correction et le range par **sujets et
  catégories** (Code, Travail, Voyages…), avec un portrait écrit. Coût annoncé avant, rien ne part sans ton clic.

### Clair sur les coûts, simple à dépanner

- **Consommation** : la dépense de la période en une ligne, la part de chaque fournisseur, ce qu'un abonnement
  coûterait à la place, et les **relais de secours** expliqués (combien de dictées sauvées, vers qui, pourquoi).
  Chaque appel se copie, et le tableau s'exporte en CSV, sans jamais rien de dicté.
- **Fournisseurs** : une phrase dit si tout est prêt ou ce qui manque, avec le bouton qui règle ; les réglages
  avancés (relais, vérification, modèle local) restent rangés à part.
- **Aide** : « Copier le diagnostic » en un clic, ou un prompt pour ton agent IA (Codex, Claude Code…) qui cherche
  la cause sur ton Mac et prépare avec toi un ticket GitHub anonymisé.

## Fournisseurs

Wispad n'a pas de serveur : il parle directement aux API, avec **tes clés**. **Tu paies directement chaque
fournisseur**, à l'usage, et l'écran Consommation estime le coût de chaque appel.

| Étape | Qui s'en charge | À savoir |
| :--- | :--- | :--- |
| **Transcription** (ta voix) | **xAI** Grok Voice Transcribe 2.0 *(recommandé)* ou **OpenAI** GPT Live Transcribe | En direct pendant l'écoute ; chez xAI, 0,20 $ de l'heure en direct. |
| **Correction** (le texte) | N'importe quel modèle de texte de tes clés **DeepSeek**, **OpenAI**, **xAI** ou **Anthropic** (Claude), choisi dans Fournisseurs › Modèles (rangés par vitesse, avec leur coût), ou automatique : **DeepSeek** d'abord s'il a une clé, puis **OpenAI**, puis le modèle du fournisseur de voix (**xAI** ou **OpenAI**) | Seul le texte part à la correction, jamais l'audio. |
| **Modèle local** *(facultatif)* | **Ollama**, **LM Studio** ou tout serveur compatible OpenAI sur ton Mac | Gratuit, rien ne quitte ton Mac ; plus lent qu'un modèle en ligne. |
| **Relais** | Au choix dans Fournisseurs › Réglages avancés, pour la voix et pour la correction, ou aucun | Un service en panne est mis de côté, puis repris dès qu'il répond. |

Tes clés peuvent rester **sur ton Mac** ou être **lues sur ton serveur ou dans ton gestionnaire de secrets** (SSH,
1Password, Doppler, Infisical, Bitwarden, curl…), sans rien écrire sur le Mac.

Une seule clé suffit pour commencer (xAI ou OpenAI). Clés facultatives : clé de gestion xAI (solde réel affiché
dans Consommation) et TypeSafe (Jev, premier avis sur les mots appris ; sans elle, le service de correction juge seul).

**Quelle clé prendre ?** Sur 5 144 dictées réelles, le duo xAI (voix, environ 0,30 $ de l'heure) et DeepSeek
(correction, environ 0,11 $ de l'heure) revient à environ 0,41 $ par heure de dictée. Le classement complet, avec
ce qu'est une clé API et où la créer : [yatofix.com/wispad](https://yatofix.com/wispad#keys).

## Confidentialité

- 🚫 **Pas de serveur Wispad** : il n'y en a pas. Ta voix va seulement au fournisseur que tu as choisi.
- 👤 **Pas de compte**, pas d'inscription.
- 📵 **Pas de télémétrie** : ni statistiques d'usage ni journal envoyés. En dehors de tes fournisseurs, Wispad demande
  la dernière version à yatofix.com, qui relaie GitHub et compte les Mac actifs (un par adresse IP et par jour, sans
  identifiant, IP jamais gardée en clair) ; GitHub sert de repli, des notes de version et du téléchargement quand tu
  cliques sur « Mettre à jour ».
- 🧠 **Profil calculé sur ton Mac** : seule l'analyse par sujets, si tu l'allumes et la lances, envoie ton
  historique à ton service de correction, après t'en avoir annoncé le coût.
- 💻 **Historique et audio sur ton Mac**, avec une durée de conservation de l'audio réglable. Les journaux ne
  contiennent jamais ce que tu dictes.
- 🔑 **Clés lisibles par ton seul compte** : `~/Library/Application Support/Wispad/api-keys.json`, ou ton propre
  coffre de secrets.

## Installer

### Télécharger l'app

1. Télécharge [Wispad.dmg](https://github.com/samirmedani/wispad/releases/latest/download/Wispad.dmg) (macOS 14 ou
   plus récent, Mac Intel ou Apple Silicon). L'app est signée et notarisée par Apple.
2. Ouvre le fichier, glisse Wispad dans Applications, puis lance-le.

Ensuite, Wispad se met à jour lui-même : quand une version est publiée, la barre latérale affiche « Mettre à jour ».
Un clic télécharge la nouvelle version, vérifie sa signature, la met à la place de l'ancienne et relance Wispad ;
réglages, clés, historique et dictionnaire restent. Une mise à jour te pose problème ? Réglages › Aide › Mises à jour
› « Revenir à une version précédente » réinstalle l'une des cinq dernières, avec les mêmes vérifications.

Déjà configuré ailleurs ? Réglages › Général › Exporter sur l'ancien Mac, puis Importer sur le nouveau : réglages et
dictionnaire suivent, les clés API s'ajoutent à nouveau. « Copier le prompt » le fait faire par ton agent.

Toutes les versions : [Releases](https://github.com/samirmedani/wispad/releases) ; ce qui change à chacune :
[CHANGELOG.md](CHANGELOG.md).

### Compiler depuis les sources

- macOS 14 ou plus récent.
- Xcode 26 ou plus récent (SDK macOS 26), et [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).
- Une clé API xAI ou OpenAI (DeepSeek en plus pour la correction la moins chère).

#### En trois commandes

```bash
git clone https://github.com/samirmedani/wispad.git && cd wispad
brew install xcodegen
scripts/install.sh    # compile la version Release et l'installe dans /Applications/Wispad.app
```

Au premier lancement, Wispad guide la configuration et vérifie chaque étape : autorisations macOS (micro,
accessibilité, surveillance des entrées), voix au micro, clé API acceptée par le fournisseur, touche fn reçue, puis
une vraie dictée. Rejouable depuis Réglages › Revoir la configuration. Une mise à jour garde réglages, clés,
historique et dictionnaire.

<details>
<summary><b>Signature de l'app</b></summary>

Sans réglage, l'app est signée localement (ad hoc) : elle fonctionne sur ton Mac, mais macOS peut redemander les
autorisations après une nouvelle compilation. Avec un compte Apple Developer, crée `Signing.local.xcconfig`
(ignoré par Git) à la racine :

```
DEVELOPMENT_TEAM = ABCDE12345
CODE_SIGN_IDENTITY = Apple Development
```

</details>

<details>
<summary><b>Clés API et coffre de secrets</b></summary>

Les clés se saisissent dans l'écran Fournisseurs ; elles sont vérifiées chez le fournisseur puis enregistrées dans
`~/Library/Application Support/Wispad/api-keys.json`, lisible par ton seul compte. Tu peux aussi les laisser dans
ton propre coffre de secrets : voir « Clés API » dans [docs/COMPORTEMENT.md](docs/COMPORTEMENT.md).

</details>

### Développer

```bash
scripts/test.sh       # tests locaux, sans micro, réseau, clé ni fenêtre
scripts/build.sh      # build Debug dans build/DerivedData, avec les outils d'aperçu
scripts/install.sh    # version Release dans /Applications/Wispad.app
scripts/check.sh      # tests, traductions et compilation Release
scripts/release.sh    # mainteneur : release GitHub signée et notarisée (voir l'en-tête du script)
```

Le projet Xcode se génère avec `xcodegen generate` ; il n'est pas dans Git. Un build compilé depuis les sources
affiche son retard sur `main` ; seule une release (construite par `scripts/release.sh`) propose les mises à jour.

- `Sources/WispadCore` : logique pure (transcription, correction, garde-fou, historique, coûts).
- `Sources/Wispad` : l'app (dictée, bulle, écrans, clés, traductions).
- [Architecture](docs/ARCHITECTURE.md) : modules, parcours d'une dictée, ajouter un fournisseur, un réglage ou un texte.
- [Comportement](docs/COMPORTEMENT.md) : raccourci, bulle, transcription, correction, relais, apprentissage.

Les tests réseau (`scripts/live-test.sh`, bancs) n'utilisent que des clés de test dédiées, `WISPAD_TEST_XAI_API_KEY`,
`WISPAD_TEST_DEEPSEEK_API_KEY` et `WISPAD_TEST_OPENAI_API_KEY`, lues dans l'environnement (voir
`scripts/test-keys.sh`). Ils coûtent quelques centimes. Les audios du banc franglais se génèrent avec
`scripts/franglais-fixtures.sh` (voix de synthèse de macOS).

Les textes d'interface s'écrivent en français dans le code, puis se traduisent en anglais avec
`scripts/localize.sh` ; `scripts/localize.sh check` doit passer.

## Versions

Wispad est **maintenu activement** : chaque correction part dans une nouvelle version, souvent plusieurs par jour,
et l'app se met à jour en un clic. Ci-dessous, la dernière version avec sa date et son heure de publication, le
rythme des mises à jour et les dernières versions publiées.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/samirmedani/wispad/metrics/releases-dark.svg">
    <img src="https://raw.githubusercontent.com/samirmedani/wispad/metrics/releases-light.svg" alt="Versions de Wispad : dernière version avec sa date et son heure de publication, nombre de versions publiées par jour, et les six dernières versions avec leur accroche" width="100%">
  </picture>
</p>

Le détail de chaque version : [Releases](https://github.com/samirmedani/wispad/releases) et
[CHANGELOG.md](CHANGELOG.md). Graphique mis à jour toutes les heures et à chaque nouvelle version par le workflow
[Métriques](.github/workflows/metrics.yml), depuis l'API de GitHub (heures de Paris).

## Téléchargements

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/samirmedani/wispad/metrics/downloads-dark.svg">
    <img src="https://raw.githubusercontent.com/samirmedani/wispad/metrics/downloads-light.svg" alt="Téléchargements de Wispad : total, évolution dans le temps et détail par version" width="100%">
  </picture>
</p>

Relevé toutes les heures et à chaque nouvelle version par le workflow [Métriques](.github/workflows/metrics.yml),
depuis l'API de GitHub. Une mise à jour faite depuis l'app télécharge aussi le `Wispad.dmg` : elle compte. Les relevés
sont sur la branche [`metrics`](https://github.com/samirmedani/wispad/tree/metrics).

## Contribuer

Les contributions sont bienvenues ! Toute modification passe par une pull request relue par le mainteneur : lis
[CONTRIBUTING.md](CONTRIBUTING.md) et [AGENTS.md](AGENTS.md) avant de commencer. Pour un changement de
comportement ou un nouveau fournisseur, ouvre d'abord une issue. Pour signaler une faille : [SECURITY.md](SECURITY.md).

Wispad te rend service ? Une ⭐ sur GitHub aide d'autres personnes à le trouver.

## Roadmap

Wispad est **uniquement disponible sur macOS** pour le moment. Les versions **Windows, iPhone et iPad** sont en cours
de construction : pour le moment, je ne suis pas satisfait de ce que ça donne, donc elles ne sont pas proposées tant
que le résultat n'est pas propre et au niveau de la version Mac.

Dictée hors connexion, nouvelles langues, commandes vocales… Les pistes à venir sont sur
[yatofix.com/wispad](https://yatofix.com/wispad#roadmap), où chacun peut voter oui ou non. Rien n'y est daté : les
plus demandées passent en premier. Une autre idée ? Ouvre une issue.

## Contributeurs

- [@samirmedani](https://github.com/samirmedani) : mainteneur.
- Claude (Anthropic) : assistant de développement.
- Gemini Neon (Google) : assistant de développement (compteur des Mac actifs côté yatofix.com, maquettes).
- Codex (OpenAI) : assistant de développement (vérification des mises à jour par yatofix.com).

Pour contribuer à ton tour : voir [CONTRIBUTING.md](CONTRIBUTING.md).

## Licence

Code sous licence [MIT](LICENSE). Les logos de xAI, OpenAI, DeepSeek et TypeSafe AI sont des marques de leurs propriétaires,
utilisées pour désigner leurs services ; leurs fichiers SVG viennent de [LobeHub Icons](https://github.com/lobehub/lobe-icons)
(licence MIT).

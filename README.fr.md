<p align="center">
  <a href="https://yatofix.com/wispad"><img src="docs/images/banner-fr.webp" alt="Wispad. Parle. C'est écrit. La dictée vocale pour Mac, gratuite et open source." width="100%"></a>
</p>

<p align="center">
  <a href="https://github.com/samirmedani/wispad/releases/latest/download/Wispad.dmg"><img src="https://img.shields.io/badge/T%C3%A9l%C3%A9charger%20pour%20Mac-f0381b?style=for-the-badge&logo=apple&logoColor=white" alt="Télécharger pour Mac"></a>
</p>

<p align="center">
  <a href="https://github.com/samirmedani/wispad/releases"><img src="https://img.shields.io/github/v/release/samirmedani/wispad?label=version&color=141211" alt="Version"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-141211" alt="macOS 14 ou plus récent">
  <a href="LICENSE"><img src="https://img.shields.io/badge/licence-MIT-141211" alt="Licence MIT"></a>
  <a href="https://github.com/samirmedani/wispad/actions/workflows/ci.yml"><img src="https://img.shields.io/github/actions/workflow/status/samirmedani/wispad/ci.yml?branch=main&label=v%C3%A9rifications" alt="Vérifications"></a>
  <a href="https://github.com/samirmedani/wispad/releases"><img src="https://img.shields.io/github/downloads/samirmedani/wispad/total?label=t%C3%A9l%C3%A9chargements&color=141211" alt="Téléchargements"></a>
</p>

<p align="center">
  <a href="https://yatofix.com/wispad">Site</a> · <a href="CHANGELOG.md">Nouveautés</a> · <a href="CONTRIBUTING.fr.md">Contribuer</a> · <a href="README.md">English</a>
</p>

Maintiens une touche, parle, relâche : ton texte s'écrit là où est ton curseur, ponctué et mis au propre. Dans toutes les
apps du Mac. Le modèle qui t'écoute tourne sur ton Mac : ni compte, ni clé API, ni abonnement, et ta voix reste chez toi.

> **Dit :** Euh, on se voit mardi, non, jeudi à quatorze heures trente.<br>
> **Écrit :** On se voit jeudi à 14h30.

## Installer

[Télécharge Wispad.dmg](https://github.com/samirmedani/wispad/releases/latest/download/Wispad.dmg), ouvre-le et glisse
Wispad dans Applications. Ou, avec [Homebrew](https://brew.sh/fr/) :

```sh
brew tap samirmedani/wispad https://github.com/samirmedani/wispad
brew install --cask samirmedani/wispad/wispad
```

L'app est signée et notarisée par Apple, et se met à jour en un clic. L'accueil règle le micro, te fait essayer, puis
demande à macOS le droit d'écrire dans tes autres apps. macOS présente cette étape de façon inquiétante :
[voici ce qu'elle veut dire](https://yatofix.com/wispad/installer).

Il faut macOS 14 ou plus récent. Dicter sans connexion demande un Mac à puce Apple ; sur un Mac Intel, Wispad passe par un
service en ligne, avec ta clé.

## S'en servir

| Touche | Effet |
| :--- | :--- |
| <kbd>fn</kbd> maintenue | Wispad écoute tant que tu tiens, et écrit quand tu relâches. |
| <kbd>fn</kbd> <kbd>fn</kbd> | Mains libres. Un appui de plus termine. |
| <kbd>⇧</kbd> pendant que tu parles | Termine, écrit, puis appuie sur Entrée pour toi. |
| <kbd>esc</kbd> | Annule. Rien n'est écrit. |

Un appui simple ne fait rien, exprès. La touche se change dans Réglages › Dictée.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/journal-fr-dark.webp">
    <img src="docs/images/journal-fr-light.webp" alt="Le journal de Wispad : les dictées du jour, avec l'heure et l'app où chacune a été écrite" width="820">
  </picture>
</p>

## Ce que fait Wispad

- **Il met au propre.** Les « euh » partent, les reprises à voix haute sont appliquées, les dates, les heures, les montants
  et les unités s'écrivent comme il faut. Tout cela sur ton Mac.
- **Il montre ce qu'il change.** Chaque dictée garde sa voix et sa version mot pour mot : tu vois ce qui a été retiré.
- **Il ne perd rien.** Un texte impossible à coller attend dans le journal. En cas d'échec, la voix est là pour recommencer.
- **Il apprend tes mots.** Corrige un nom une fois, Wispad te propose de le retenir.
- **Il parle 14 langues.** Français, anglais, allemand, espagnol, italien, portugais, néerlandais, polonais, grec, arabe,
  chinois, japonais, coréen et vietnamien.
- **Il t'entend dans le bruit,** et quand tu parles tout bas.
- **Il se synchronise si tu veux,** par ton iCloud, ton stockage S3 ou WebDAV, chiffré avec une clé que tu es seul à avoir.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/statistics-fr-dark.webp">
    <img src="docs/images/statistics-fr-light.webp" alt="Les statistiques de Wispad : mots dictés en trente jours, vitesse et apps" width="400">
  </picture>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/engines-fr-dark.webp">
    <img src="docs/images/engines-fr-light.webp" alt="Les réglages Moteurs : la voix sur ce Mac, ou en ligne avec ta clé" width="400">
  </picture>
</p>

## Sur ton Mac, ou avec ta clé

| | Sur ce Mac | En ligne |
| :--- | :--- | :--- |
| **Voix** | Rapide (335 Mo) ou précise (1,4 Go). Le choix d'origine. | xAI ou OpenAI |
| **Relecture par IA**, facultative | Ollama ou LM Studio | DeepSeek, OpenAI, xAI ou Anthropic |
| **Prix** | Gratuit | Tu paies directement le fournisseur. Wispad ne prend rien. |

La relecture ajoute ce que des règles ne savent pas faire : découper une longue dictée en paragraphes, mettre une
énumération en liste, ou réécrire un texte sélectionné quand tu dis « rends-le plus court ». Seul le texte lui est envoyé,
jamais ta voix.

## Ce qu'il entend

Mots faux sur 100, en français, sur 120 enregistrements publics de personnes qui lisent à voix haute :

| | Au calme | Pièce bruyante | Vrai vacarme |
| :--- | ---: | ---: | ---: |
| Wispad, précis | 2,6 | 2,8 | 3,5 |
| Wispad, rapide | 4,4 | 5,0 | 8,5 |

Une vraie dictée est moins nette qu'une lecture : compte un peu plus. Les autres langues, la méthode et ses limites sont dans
[docs/BANC-VOIX.md](docs/BANC-VOIX.md) ; `scripts/voice-bench.py` refait la mesure sur ton Mac.

## Confidentialité

Aucun serveur Wispad ne reçoit ta voix ni ton texte. D'origine, ni l'une ni l'autre ne quittent ton Mac. Tes dictées sont
dans un fichier que seul ton compte peut lire, et les journaux ne contiennent jamais ce que tu dis.

Wispad se connecte pour télécharger le modèle de voix, une fois, et pour chercher les mises à jour. Il donne aussi sa version
à yatofix.com une fois par jour, pour compter les Mac actifs : un interrupteur coupe cet envoi, dans Réglages ›
Confidentialité. [Ce qui sort de ton Mac, ligne par ligne](https://yatofix.com/wispad/confidentialite).

## Le compiler toi-même

Il faut Xcode 26 ou plus récent, sans compte Apple Developer.

```sh
brew install xcodegen
git clone https://github.com/samirmedani/wispad.git && cd wispad
scripts/install.sh
```

[CONTRIBUTING.fr.md](CONTRIBUTING.fr.md) explique les tests et la relecture des changements,
[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) l'organisation du code, [docs/COMPORTEMENT.md](docs/COMPORTEMENT.md) chaque
règle de l'app. Une faille ? [Signale-la en privé](SECURITY.md).

Wispad n'existe que sur Mac pour l'instant. La suite [se vote](https://yatofix.com/wispad#roadmap).

## Versions et téléchargements

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/samirmedani/wispad/metrics/downloads-dark.svg">
    <img src="https://raw.githubusercontent.com/samirmedani/wispad/metrics/downloads-light.svg" alt="Téléchargements de Wispad : total, évolution et détail par version" width="100%">
  </picture>
</p>

## Licence

[MIT](LICENSE). La reconnaissance vocale est [Cohere Transcribe](https://huggingface.co/CohereLabs) (Apache 2.0), que fait
tourner transcribe.cpp (MIT). Chaque projet inclus et sa licence : [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md).

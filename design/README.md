# Identité de Wispad

**Le souffle devient trait.** Le symbole est un seul trait : la voix entre par la gauche, fine comme un souffle, enfle,
puis se redresse en curseur de texte. C'est aussi ce que fait l'app, et ce que dessine la bulle pendant une dictée.

## Couleurs

Une règle : **la couleur, c'est la voix ; le texte reste en noir et blanc.** Le vermillon dit que Wispad écoute, ou montre
l'action principale. Il ne sert jamais de décor.

| Nom | Valeur | Emploi |
| --- | --- | --- |
| Vermillon | `#F0381B` | Le trait, l'icône claire |
| Vermillon de nuit | `#FF4A28` | Le trait sur fond sombre |
| Encre | `#141211` | La bulle, le texte, l'icône sombre |
| Papier | `#F5F6F4` | Fond clair |

Dans l'app, [Palette.swift](../Sources/Wispad/Interface/Brand/Palette.swift) porte des nuances proches, réglées pour l'écran
et pour les apparences claire et sombre. L'orange y est réservé à ce qui demande l'attention : micro coupé, service de secours.

## Typographie

- **Logotype** : « wispad » en Archivo. La graisse et la largeur croissent de lettre en lettre, comme le trait.
- **App** : San Francisco. Large et gras pour les titres et les grands nombres, normal pour le texte dicté.

## Fichiers

| Fichier | Contenu |
| --- | --- |
| `symbole.svg`, `symbole-encre.svg` | Le trait seul, vermillon ou encre |
| `logotype.svg` | Le nom seul |
| `signature.svg`, `signature-papier.svg`, `signature-nuit.svg` | Trait et nom, selon le fond |
| `marque.py` | Le programme qui dessine tout |

Ces SVG sont produits par `marque.py` : ne pas les retoucher à la main.

## Régénérer

```sh
python3 design/marque.py <chemin de Archivo[wdth,wght].ttf>
```

Il faut `fonttools`, et `brotli` pour une police `.woff2`. La police [Archivo](https://fonts.google.com/specimen/Archivo)
(licence OFL) n'est pas dans le dépôt. Le programme écrit aussi :

- `Sources/Wispad/AppIcon.icon`, l'icône de l'app (claire, sombre, teintée) ;
- `Sources/Wispad/Assets.xcassets/AccentColor.colorset`, la couleur des contrôles de macOS.

Deux choses restent à faire à la main si le trait change :

- recopier ses points dans [WispSymbol.swift](../Sources/Wispad/Interface/Brand/WispSymbol.swift) (`WispSpine`) ;
- refaire `docs/images/icon.png` depuis l'app compilée, avec la commande donnée en tête de `marque.py`.

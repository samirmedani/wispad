# Banc de la voix

Ce que Wispad entend mal, et combien de temps il fait attendre. Mesures du 22 décembre 2026, sur un MacBook Pro M1 Pro, avec
les deux modèles qui tournent sur le Mac.

```sh
scripts/voice-bench.py                             # 60 dictées en français, à la vitesse de la parole
scripts/voice-bench.py --files --clips 120         # 120 enregistrements, sans attendre la parole
scripts/voice-bench.py --files --noise 10          # dans le bruit, 10 dB sous la voix
scripts/voice-bench.py --files --softer 25         # une voix 25 dB plus basse
scripts/voice-bench.py --files --language de,es    # d'autres langues
```

Ajoute `--model cohere-2-nano` pour le modèle rapide. Rien ne s'affiche, rien n'est envoyé, aucun son ne sort. Le banc
télécharge ses enregistrements dans `build/voice-bench`.

## Méthode

- **Les phrases** viennent de [FLEURS](https://huggingface.co/datasets/google/fleurs) (Google, CC BY 4.0) : des personnes qui
  lisent à voix haute, avec le texte exact. Les phrases qui contiennent un chiffre sont écartées, car « vingt » et « 20 » sont
  justes tous les deux.
- **Le trajet est celui d'une dictée** : l'enregistrement entre à la place du micro, traverse toute l'app et sort au collage,
  sans relecture par IA.
- **Un mot faux** est un mot remplacé, oublié ou ajouté, sans compter la ponctuation ni les majuscules. En chinois et en
  japonais, on compte les caractères.
- **Le bruit** est ajouté à l'enregistrement : 20 dB sous la voix pour une pièce bruyante, 10 dB pour un vrai vacarme.

## Résultats en français

Mots faux sur 100, sur 120 enregistrements.

| | Au calme | Bruit à 20 dB | Bruit à 10 dB |
| :--- | ---: | ---: | ---: |
| Précis (`cohere-2`) | 2,6 | 2,8 | 3,5 |
| Rapide (`cohere-2-nano`) | 4,4 | 5,0 | 8,5 |

Une phrase entière sort sans une seule faute 64 fois sur 100 avec le modèle précis, 43 fois sur 100 avec le rapide.

Une voix 25 dB plus basse, sur 60 enregistrements : 2,7 pour le précis (2,7 à voix normale), 5,3 pour le rapide (3,6 à voix
normale).

## L'attente

De la touche relâchée au texte collé, sur 30 dictées jouées à la vitesse de la parole. Le Mac compilait et faisait tourner
des simulateurs en même temps : au repos, compte moins.

| | Une fois sur deux | Neuf fois sur dix |
| :--- | ---: | ---: |
| Précis | 0,49 s | 0,98 s |
| Rapide | 0,21 s | 0,76 s |

## Les autres langues

40 enregistrements par langue, au calme. Avec si peu de phrases, un écart d'un point ne veut rien dire.

| Langue | Précis | Rapide |
| :--- | ---: | ---: |
| Italien | 0,7 | 1,3 |
| Espagnol | 1,3 | 2,3 |
| Arabe | 1,9 | 3,0 |
| Portugais | 2,0 | 3,4 |
| Vietnamien | 2,4 | 4,1 |
| Anglais | 2,6 | 3,5 |
| Polonais | 2,7 | 6,5 |
| Japonais (caractères) | 2,9 | 5,1 |
| Allemand | 3,1 | 4,1 |
| Grec | 3,3 | 6,2 |
| Néerlandais | 4,6 | 6,3 |
| Chinois (caractères) | 8,0 | 9,8 |
| Coréen | 9,0 | 11,0 |

## Face à un service en ligne

xAI, Grok Voice Transcribe 2.0, sur les mêmes phrases en français : 5,5 au calme, 12,6 à 20 dB, 20,3 à 10 dB.

À lire avec prudence. Ces enregistrements ont été envoyés directement au service, sans passer par l'app, et coupés au ras du
premier et du dernier mot. Dans le bruit, le service en souffre plus que les modèles du Mac, qui reçoivent ici tout le son.

## Limites

- **Lire n'est pas dicter.** Une dictée hésite, se reprend, cite des noms propres : compte plus d'erreurs que dans ces tableaux.
- **Le micro n'est pas mesuré** : ni la distance, ni l'écho d'une pièce.
- **L'attente dépend de ce que fait le Mac.** Compare deux mesures seulement si elles ont été prises au repos.

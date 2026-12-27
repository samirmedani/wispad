# Comportement

Ce que Wispad fait, règle par règle. Le code fait foi : une règle change ici dans le même commit que dans le code.
Pour savoir où vit chaque règle, lire [ARCHITECTURE.md](ARCHITECTURE.md).

Sommaire : [Raccourci](#raccourci) · [Dictée](#dictée) · [Bulle](#bulle) · [Voix](#voix) · [Relecture](#relecture) ·
[Mise en forme](#mise-en-forme) · [Collage](#collage) · [Pannes](#pannes) · [Dictionnaire](#dictionnaire) ·
[Fenêtre et réglages](#fenêtre-et-réglages) · [Accueil](#accueil) · [Autorisations](#autorisations) ·
[Clés API](#clés-api) · [Données](#données) · [Synchro](#synchro) · [Mises à jour](#mises-à-jour)

## Raccourci

### Gestes

- La touche d'origine est fn.
- Maintenir la touche dicte ; la relâcher termine. L'écoute commence après 170 ms de maintien.
- Un double appui (280 ms entre les deux) passe en mains libres ; un nouvel appui termine.
- **Un appui simple ne fait rien** : ni micro, ni bulle, ni dictée.
- Un clic ou une autre touche pendant le geste montre que la touche servait à autre chose : aucune dictée.
- Avec un modificateur seul (⌥, ⌘ ou ⌃ de droite), les combinaisons ordinaires restent à l'app ouverte.
- Les touches d'une combinaison peuvent être appuyées à 1 seconde d'écart.
- La touche d'un raccourci personnalisé n'arrive jamais à l'app ouverte, relâchement compris.
- Échap annule la dictée. Il n'est retenu que pendant l'écoute. Pendant la transcription, il annule aussi mais l'app le reçoit.

### Maj pour envoyer

- Maj pendant une dictée tenue l'arrête et envoie le message. En mains libres, c'est Maj avec le raccourci.
- Entrée part seulement si le collage est confirmé, dans le même champ, sans frappe entre-temps.
- Wispad attend que Maj soit relâchée, 1 seconde au plus : Maj+Entrée ferait un retour à la ligne.
- Rien n'est envoyé après la réécriture d'une sélection, ni dans un champ seulement deviné.

### Choisir une touche

- Acceptées : un modificateur de droite, fn, une touche de fonction seule (F1 à F20), fn avec une touche, une combinaison.
- Refusées, avec la raison affichée : Échap, une lettre seule, ⌘ avec une seule touche, un raccourci réservé ou pris par
  macOS, le même raccourci que coller ou dicter. fn est réservée à la dictée : le raccourci pour recoller ne la prend pas.
- « Revenir à » remet le raccourci d'origine.
- Le volet prévient si macOS se sert déjà de fn, ou si une app garde le clavier pour elle (saisie sécurisée).

### Recoller la dernière dictée

- ⌃⌥V colle la dernière dictée qui n'a pas pu s'écrire depuis 30 minutes, sinon la dernière tout court.
- Une dictée annulée ou vide n'est jamais recollée.
- La bulle répond « Collé » ou « Aucune dictée à coller ».

### Sans accès aux autres apps

- Sans cette autorisation, macOS ne transmet pas la touche habituelle : ⌃⌥D commence et termine une dictée.
- C'est ⌃⇧D si VoiceOver est allumé ou si ⌃⌥D est déjà pris.
- Échap et le raccourci pour recoller marchent aussi. Le texte est copié, puis se colle avec ⌘V.

### Fiabilité

- L'écoute du clavier est vérifiée toutes les 3 secondes et remise en route si macOS l'a coupée.
- Elle n'est jamais réinstallée sans autorisation.
- Si la touche n'arrive plus en pleine dictée, celle-ci s'arrête et son texte est gardé.

## Dictée

### Début

- Une dictée de moins de 0,3 seconde est ignorée.
- Le son de début est joué au premier son vraiment reçu du micro, pas à l'appui.
- Si le réglage est actif, le son du Mac se coupe 0,25 seconde après. Il revient dès que le micro est fermé.
- Le son du Mac n'est coupé que sur les haut-parleurs ; la musique au casque continue.

### Micro

- Wispad ouvre le micro choisi ; s'il ne répond pas, il essaie les autres.
- Un micro a 5 secondes pour démarrer et 1,5 seconde pour envoyer un premier son. Il est redémarré une fois.
- Si le mélange des voies est muet, la plus forte est gardée.
- Une voix très basse est entendue : les seuils suivent la voix et le bruit de la pièce, jamais un niveau fixe.
- Le micro reste ouvert jusqu'à 0,6 seconde après l'arrêt, tant qu'il n'a pas entendu 0,15 seconde de silence : la fin
  du dernier mot n'est pas coupée.
- Des zéros pendant 1,5 seconde affichent « Micro coupé ». Des zéros du début à la fin sont annoncés comme un micro coupé,
  pas comme une absence de parole.
- Si le service audio de macOS est bloqué, Wispad le dit et se relance en arrière-plan, une fois par quart d'heure au plus.
- Un micro perdu ou une autorisation retirée arrête la dictée, dit pourquoi, et garde ce qui a été dit.

### Fin

- Plusieurs dictées peuvent se terminer en même temps ; elles se collent toujours dans l'ordre où elles ont été dites.
- Après l'arrêt, le texte du flux en ligne est attendu 1,5 seconde, puis l'enregistrement complet prend la suite.
- « Aucune parole détectée. » ne s'affiche que si le micro marchait et qu'aucune écoute n'a trouvé de mot.
- Si le texte est collé mais pas rangé dans l'historique, la bulle le dit.

### Dictée annulée ou interrompue

- Une dictée annulée est gardée 5 minutes, une seule à la fois : « Reprendre la dictée annulée » dans le menu.
- Une dictée coupée par une fermeture de l'app est retrouvée au lancement suivant, pendant 24 heures.
- Elle va dans l'historique ; elle n'est jamais collée toute seule.

## Bulle

### Aspect

- Une laque noire opaque, 38 points de haut, avec un seul trait qui suit la voix.
- La voix entre par la gauche et court vers le curseur : un son grave fait une vague ample, un « s » une vague serrée,
  le silence une ligne droite.
- L'échelle du trait suit la voix de la personne et le bruit de la pièce : une voix très basse le fait bouger aussi.
- Il est vermillon à l'écoute, orange quand un service de secours travaille.
- En mains libres, la bulle s'élargit : annuler, trait, temps, terminer.
- « Réduire les animations » de macOS est respecté.
- La bulle ne prend jamais le premier plan ni le clavier.
- Elle suit d'une app en plein écran à l'autre, même en pleine dictée. Si macOS la laisse sur un autre bureau, Wispad la
  recrée, puis réessaie tant qu'elle n'est pas visible.

### Messages

- Un message tient sur deux lignes, trois avec des boutons. Il s'efface seul, entre 1,5 et 12 secondes selon son importance.
- Le survol arrête le décompte. Un pointeur déjà posé là et immobile ne compte pas.
- Un mot appris propose seulement « Retirer ». Une mise à jour propose « Voir » et « Plus tard ».
- Une dictée qui commence remplace le message affiché.
- « Copié. ⌘V pour coller » apparaît quand Wispad ne peut pas écrire lui-même.

### Carte « Ton texte est prêt »

- Elle s'affiche quand aucun champ ne peut recevoir le texte, avec « Copier » et « Coller ici ».
- Si un champ est sélectionné pendant qu'elle est là, le texte s'y écrit.
- Elle reste 12 secondes. Le texte est de toute façon dans l'historique.

### Place et taille

- Le volet Bulle montre une maquette : la bulle s'y glisse, un double clic la remet en place.
- Cinq places prêtes, taille de 80 à 160 %.
- Sauf choix contraire, un message ne couvre pas le champ où la personne écrit.
- La bulle peut être cachée : l'icône de la barre montre l'écoute, et les messages s'affichent toujours.

## Voix

### Sur ce Mac

- C'est le choix d'une nouvelle installation. Wispad demande une puce Apple : un Mac Intel garde la 1.0.1.
- **Dans ce mode, la voix ne part jamais en ligne**, même en cas d'échec : ni secours, ni contrôle, ni seconde écoute
  en ligne.
- Le secours de la voix, facultatif, n'appartient qu'au mode en ligne. Le changer ne fait jamais sortir une voix de ce mode.
- Deux modèles : Rapide (335 Mo, 4,4 % de mots faux) et Précis (1,4 Go, 2,6 %), mesurés sur des enregistrements publics
  en français.
- Précis est conseillé à partir de 16 Go de mémoire, s'il reste 10 Go libres sur le disque après lui.
- À la première installation, Rapide arrive d'abord pour dicter tout de suite, puis Précis s'il est conseillé.
- Un ancien modèle n'est effacé qu'après une vraie transcription réussie du nouveau.
- Le modèle s'ouvre à l'appui du raccourci et se referme après 90 secondes sans dictée, ou si la mémoire manque.
- Un échec garde l'enregistrement et propose « Retranscrire ».

### Adapter Wispad à une voix

- Facultatif : Réglages › Moteurs, et un lien à la fin de l'accueil. Seulement quand la voix reste sur ce Mac, en français ou
  en anglais.
- La personne lit trois petits textes, plus un avec ses propres mots (six au plus, repris du dictionnaire). Chacun peut être passé.
- Wispad compare ce qu'il a écrit au texte attendu, sans IA ni réseau. L'enregistrement est effacé aussitôt.
- Les phrases où un mot est raté se relisent une fois. Un mot raté deux fois devient une correction ; une seule fois, rien.
- Seul un mot qui n'existe ni en français ni en anglais se corrige (« versel » → « Vercel »). « danger » entendu pour « banger »
  est signalé, jamais remplacé.
- Rien ne change avant « Garder ». Chaque correction s'oublie d'un clic, et reste sur ce Mac : ni export, ni synchro.
- Une correction s'applique à toutes les dictées, avant la relecture. Elle ne touche ni adresse, ni chemin, ni nom de fichier.

### Téléchargement du modèle

- Il reprend là où il s'était arrêté, même après une fermeture de l'app.
- La taille et l'empreinte du fichier sont vérifiées avant usage. Un fichier abîmé est effacé et repris.
- Hugging Face d'abord, puis une copie sur GitHub si la première source refuse.
- Un téléchargement automatique attend la fin d'un réseau limité (partage de connexion, données réduites).
- « Télécharger quand même » et « Réessayer » acceptent ce réseau. Le premier modèle, sans lequel rien ne marche, aussi.
- Après un échec : nouvel essai à 30 secondes, 1, 3 puis 10 minutes, et dès le retour du réseau.
- Il faut 1 Go libre en plus du modèle.
- Les modèles sont exclus de Time Machine.
- Une dictée faite avant l'arrivée du modèle n'est pas envoyée en ligne : la bulle dit « La voix s'installe » avec
  l'avancement.

### Préparation graphique

- La première ouverture d'un modèle prépare la carte graphique et prend du temps : elle est faite à l'avance.
- Elle a lieu après le téléchargement, puis une fois après chaque mise à jour de macOS ou du moteur.
- Elle n'a jamais lieu pendant une dictée.

### Longues dictées sur ce Mac

- La parole est transcrite pendant qu'elle est dite, par fenêtres coupées dans les silences.
- Une fenêtre ne dépasse pas 26 secondes ; à défaut de pause, la coupe se fait au plus grand silence.
- Une phrase terminée est figée quand trois mots la suivent. Elle ne change plus ensuite.

### En ligne

- Services : xAI et OpenAI, avec la clé de la personne.
- L'audio part en direct. Si le flux est muet ou incomplet, l'enregistrement complet est envoyé à la fin.
- « Réécouter à la fin » envoie l'enregistrement complet à chaque dictée. Il n'est pas envoyé si l'écoute locale d'Apple (macOS 26 et plus) confirme le flux.
- Entre deux écoutes, un vote remplace au plus trois mots de suite. Hors français et anglais, l'enregistrement l'emporte.
- Une écoute sans aucun mot ne remplace jamais une écoute qui en a.
- Au-delà de 25 Mo (environ 13 minutes), l'enregistrement est coupé dans des pauses, envoyé en morceaux, puis réuni.
- Si l'envoi compressé en FLAC est refusé, le même son part en WAV.
- Ordre de repli : enregistrement chez le même service, voix de secours, texte du flux, écoute d'Apple, puis audio gardé.
- La voix de secours est un autre service, ce Mac, ou aucune. Ce Mac sert aussi quand il n'y a pas de connexion.

### Passer du réglage en ligne à ce Mac

- Une installation d'avant la 1.0 garde la voix en ligne. Wispad propose ce Mac une seule fois.
- Accepté, les dictées continuent en ligne jusqu'à ce que le modèle ait vraiment marché.
- La bulle annonce ensuite que la voix reste sur ce Mac.
- Revenir en ligne garde le modèle, avec un bouton pour le supprimer. S'il n'y avait aucun secours, ce Mac le devient.

### Langues

- Quatorze : français, anglais, allemand, espagnol, italien, portugais, néerlandais, polonais, grec, arabe, chinois,
  japonais, coréen, vietnamien. Et « Automatique ».
- Une nouvelle installation prend la première langue du Mac si Wispad la connaît, sinon l'anglais.
- Un ancien bloc de réglages sans langue reste en français.
- En automatique, un extrait de moins de 4 secondes est écouté dans la langue de la personne : elle se devine mal.
- Français et anglais ont leur grammaire, leurs nombres et leurs dates.
- Les douze autres suivent un chemin neutre : rien de français ni d'anglais n'y est appliqué.

## Relecture

La relecture met au propre un texte déjà transcrit. Seul du texte est envoyé, jamais la voix.

### Services

- Elle peut être coupée : le texte est alors fini sur ce Mac, sans modèle.
- « Automatique » prend DeepSeek s'il a une clé, sinon le modèle du service de voix, sinon le premier service avec une clé.
- Services : DeepSeek, OpenAI, xAI, Anthropic, OpenRouter, Groq, ou un modèle de ce Mac (Ollama, LM Studio, autre adresse).
- Deux services au plus sont essayés : 2,5 secondes chacun, 4 pour un service seul, 15 pour un modèle de ce Mac.
- Une seconde s'ajoute par tranche de 800 caractères.
- Un service qui n'a rien répondu après 1,35 seconde laisse la place au suivant.
- Une réponse incomplète n'est jamais collée.
- Groq a une offre gratuite comptée par jour : une seule relecture par dictée.
- OpenRouter reçoit la consigne d'écarter les hébergeurs qui gardent les textes.

### Préparation pendant la dictée

- La relecture commence pendant les pauses, pour que le texte soit prêt à l'arrêt.
- Une réponse préparée ne sert que si le texte final a les mêmes mots, les mêmes questions et la même fin.
- Une longue dictée est relue phrase par phrase dès 25 mots.
- Cinq mots au plus, déjà propres (« Merci beaucoup. ») : ce Mac finit le texte seul, sans attendre le service. Un nombre, une
  hésitation, un mot inconnu, une tournure à reprendre ou le ton Soigné font relire comme d'habitude.
- Un effacement, une liste, un changement de langue ou un refus du garde-fou fait relire le texte entier en une fois.

### Ce que le service voit

- La dictée, la langue, le nom de l'app, 100 mots du dictionnaire au plus ([lesquels](#mots)).
- 500 caractères avant le curseur au plus.
- Les 5 dernières dictées faites dans la même app depuis moins de 30 minutes, 1 500 caractères au plus.
- Le texte visible de la fenêtre, 2 000 caractères au plus, seulement si « Lire la conversation autour » est actif.
  Ce réglage est coupé pour une nouvelle installation.
- Ce contexte n'est jamais enregistré ni écrit dans un journal. Wispad ne se lit jamais lui-même.

### Garde-fou de fidélité

En français et en anglais, chaque réponse est comparée à ce qui a été entendu.

- Un texte trop long, qui répond à la dictée, la perd ou copie le contexte est refusé en entier.
- Un mot traduit reprend la langue dans laquelle il a été dit.
- Un mot utile supprimé est remis (« pas », « vraiment », « si »).
- Un nombre changé reprend la valeur dite. Un « % » perdu revient.
- Une négation ajoutée est retirée.
- Un mot remplacé n'est accepté que s'il se prononce pareil, vient d'une autre écoute, ou ressemble à un mot du dictionnaire
  ou du vocabulaire technique.
- Un mot du dictionnaire ne prend jamais la place d'un mot dit qui ne lui ressemble pas : « FreeJS » ne devient pas
  « Firecrawl », « update » ne devient pas « MAJ ».
- Deux noms qui partagent un mot restent deux noms : « Open Code » et « OpenBot » ne deviennent pas « OpenCodex », avec ou sans
  relecture. Seul le reste du nom se compare, et une mauvaise écoute (« open kodex ») se corrige toujours.
- Un changement de personne ou un contraire est refusé.
- Une marque, une référence ou une année que personne n'a dite est retirée.
- Une dictée de trois mots ou moins n'accepte aucun mot qui ne ressemble pas à ce qui a été dit.
- Au-delà d'un tiers du texte à réparer, la transcription est collée à la place.
- Une reprise orale est respectée : « mardi, non, mercredi » donne « mercredi ».
- Une question suivie de la même phrase affirmée garde les deux : « On ferme ? On ferme. »
- Un petit mot remis (« je », « le ») se place après la virgule, contre le mot qu'il annonce.
- « Il y a » écrit « y a » par la relecture est accepté : le ton remet le « il », sauf en Détendu.
- Un texte vide n'est jamais collé.

### Garde-fou des douze autres langues

- La réponse est acceptée ou refusée en bloc, sans réparation. Refusée, la transcription est collée.
- Elle est refusée si elle allonge, perd ou copie du texte, change un nombre ou retourne une négation.
- Elle l'est aussi si elle remplace un mot par un autre sans ressemblance, ou passe du chinois simplifié au traditionnel.
- Le chinois et le japonais sont comparés signe par signe.
- La consigne envoyée est courte, en anglais, sans exemple. Elle demande de laisser nombres et dates tels quels.

### Finitions sans modèle

- Relecture coupée dans Réglages : les mots dits restent. Seuls partent les « euh » ; la ponctuation et le code dictés, les
  adresses épelées, les nombres, les dates et les paragraphes prennent leur forme, et un mot du dictionnaire dit lettre pour lettre
  prend la sienne. Ni « ne » ni « il » ajouté, ni reprise ou répétition retirée, ni mot remplacé par un autre qui sonne
  pareil, ni liste devinée, quel que soit le ton.
- Relecture active, sans clé ou en panne : toutes les finitions passent. Les repasser sur un texte fini ne change rien.
- Relecture voulue mais sans réponse, ou sans clé : hésitations et répétitions retirées, adresses épelées réunies, ponctuation dictée, reprises, mots du
  dictionnaire, dates, nombres, listes évidentes.
- Sans relecture, un mot familier mal entendu d'une voyelle est rétabli (« géga » → « giga »), s'il n'existe ni en français ni
  en anglais. Un nom, une adresse ou un mot du dictionnaire ne change pas.
- Après une relecture, seuls les formats, la grammaire et les redites sont repris.
- Au ton Détendu, un « il » ou un « ne » ajouté par la relecture repart : « y a », « faut », « je vais pas », « c'est pas »
  restent comme ils ont été entendus.
- Signes dits par leur nom : « emoji cœur », « hashtag dictée », « arobase nom », « et cetera », « trait d'union », crochets et
  accolades. Avec un article (« un emoji cœur »), la phrase en parle et les mots restent.
- « Deux ou trois » reste en lettres devant un mot courant, si les petits nombres s'écrivent en lettres.
- Quatre mots ou plus redits aussitôt, d'un trait ou après « et », ne s'écrivent qu'une fois. Une redite après un point, ou
  qui contient un nombre, reste.
- Un début de phrase repris après une virgule ne s'écrit qu'une fois s'il attendait sa suite : « on devrait, on devrait
  partir » donne « on devrait partir ». « Si c'est demain, c'est demain » et « je veux, je veux pas » restent.
- Un « euh » écrit « E. » ou « , eux, » s'en va, avec la virgule qu'il laisse devant « que ». Une initiale (« E. Martin ») et un
  vrai « eux » restent.
- « Deux points » entre deux pauses, ou après « objet », « titre », « suivants »…, s'écrit « : ». Un score ou un compte reste.
- Un mot de ponctuation dont la phrase parle reste un mot : « le point important », « deux points d'eau », « une virgule en
  trop ». « À la ligne, tiret, … » ouvre une ligne de liste.
- Code dit à voix haute : « user underscore id », « tiret tiret force », « git commit tiret m », « feature slash login »,
  « dièse FF00AA », « localhost deux points 3000 », « slash etc slash hosts », « point env ». Il faut un mot de code ou de
  chemin à côté : « jour slash nuit » et « un tiret bas » restent.
- Sujet oublié : « demain y a pas école », « parce que y a », « ce soir faut partir » reçoivent « il » (« parce qu'il y a »). Pas
  quand quelqu'un a le verbe (« Paul y a pas pensé »).
- « Plus rien », « plus personne », « plus jamais », « il reste plus que » reçoivent leur « ne ». Pas un « jamais » de comparaison (« le
  meilleur que j'ai jamais vu »), ni une réponse citée (« il me dit pas de problème »), ni une annonce (« cherche personne de
  confiance »).
- Un mot dit deux fois par hésitation ne s'écrit qu'une fois. Dit trois fois, il insiste et reste (« merci merci merci »).
- Un point tombé après « pour », « à la », « de »… pendant une hésitation s'en va, et la phrase continue.
- « Lundi, ou plutôt mardi ? » : une question garde les deux choix.
- Avec la relecture, le garde-fou lit d'abord le code, les « euh » et les formes orales comme ces règles : il ne remet pas les
  mots dits à la place de « --no-edit ».
- Les douze autres langues : espaces, hésitations propres à la langue, mots du dictionnaire, majuscule de début. Ni nombre,
  ni date, ni liste.
- Une dictée faite d'une seule hésitation est gardée : c'était peut-être un vrai mot.

### Franglais technique

- Un vocabulaire technique intégré corrige les termes anglais mal entendus dans une phrase française.
- Il passe avant et après la relecture.
- Avec les mots du dictionnaire et du contexte, il guide aussi l'écoute de xAI, 100 mots au plus. Le modèle du Mac n'accepte
  aucun mot d'aide : seules la relecture et les finitions s'en servent.
- « FreeJS » et « Free.js » deviennent « Three.js ». « Free JS » aussi quand la dictée parle de code, et « Three Jews » quand sa
  phrase nomme un outil du web. « free » et « Jews » ne changent jamais ailleurs.
- Un nom coupé en deux se recolle : « chat GPT », « type script », « you tube », « i phone ». Pas quand la phrase dit autre
  chose : « un fichier de type script », « I phone him ».
- « trois double v point exemple point fr » s'écrit « www.exemple.fr ».

### Consigne sur une sélection

- Avec du texte sélectionné, une consigne dictée (« reformule », « traduis », « résume », « raccourcis »...) le réécrit.
- La sélection ne doit pas dépasser 6 000 caractères.
- Sans réponse valable, rien n'est collé et la sélection reste intacte.
- Le garde-fou de fidélité ne s'applique pas : changer le texte est ce qui est demandé.

## Mise en forme

### Paragraphes et listes

- Commandes dictées : « à la ligne », « nouveau paragraphe », « première puce », « fin de liste », et leurs équivalents
  anglais.
- Avec la relecture, une dictée est découpée en paragraphes à partir de 40 mots, à chaque changement de sujet.
- Sans relecture, à partir de 60 mots, entre deux phrases seulement : après un silence d'une seconde et demie, bien plus long
  que les autres, ou devant l'annonce d'un autre sujet (« Sinon », « Dernière chose », « Passons à »). Au-delà d'une centaine
  de mots, le bloc est coupé au meilleur endroit.
- Même après un long silence, restent ensemble : une question et sa réponse, une annonce et ce qu'elle annonce (« La raison est
  la suivante. »), une phrase qui reprend la précédente (« C'est… », « Pourtant… », « Sinon, ils… »), une suite d'idées
  parallèles (« Un portrait… Une enquête… »). « Bon. » va avec ce qui le suit.
- Une formule de fin (« Cordialement, … ») a sa propre ligne.
- Les silences ne sont connus qu'avec la voix de ce Mac. Ils ne sont ni enregistrés, ni envoyés.
- « À la ligne » dit deux fois laisse une ligne vide.
- Sans annonce, une liste demande au moins trois éléments parallèles et la relecture.

### Dates et heures

- Chaque choix se règle : ordre, séparateur, année, zéros, mois en lettres, horloge.
- Sont mis au format : une date complète, un mois en lettres, « le 3/11 », « le 3 du 11 ».
- Une heure l'est avec AM ou PM, « du matin », après « à », « vers », « dès », « jusqu'à », ou liée à une autre heure.
- Ne sont jamais touchés : durée, distance, fraction, note, version, adresse IP, téléphone, score, adresse, code, jour ou
  année seuls.
- Une année qui n'a pas été dite n'est jamais ajoutée.
- Repasser sur un texte déjà au format ne change rien.

### Nombres, montants et unités

- De zéro à dix, un nombre s'écrit en lettres selon la phrase, ou toujours en chiffres, au choix. Au-delà, en chiffres, même
  en début de phrase.
- Toujours en chiffres, même petits : durée en heures ou minutes, âge, prix, mesure, fourchette avec son unité, jour du mois
  (« le 3 »), numéro après son nom (« page 3 », « ticket 3 », « AF 1203 »), numéro de rue. « Deux secondes » reste.
- « Deux heures et demie » s'écrit « 2h30 », durée ou heure. « Une heure et demie de route » reste en lettres.
- « Quinze sur vingt » après une note devient « 15/20 », « trois à un » après « gagné » ou « perdu » devient « 3-1 ». Un calcul
  s'écrit avec ses signes s'il a son résultat ou si on le demande (« combien font »).
- Un ordre de grandeur s'écrit en fourchette : « dix quinze minutes » devient « 10-15 minutes ». « Un à 35 € » reste un article et
  son prix.
- « trois mètres par quatre » devient « 3 × 4 m », « mille neuf cent vingt par mille quatre-vingts » devient « 1920 × 1080 ».
- Un rang au-delà de dix s'abrège (« 15e »), un siècle et un roi connu prennent leur chiffre romain (« XXIe siècle »,
  « Louis XIV »), un arrondissement s'écrit « 5e ». « 3ème » devient « 3e ».
- Un nom suivi de son numéro le prend en chiffres : « iPhone 15 », « PS5 », « GPT-5 », « A4 », « 5G ».
- Les expressions restent : « mille mercis », « trente-six fois », « jamais deux sans trois », « les cent pas ».
- Après une relecture, un nombre resté en lettres suit les mêmes règles.
- Les unités s'écrivent en symbole ou en lettres, avec une espace insécable devant le symbole.
- Le séparateur des milliers suit la langue, ou le choix de la personne.
- Un téléphone français est groupé par paires.
- Années, codes postaux, références, versions et durées ne reçoivent jamais de séparateur.

### Ton

- Un ton par genre d'app : Détendu pour les messageries et les réseaux, Soigné pour les e-mails, Naturel ailleurs.
- Dans un navigateur, le titre de la fenêtre dit quel site est ouvert.
- Le ton agit sur la ponctuation et la tenue de la phrase. Il ne change pas les mots choisis, sauf un mot familier que
  Soigné peut rendre plus soutenu.
- Détendu demande de garder les tournures et les tics dits une fois (« du coup », « en fait », « tu vois »).
- Détendu enlève le point final d'un message d'une phrase de 15 mots au plus.

### Accord quand on parle de soi

- « Tu es » : Homme, Femme, ou Selon la phrase (par défaut, rien n'est accordé après coup). En tête de Réglages › Écriture.
- Rien n'est deviné dans la voix : seul ce choix compte. Il vaut en français, avec ou sans relecture, sur une dictée neuve
  comme sur une retranscription.
- S'accorde ce qui parle de la personne : après « je » (« je suis allé », « j'y suis allé », « j'ai été surpris », « je vais
  être prêt »), après « me » (« ça m'a énervé », « me sentir seul »), et sans sujet (« désolé », « content de te voir »).
- Les mots joints suivent : « fatigué, stressé et content d'être rentré », « tout seul ».
- Le choix l'emporte aussi quand les deux formes ne se prononcent pas pareil : « contente » devient « content ».
- Homme : un groupe où il se trouve s'accorde au masculin (« on est arrivés »). Femme : « on » et « nous » ne changent pas.
- Ne changent jamais : un autre sujet (« elle est partie »), une question à quelqu'un (« prête ? »), les paroles d'un autre
  (« elle m'a dit : je suis fatiguée »), un participe suivi de son objet (« je me suis lavé les mains »), un mot inconnu.

## Collage

### Règle générale

- Le texte va là où la personne écrit à la fin de la dictée, pas là où elle a commencé.
- Exception : une sélection réécrite retourne à sa place.
- Avant d'écrire, Wispad vérifie l'app visée et attend que les touches soient relâchées, 5 secondes au plus.
- L'envoi se fait par ⌘V, puis le champ est relu pour confirmer.
- Un second essai n'a lieu qu'une fois, dans le champ probable, si le premier ⌘V n'a jamais été lu et si la personne n'a
  touché à rien.
- Sans confirmation possible, Wispad ne prétend pas avoir réussi et n'appuie pas sur Entrée.
- Sans accès aux autres apps, le texte est copié.

### Trouver où écrire

- Sans curseur actif, Wispad peut chercher le champ probable de la fenêtre. Ce réglage se coupe.
- La recherche s'arrête après 0,6 seconde et demande un champ nettement meilleur que les autres.
- Elle n'a pas lieu si la personne a tapé depuis l'arrêt, si Wispad est devant, ou près d'un mot de passe.
- Les habitudes gardées ne contiennent que des empreintes, jamais le texte ni le nom d'un champ.
- Dans une page web dont le champ ne se lit pas, ⌘V part quand même.
- Dans une app native dont le curseur est sorti du champ, il ne part pas : la carte s'affiche.

### Cas particuliers

- **Mot de passe** : rien n'est écrit dans un champ sécurisé.
- **Terminal** : le retour final est retiré, pour ne jamais lancer une commande. Le texte n'est jamais tapé ligne à ligne.
- **⌘V refusé** : le texte est inséré par l'accessibilité, puis tapé par parties. Un retour à la ligne y est Maj+Entrée,
  pour ne pas envoyer un message.
- **Suite d'une phrase** : espace et majuscule s'accordent au texte déjà là. Le point final précédent disparaît si la
  dictée continue la phrase.

### Presse-papiers

- Son contenu est sauvegardé dans tous ses formats, puis remis après le collage.
- Il revient dès que le collage est confirmé ; sinon après un délai assez long pour une app lente, 3 secondes au plus.
- **Ce que la personne copie entre-temps n'est jamais effacé.**
- Le texte de passage est marqué temporaire et reste sur ce Mac : ni historique de presse-papiers, ni iPhone voisin.

## Pannes

### Relais

- Deux échecs de suite mettent un service de côté 30 minutes. Les dictées vont directement au suivant.
- Un contrôle en arrière-plan le rétablit plus tôt : après 1, 2, 5, puis 15 minutes.
- Une clé refusée ou un crédit épuisé met le service de côté 30 minutes, sans contrôle.
- Si le service dit quand revenir, Wispad le croit, un jour au plus.
- Changer la clé efface la mise de côté.
- Un échec sans connexion ne compte contre personne.

### Ce qui est dit

- La bulle nomme le service en panne et celui qui prend le relais, une seule fois par panne.
- Si aucune relecture n'est possible, le texte est collé et la bulle le dit.
- Sans clé de relecture, rien n'est annoncé : ce n'est pas une panne.
- Le menu montre le relais en cours et propose « Réessayer les services maintenant ». Le volet Moteurs aussi.

### Rien n'est perdu

- Une transcription ratée garde son enregistrement, même si les enregistrements ne sont pas conservés d'habitude.
- « Retranscrire » marche ensuite avec le service ou le modèle du moment.

## Dictionnaire

- Il s'appuie sur les mots que macOS connaît en français et en anglais. S'ils manquent (Mac réglé dans une autre langue),
  Wispad les demande à macOS au lancement ; ils servent une vingtaine de secondes plus tard.
### Mots

- Un mot s'ajoute à la main, par une liste collée, par un fichier (texte, CSV, TSV, moins de 5 Mo) ou par apprentissage.
- 80 caractères au plus par mot.
- Un service reçoit 100 mots au plus. Au-delà, Wispad choisit : d'abord les mots que la dictée ou le texte voisin appellent,
  puis les plus dictés depuis 90 jours et les plus récents. L'ordre alphabétique ne compte pas.
- Un point vermillon marque un mot appris. Sa fiche dit d'où il vient, quand, et comment il avait été entendu.
- Un mot se corrige ou se retire depuis sa fiche. Le dictionnaire s'exporte.

### Apprentissage

- Wispad regarde 30 secondes si la personne corrige un mot dans le champ où il vient d'écrire.
- Il apprend aussi d'une même correction faite dans deux dictées, et d'un nom écrit de plusieurs façons.
- Rien n'est appris après la réécriture d'une sélection.
- Trois mots au plus par dictée.
- Avec la relecture active, son service juge le mot. Il reçoit la phrase dictée (600 caractères au plus) et la correction.
- Un mot ajouté à côté d'un autre n'est pas une correction : « avant » → « avant mdr » n'apprend rien. Ceux que ce Mac avait
  appris ainsi sont retirés au lancement.
- Un mot encore en train d'être tapé au moment de l'envoi n'est pas appris : il faut l'avoir lu deux fois.
- Avec la relecture coupée, ce Mac juge seul et rien ne part. Il ne garde que des noms, des marques, des sigles épelés et du
  jargon. Jamais un mot courant, un verbe du moment (« recliquer »), une durée ou un rang (« 10min », « 1er »), une abréviation
  de message (« ptn ») ni une faute de frappe. Dans le doute, il n'apprend pas.
- Un mot refusé (« Retirer » dans la bulle, « Non » dans la liste) n'est plus appris ni proposé.
- L'apprentissage se coupe dans les réglages.

### Suggestions

- « À retenir ? » propose les mots corrigés dans au moins deux dictées depuis 90 jours.
- Il propose aussi les noms écrits de plusieurs façons.
- « Non » est retenu.

## Fenêtre et réglages

### Dictées

- Trois écrans : Dictées (⌘1), Dictionnaire (⌘2), Statistiques (⌘3). ⌘F cherche, ⌘, ouvre les réglages.
- Les dictées sont rangées par jour. L'en-tête donne les mots du jour, le temps gagné et les jours de suite.
- Un clic ouvre une dictée : réécouter, voir le mot pour mot, copier, corriger, retranscrire, supprimer.
- La recherche porte sur le texte écrit, le texte entendu et l'app, sans tenir compte des accents ni des majuscules.
- « Corriger » garde un signalement sur ce Mac seulement, et propose les mots au dictionnaire.
- Supprimer efface tout : texte, enregistrement, signalement, et copie de la base.
- Une confirmation est demandée si la synchro est active, ou pour tout effacer.
- « Flouter les textes » les cache à l'écran.

### Statistiques

- Sur 7 jours, 30 jours, un an ou tout : mots, temps gagné, vitesse, attente, textes gardés tels quels, apps et heures.
- Le temps gagné se compare à la vitesse au clavier choisie dans Général.
- Le coût en ligne ne s'affiche que s'il y en a un.
- Tout est calculé sur ce Mac.

### Volets de réglages

- Général, Dictée, Écriture, Bulle, Moteurs, Synchro, Confidentialité, Autorisations, À propos.
- Un point orange signale un volet où quelque chose bloque, ou une mise à jour.
- Un modèle sans clé active ne se choisit pas.
- Choisir le secours comme service principal échange les deux.
- Le délai affiché est celui mesuré sur ce Mac quand il existe. Un prix inconnu est dit inconnu.
- « Ce qui sort de ce Mac » décrit les envois avec les réglages du moment.
- Les réglages et le dictionnaire s'exportent dans un fichier `.wispad`, sans clé ni dictée. L'import se montre avant de
  s'appliquer, et chaque partie se choisit.

### Menu de la barre

- Il montre d'abord ce qui bloque, puis la dictée en cours, la dernière dictée, le micro et la langue.
- L'icône devient vermillon à l'écoute. Un point orange demande l'attention.

### Aide

- À propos permet de copier un diagnostic et d'ouvrir un ticket prérempli.
- Le diagnostic suit une liste fermée. Il ne contient ni texte, ni voix, ni contexte, ni clé.

## Accueil

- Étapes : bienvenue, micro, clé (voix en ligne seulement), essai, partout, fin.
- Avant tout, Wispad se range dans Applications : une autorisation donnée à une copie ailleurs serait perdue.
- Le micro est validé quand une voix est vraiment entendue, au-dessus du bruit. Une aide vient après 12 secondes.
- L'essai écrit directement dans la page. Il marche sans accès aux autres apps.
- L'accès aux autres apps n'est demandé qu'à « Partout », une fois l'essai réussi.
- L'appui sur la touche prouve qu'elle arrive bien à Wispad.
- « Plus tard » est possible au micro, à l'essai et à « Partout ». Dans ce dernier cas, Wispad copie au lieu d'écrire.
- Fermé en route, l'accueil reprend à la même étape. Il peut être revu depuis Général.

## Autorisations

- Deux suffisent : le micro, et **une seule** pour écrire dans les autres apps et entendre la touche.
- Cette dernière change de nom et de chemin selon macOS. Wispad affiche les mots exacts du Mac, dans sa langue.

| macOS | Où la donner |
| --- | --- |
| 14 à 26 | Accessibilité : la demande de macOS, puis l'interrupteur de Wispad |
| 27.0 à 27.2 | Le même interrupteur, dans un volet renommé |
| 27.3 et plus | Ajouter Wispad à la main avec le bouton +, choisir l'accès complet, confirmer les avertissements |

- Sur macOS 27.3 et plus, le bouton bleu proposé d'office ne suffit pas : la touche n'arriverait pas à Wispad.
- Un petit aide-mémoire flotte par-dessus Réglages Système avec les gestes à faire. Il se retire une fois l'accès donné, ou
  quand Réglages Système se ferme.
- Un accès limité à quelques apps est reconnu et signalé comme incomplet.
- La surveillance de l'entrée n'est jamais demandée. Si une ancienne version l'a fait refuser, Wispad explique comment la
  rétablir.
- L'état est relu chaque seconde tant que l'écran est ouvert. Il n'y a rien à relancer.

## Clés API

- Les clés ne sont jamais dans le Trousseau de macOS, un journal, un export ou la synchro.
- Par défaut, elles sont dans `Application Support/Wispad/api-keys.json`, lisible par le seul compte de la personne.
- Une clé ajoutée est reconnue à sa forme, puis vérifiée chez son seul fournisseur avant d'être rangée.
- Une clé coupée reste rangée mais ne sert plus.
- Seuls ses derniers caractères s'affichent.
- Un fichier abîmé n'est jamais réécrit ; les clés encore lisibles servent.
- Supprimer une clé depuis l'app ne l'efface que du fichier, jamais d'un coffre.

### Utiliser son propre coffre

Le coffre est une commande, choisie dans les préférences de `com.yatofix.wispad`.

| Préférence | Rôle |
| --- | --- |
| `wispad.keystore` | `file` (défaut) ou `remote` |
| `wispad.secretCommand` | Outil appelé avec `get NOM` et `put NOM` ; la valeur passe par l'entrée et la sortie standard |
| `wispad.remoteCommand` | Commande de lecture seule, où `{name}` est remplacé par le nom |

- La variable `WISPAD_SECRET_COMMAND` remplace `wispad.secretCommand`.
- Les noms demandés sont `WISPAD_<COMPTE>_API_KEY` et `WISPAD_XAI_MANAGEMENT_KEY`.
- Code de sortie 0 : clé trouvée. 1 : clé absente. Autre : coffre injoignable.
- L'outil a 5 secondes pour répondre, la commande distante 20. Un coffre injoignable est réessayé.
- Une dictée lancée au démarrage attend les premières clés, 40 secondes au plus.
- **Une commande apparue ou changée hors de Wispad n'est jamais lancée sans accord** : « Autoriser » ou « Garder mes clés
  sur ce Mac ». Elle hériterait des autorisations de Wispad.

## Données

### Conservation

- Tout est dans `Application Support/Wispad`, sur ce Mac.
- Les enregistrements : aucun, un moment (24 heures par défaut, 14 jours au plus) ou toujours.
- Au-delà de la limite de taille, les plus anciens partent d'abord. Le texte reste.
- Avec « Non », un enregistrement n'est effacé qu'une fois le texte écrit.
- Une durée raccourcie vaut aussi pour les enregistrements déjà gardés, après 10 secondes pour changer d'avis.
- Une durée reçue par synchro ou import ne touche pas à ceux déjà gardés.
- `latence.log` ne contient que des durées, 500 lignes au plus.

### Réglages

- Une mise à jour garde les réglages. Une valeur illisible reprend son défaut sans toucher aux autres.
- Un réglage d'une version plus récente survit à un retour en arrière.
- Un bloc abîmé est copié avant d'être réécrit.
- Les réglages retirés par la 1.0 sont copiés une fois, puis effacés.

### Base des dictées

- Une copie saine est faite avant chaque évolution, chaque jour, et après une suppression.
- Une base abîmée est réparée, complétée par la copie, et l'original gardé 30 jours. La bulle le dit.
- Les notes de réunion des anciennes versions sont rendues une fois en Markdown, dans le dossier « Notes de réunion ».

## Synchro

Le format est décrit dans [SYNC-PROTOCOL.md](SYNC-PROTOCOL.md).

- Elle est facultative, et passe par le stockage de la personne : dossier partagé, S3 ou WebDAV.
- Tout est chiffré sur ce Mac avant de partir. Wispad n'a pas de serveur pour ça.
- Partent : dictées, dictionnaire, mots refusés, chiffres d'usage, et les réglages si la personne le veut.
- Ne partent jamais : la voix, les clés, le micro, les choix de voix et de modèle de ce Mac.
- Créer ou réparer un coffre ne se fait qu'à la demande.
- Le lien du coffre contient sa clé : sans lui, personne ne peut le relire. Un lien reçu demande confirmation.
- Un dossier disparu n'est jamais recréé : un disque débranché ferait croire à un coffre vide.
- Après une panne, les essais s'espacent de 1 minute à 1 heure. L'attente demandée par le serveur est respectée.
- Aucun essai seul si les identifiants sont refusés, si le coffre est un autre, ou s'il vient d'une version plus récente.
- Une panne qui dure un jour est annoncée une fois dans la bulle ; le menu le dit au bout d'une heure.

## Mises à jour

### Recherche

- GitHub est interrogé 5 secondes après le lancement, puis toutes les 6 heures.
- Si GitHub ne répond pas, yatofix.com donne la version à jour.
- yatofix.com reçoit aussi la version de Wispad, une fois par jour, pour compter les Mac. « Compter ce Mac » coupe les deux.
- Une version que ce Mac ne peut pas faire tourner n'est pas proposée ; la plus récente compatible l'est.
- La bulle ne rappelle une version qu'une fois.

### Installation

- La fenêtre montre les nouveautés de chaque version manquée, puis « Installer », « Plus tard » ou « Voir sur GitHub ».
- Taille, empreinte, signature et équipe Apple sont vérifiées avant de toucher à l'app.
- L'installation attend la fin de la dictée. Elle s'annule jusqu'au remplacement.
- L'ancienne app est échangée d'un coup avec la nouvelle : il n'y a jamais de moment sans app.
- Wispad se rouvre en arrière-plan et le dit dans la bulle.
- Si ce Mac ne permet pas l'installation (dossier protégé, place, app non signée), la page de la version s'ouvre.
- Les autorisations restent : l'app garde son identifiant et sa signature.

### Essai d'une minute

- L'ancienne version est gardée cachée pendant la première minute.
- Si la nouvelle se ferme mal pendant ce temps, l'ancienne revient seule, et la bulle le dit.
- Une version qui a échoué n'est plus proposée d'elle-même.
- À propos permet aussi de revenir à l'une des 5 versions précédentes.

### Fermeture inattendue

- Après un plantage, la version publiée se relance en arrière-plan, sauf si elle vient déjà de planter dans les 2 minutes.
- Après deux démarrages ratés de suite, un écran de secours propose la version précédente ou d'ouvrir quand même.

### Mauvais dossier

- Hors d'Applications, Wispad s'y range au début de l'accueil, ou depuis la fenêtre de mise à jour si c'est ce qui bloque.
- Le dossier Applications du compte sert si celui du Mac est réservé aux administrateurs. L'original reste en place.
- Une version plus récente déjà installée n'est jamais remplacée.

### Version de développement

- « Wispad Dev » a son identifiant, ses données et ses autorisations. Elle vit à côté de l'app installée.
- Elle montre son retard sur `main` au lieu de proposer une version.
- `scripts/install.sh` refuse d'installer si la signature diffère de celle de l'app en place : les autorisations seraient
  perdues. Rien n'est alors changé.

### Licences

- À propos affiche les licences du moteur, des modèles et des autres composants
  ([THIRD-PARTY-NOTICES.md](../THIRD-PARTY-NOTICES.md)).

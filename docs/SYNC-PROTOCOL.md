# Protocole WispadSync v1 (BYOS chiffré de bout en bout)

Wispad est 100 % open source et n'héberge aucun serveur central. La synchronisation est entièrement **facultative** et repose sur le stockage de l'utilisateur (**BYOS** : Bring Your Own Storage) avec chiffrement de bout en bout côté client.

> **État des plateformes** : Wispad est distribué uniquement sur macOS pour le moment. Les versions Windows, iPhone et iPad sont en cours de construction : le mainteneur n'est pas encore satisfait de leur rendu et ne les publie pas tant qu'elles ne sont pas au niveau de la version Mac. Le protocole reste conçu pour accueillir plusieurs plateformes à terme.

## Principes

- **Texte seul (quelques kilo-octets)** : seuls les textes et métadonnées sont synchronisés (dictées, dictionnaire personnel, refus d'apprentissage, consommation et réglages portables).
- **L'audio reste local** : aucun fichier WAV n'est jamais téléversé. Une dictée enregistrée sur un autre appareil conserve sa provenance (`sourceDeviceId`, `sourceDeviceName`, `sourceDevicePlatform`) et affiche dans l'interface que l'audio reste sur cet appareil.
- **Zéro clé API synchronisée** : les clés API (xAI, OpenAI, DeepSeek, etc.) restent strictement locales sur chaque appareil.
- **Zéro conflit d'écriture** : chaque appareil n'écrit que dans son propre préfixe `devices/<deviceId>/` ; la fusion est déterministe (Last-Write-Wins par `updatedAt` + pierres tombales `deletedAt`).

## Supports pris en charge

1. **Dossier synchronisé** : iCloud Drive, OneDrive, Dropbox, Google Drive ou Syncthing.
2. **Cloudflare R2 / S3** : tout bucket compatible S3 avec signature AWS SigV4 (Cloudflare R2 gratuit 10 Go, Backblaze B2, MinIO, AWS S3).
3. **WebDAV** : Nextcloud, ownCloud, NAS Synology ou serveur WebDAV standard.

## Format cryptographique

- **Clé maître (`syncKey`)** : 32 octets aléatoires (256 bits), encodés en base64url sans padding (43 caractères).
- **Dérivation de clé** : `HKDF-SHA256(ikm: syncKey, salt: "wispad-sync-v1", info: "vault-aes256gcm") -> 32 octets`.
- **Identifiant de coffre (`vaultId`)** : 16 caractères hexadécimaux minuscules correspondant aux 8 premiers octets de `SHA256("wispad-vault-id-v1:" || syncKey)`.
- **Enveloppe chiffrée (`.wsp.enc`)** :
  - Octets `0..3` : en-tête ASCII `"WSP1"`
  - Octets `4..15` : nonce aléatoire de 12 octets
  - Octets `16..N-17` : texte chiffré AES-256-GCM
  - Octets `N-16..N-1` : balise d'authentification GCM de 16 octets
  - **AAD (Additional Authenticated Data)** : UTF-8 de `"wispad-sync-v1:" + cheminRelatif` (ex. `wispad-sync-v1:devices/dev-1/000001.wsp.enc`), empêchant toute substitution de fichier.

## Arborescence dans le stockage

```text
manifest.json
devices/
  <deviceId>/
    000001.wsp.enc
    000002.wsp.enc
```

- `manifest.json` (en clair, sans aucune donnée personnelle) : `{"format":"wispad-sync","version":1,"vaultId":"<16hex>","createdAt":<timestamp>}`. Un client ne l'écrit qu'à la demande de l'utilisateur, dans un stockage vide. Absent alors que `devices/` contient un appareil, il a disparu : seul un client dont la clé ouvre un des lots peut le réécrire.
- Chaque fichier `.wsp.enc` déchiffré est un JSON `SyncDelta` contenant `version`, `deviceId`, `deviceName`, `devicePlatform`, `sequence`, `createdAt`, `dictations`, `meetings`, `dictionary`, `refusals`, et optionnellement `apiCalls` et `sharedSettings` (`{ "updatedAt": <Double>, "fieldsJSON": "<JSON>" }`).
- `meetings` est toujours une liste vide : les notes de réunion ont été retirées en 1.0. La clé reste écrite, car les versions 0.9 l'exigent, et son contenu est ignoré à la réception.

## Reprise des transferts

La numérotation commence à 1. Chaque récepteur mémorise par appareil la dernière séquence contiguë
appliquée, dans la transaction qui intègre son contenu. Un trou dans la liste ou une lecture incomplète
suspend uniquement cet appareil jusqu’au prochain passage. Au bout d'un jour, la suite passe devant : les
numéros laissés de côté sont notés, puis cherchés une fois par jour. Aucun lot ne dépend d'un autre, l'ordre
ne change pas le résultat. Un lot dont la `version` est plus récente que celle du client n'est, lui, jamais
sauté : il attend sa mise à jour. Le maximum connu reste distinct pour
numéroter les envois après réinstallation. Chaque écriture locale renouvelle la révision de son entrée
dans la boîte d’envoi. La confirmation d’envoi ne retire que cette révision. Ces informations restent
locales et ne modifient pas le format des fichiers.

Elles ne valent que dans un coffre, reconnu à son `vaultId` et à son emplacement. Dans un autre, un appareil recommence au
lot 1 et y renvoie tout ce qu'il a, suppressions comprises : les autres y attendent ses lots depuis le premier.

## Requêtes d'un client

Un coffre grossit d'environ cent lots par jour et par personne : le relister en entier à chaque passage a déjà fait
arrêter un serveur. Un client bien élevé :

1. lit `manifest.json` une fois par lancement, après un échec, puis de temps en temps ;
2. liste `devices/` seul (profondeur 1 en WebDAV, `delimiter=/` en S3), jamais ce qu'il contient ;
3. demande directement le lot suivant de chaque appareil, `000042.wsp.enc` après `000041.wsp.enc`. Un 404 veut dire « rien
   de neuf ». Il liste les lots d'un appareil au premier contact, puis au plus une fois par jour, pour voir un trou ;
4. demande, avant d'écrire, si son propre numéro suivant est libre. Un lot lisible déjà là n'est jamais réécrit : ceux qui
   l'ont lu ne le reliront pas. Il relit alors ses propres lots après sa dernière position et continue après eux ;
5. au repos, espace ses passages de 5 à 15 minutes, et regroupe ses envois.

## Prévu, pas encore fait : instantané et effacement des vieux lots

Rien n'est effacé d'un coffre : il grossit d'environ 38 000 lots par an et par personne, un nouvel appareil les télécharge un
par un, et une dictée supprimée reste, chiffrée, dans les lots qui l'ont portée. La réponse prévue change le format. Elle
attend donc d'être prête sur toutes les plateformes, avec `manifest.json` en version 2, qu'un client de la version 1 refuse.

- Un appareil écrit de temps en temps un instantané chiffré de tout ce qu'il a envoyé, sans ce qui a été supprimé, avec le
  numéro du dernier lot qu'il remplace.
- Un nouvel appareil lit l'instantané, puis seulement les lots suivants. Un appareil en retard, ou à qui il manque un lot
  pour de bon, repart aussi de là (« Reconstruire depuis cet appareil »).
- L'instantané relu et vérifié, son auteur efface ses lots remplacés : c'est ce qui efface vraiment une dictée du coffre.

D'ici là, un client n'efface et ne réécrit jamais un lot.

## Réglages partagés (`sharedSettings`)

- `fieldsJSON` est un objet JSON plat `{ "cle": valeur }` aux clés triées : les réglages macOS portables, avec les noms et formats du bloc `wispad.settings.v1` (ceux d'un export de configuration). N'en font pas partie : `AppSettings.deviceOnlyKeys`, la période affichée (`statisticsSpan`) et les réglages retirés (`AppSettings.retiredKeys`). Les versions 0.9 envoient encore ces derniers : ils sont ignorés à la réception.
- Les huit clés de la 0.9.0 en font toujours partie, au même format : `language`, `cleanupEnabled`, `structureDictation`, `autoParagraphs`, `selectionCommands`, `speakerAgreement`, `tones`, `typingWPM`.
- Un appareil applique les clés qu'il comprend. Il garde les autres de côté et les renvoie tels quels dans chaque bloc qu'il écrit : un bloc remplace le précédent en entier, et les perdre ici les effacerait partout. Ses raccourcis en font partie ; le micro, le démarrage et les clés de `deviceOnlyKeys` jamais.
- Résolution : le bloc au `updatedAt` le plus récent l'emporte en entier. À sa première synchro, un appareil prend les réglages déjà présents dans le coffre ; un coffre sans réglages reçoit les siens.
- Mode dossier : le dossier racine n'est créé qu'avec le coffre, à la demande de l'utilisateur ; absent ensuite, lecture et écriture échouent (`folderUnavailable`).

## Appels d'API (`apiCalls`, facultatif)

- Chaque appel compté dans les statistiques et le coût (transcription, relecture, juge du dictionnaire) part une fois, sans aucun texte : `id`, `createdAt`, `api` (valeur de `UsageAPI` : `xai.stt.stream`, `deepseek.cleanup`...), `model`, `audioSeconds`, `inputTokens`, `cachedTokens`, `outputTokens`, `costUSD` (absent si inconnu), `latencyMs`, `succeeded`, et les champs de relais et d'échec (`fallbackFromAPI`, `fallbackStage`, `fallbackReason`, `failureCause`, `retryOf`).
- Le receveur l'ajoute à ses comptes s'il ne l'a pas déjà (même `id`), sans jamais le renvoyer. Un appel n'est jamais supprimé, comme les comptes locaux.
- Champ absent des lots de la 0.9.0, qui l'ignore.

## Appairage (QR code / URI)

Format d'URI : `wispad-sync://v1?data=<base64url-sans-padding du JSON SyncPairingConfig>`.
Ce lien contient la clé locale et l'accès au stockage choisi : il doit rester privé.

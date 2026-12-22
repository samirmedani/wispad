#!/bin/zsh
# Publie une release de Wispad sur GitHub : le Wispad.dmg que l'on télécharge, et que l'app installe elle-même en un
# clic (voir « Mises à jour » dans docs/COMPORTEMENT.md).
#
#   scripts/release.sh                              version lue dans project.yml (MARKETING_VERSION), tag vX.Y.Z
#   WISPAD_RELEASE_REHEARSAL=1 scripts/release.sh   répétition : tout, notarisation comprise, sauf publier
#
# Étapes :
#   1. contrôles avant de commencer : commit de main, dont la vérification GitHub est verte, version plus récente ;
#   2. build Release universel (arm64 + x86_64), sans outil de développement, avec ses ressources ;
#   3. allègement : les symboles quittent l'app et le moteur de voix pour build/symboles (voir plus bas) ;
#   4. clé Info.plist WispadRelease (vrai) : l'app se sait release, compare sa version aux releases et se met à jour
#      en un clic ; sans elle (build depuis les sources), elle affiche son retard sur main ;
#   5. signature Developer ID, runtime renforcé, horodatage : le moteur de voix local (Contents/Frameworks) d'abord,
#      puis l'app avec les entitlements du dépôt (jamais get-task-allow) ; chaque binaire est ensuite relu ;
#   6. Wispad.dmg (l'app et un lien vers Applications), signé à son tour ;
#   7. notarisation par notarytool (clé API App Store Connect), puis agrafage du ticket sur le dmg ;
#   8. relecture du dmg monté, comme on le téléchargera : version, signatures, Gatekeeper, démarrage réel ;
#   9. gh release create vX.Y.Z avec le dmg et les notes, puis empreinte annoncée par GitHub.
# Les contrôles sont dans release-checks.sh.
#
# Répétition : étapes 2 à 8, depuis n'importe quel commit, sans rien demander à GitHub. Avec WISPAD_SIGNING_IDENTITY=-,
# elle se passe aussi de compte Apple : signature locale, donc ni notarisation ni avis de Gatekeeper.
#
# Lire un plantage : build/symboles/<version>-<commit>/Wispad.app.dSYM donne les noms des fonctions (atos, ou Xcode).
# À garder ; à ne pas publier, il contient les chemins de ce Mac.
#
# Aucun secret ni identifiant d'équipe dans ce fichier : tout vient de l'environnement.
#   WISPAD_SIGNING_IDENTITY  certificat « Developer ID Application » du trousseau (nom complet ou empreinte SHA-1)
#   WISPAD_TEAM_ID           identifiant de l'équipe Apple (10 caractères), vérifié dans la signature obtenue
#   WISPAD_NOTARY_KEY        chemin de la clé API App Store Connect (.p8), gardée hors du dépôt
#   WISPAD_NOTARY_KEY_ID     identifiant de cette clé
#   WISPAD_NOTARY_ISSUER     identifiant de l'émetteur de la clé (UUID)
#   WISPAD_RELEASE_NOTES     facultatif : notes de version en markdown ; sinon GitHub les rédige depuis les PR
#   WISPAD_RELEASE_DRAFT=1   facultatif : release en brouillon, que l'app ne voit qu'une fois publiée
#
# Préalables : Xcode 26, xcodegen, gh connecté (gh auth status) ; dépôt propre, HEAD poussé sur main ; version de
# project.yml relevée dans une pull request et plus récente que la dernière release. Tout est produit dans
# build/release/ (ignoré par Git).
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/release-checks.sh

step() { print -P "%B== $1%b" }

rehearsal=0
if [[ "${WISPAD_RELEASE_REHEARSAL:-}" == 1 ]]; then rehearsal=1; fi
if (( rehearsal )) && [[ "${WISPAD_SIGNING_IDENTITY:-}" == - ]]; then
  team=-
else
  for name in WISPAD_SIGNING_IDENTITY WISPAD_TEAM_ID WISPAD_NOTARY_KEY WISPAD_NOTARY_KEY_ID WISPAD_NOTARY_ISSUER; do
    [[ -n "${(P)name:-}" ]] || fail "variable $name manquante (voir l'en-tête du script)."
  done
  [[ "$WISPAD_TEAM_ID" =~ '^[A-Z0-9]{10}$' ]] || fail "WISPAD_TEAM_ID doit compter 10 lettres majuscules ou chiffres."
  [[ -f "$WISPAD_NOTARY_KEY" ]] || fail "clé de notarisation introuvable (WISPAD_NOTARY_KEY)."
  team=$WISPAD_TEAM_ID
fi
notes_file="${WISPAD_RELEASE_NOTES:-}"
if [[ -n "$notes_file" && ! -f "$notes_file" ]]; then
  fail "notes de version introuvables (WISPAD_RELEASE_NOTES)."
fi
tools=(xcodegen xcodebuild xcrun codesign spctl hdiutil plutil lipo strip ditto)
if (( ! rehearsal )); then tools+=(gh); fi
for tool in $tools; do
  command -v "$tool" >/dev/null || fail "$tool introuvable."
done

version=$(sed -nE 's/^[[:space:]]*MARKETING_VERSION:[[:space:]]*"?([^"[:space:]]+)"?[[:space:]]*$/\1/p' project.yml | head -n 1)
[[ "$version" =~ '^[0-9]+\.[0-9]+\.[0-9]+$' ]] || fail "MARKETING_VERSION de project.yml n'est pas au format X.Y.Z : « $version »."
tag="v$version"
commit=$(git rev-parse HEAD)

# Ce que seule une vraie publication exige.
require_publishable() {
  local latest
  [[ -z "$(git status --porcelain)" ]] || fail "dépôt modifié : la release doit partir d'un commit publié, sans changement local."
  git fetch --quiet --tags origin main
  git merge-base --is-ancestor HEAD origin/main || fail "HEAD n'est pas sur origin/main : pousse et fusionne d'abord."
  if gh release view "$tag" >/dev/null 2>&1; then
    fail "la release $tag existe déjà."
  fi
  latest=$(gh release view --json tagName --jq .tagName 2>/dev/null || true)
  autoload -Uz is-at-least
  if [[ -n "$latest" ]] && is-at-least "$version" "${latest#v}"; then
    fail "$tag n'est pas plus récente que la dernière release ($latest) : relève MARKETING_VERSION dans project.yml."
  fi
  require_green_ci "$commit"
}
if (( rehearsal )); then
  step "Répétition de $tag (${commit:0:7}) : rien ne sera publié"
else
  step "Vérifications avant $tag"
  require_publishable
fi

out=build/release
rm -rf "$out"
mkdir -p "$out"

step "Build Release universel"
xcodegen generate --quiet
# Signature locale pendant le build (Signing.local.xcconfig ignoré) : la vraie signature vient juste après.
xcodebuild -project Wispad.xcodeproj -scheme Wispad -configuration Release -destination 'generic/platform=macOS' \
  -derivedDataPath "$out/DerivedData" ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO \
  CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= build
products="$out/DerivedData/Build/Products/Release"
app="$out/Wispad.app"
ditto "$products/Wispad.app" "$app"
archs=$(lipo -archs "$app/Contents/MacOS/Wispad")
[[ "$archs" == *arm64* && "$archs" == *x86_64* ]] || fail "binaire non universel ($archs)."
plist="$app/Contents/Info.plist"
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$plist")" == "$version" ]] \
  || fail "la version de l'app n'est pas $version."
# Étiquette du disque sur GitHub, que l'app lit (MacRequirement) pour ne proposer que ce que le Mac sait ouvrir.
minimum=$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$plist")
[[ "$minimum" =~ '^[0-9]+(\.[0-9]+){0,2}$' ]] || fail "LSMinimumSystemVersion illisible : « $minimum »."
label="Wispad.dmg (macOS $minimum ou plus récent, ${archs// / et })"
require_no_development_tools "$app/Contents/MacOS/Wispad"
require_app_resources "$app"

step "Allègement"
# Les symboles font la moitié de l'app et gardent les chemins de ce Mac. Ils ne servent qu'à lire un plantage.
symbols="build/symboles/$version-${commit:0:7}"
rm -rf "$symbols"
mkdir -p "$symbols"
ditto "$products/Wispad.app.dSYM" "$symbols/Wispad.app.dSYM"
for binary in "$app"/Contents/**/*(.N); do
  lipo -archs "$binary" >/dev/null 2>&1 || continue
  # L'ancienne signature ne vaut plus rien une fois le fichier changé : la vraie vient à l'étape suivante.
  codesign --remove-signature "$binary"
  strip -rSTx "$binary"
done
require_no_home_folder "$app"

step "Clé de release et signature"
# Seul ce script ajoute WispadRelease (BuildKind.infoKey) : l'app se sait release et se met à jour par les releases.
/usr/libexec/PlistBuddy -c "Delete :WispadRelease" "$plist" >/dev/null 2>&1 || true
/usr/libexec/PlistBuddy -c "Add :WispadRelease bool true" "$plist"
entitlements=Sources/Wispad/Wispad.entitlements
if grep -q "get-task-allow" "$entitlements"; then
  fail "$entitlements ne doit pas contenir get-task-allow."
fi
seal=(codesign --force --timestamp --sign "$WISPAD_SIGNING_IDENTITY")
sign=("${seal[@]}" --options runtime)
if [[ "$team" == - ]]; then
  # Ni horodatage ni runtime renforcé, qui refuserait un moteur de voix sans équipe (Signing.xcconfig).
  seal=(codesign --force --sign -)
  sign=("${seal[@]}")
fi
# Code imbriqué d'abord (moteur de voix local, livré sans signature d'équipe), puis l'app : macOS refuse de charger dans
# une app au runtime renforcé une bibliothèque d'une autre équipe.
for nested in "$app"/Contents/Frameworks/*(N); do
  "${sign[@]}" "$nested"
done
"${sign[@]}" --entitlements "$entitlements" "$app"
codesign --verify --deep --strict --verbose=2 "$app"
require_release_code "$app" "$team"
signed_entitlements=$(codesign -d --entitlements - "$app" 2>/dev/null || true)
[[ "$signed_entitlements" != *get-task-allow* ]] || fail "l'app signée contient get-task-allow."
[[ "$(/usr/libexec/PlistBuddy -c 'Print :WispadRelease' "$plist")" == "true" ]] || fail "clé WispadRelease absente."

step "Wispad.dmg"
stage="$out/dmg"
mkdir -p "$stage"
ditto "$app" "$stage/Wispad.app"
ln -s /Applications "$stage/Applications"
dmg="$out/Wispad.dmg"
# ULMO (LZMA) : un tiers de moins à télécharger qu'en UDZO, lu par macOS depuis la 10.15.
hdiutil create -volname Wispad -srcfolder "$stage" -format ULMO -ov "$dmg"
# hdiutil laisse parfois son assistant (diskimages-helper) ouvert sur l'image : notarytool restait alors bloqué à
# l'ouverture du fichier, sans délai maximal (28 octobre 2026, 18 minutes). Une copie neuve n'est tenue par personne.
cp "$dmg" "$dmg.neuf"
mv -f "$dmg.neuf" "$dmg"
"${seal[@]}" "$dmg"
codesign --verify --strict --verbose=2 "$dmg"

if [[ "$team" == - ]]; then
  step "Signature locale : ni notarisation ni avis de Gatekeeper"
else
  step "Notarisation et agrafage"
  notary=(--key "$WISPAD_NOTARY_KEY" --key-id "$WISPAD_NOTARY_KEY_ID" --issuer "$WISPAD_NOTARY_ISSUER")
  # La file d'Apple reste parfois bloquée plus d'une heure sur une soumission alors qu'une nouvelle passe en quelques
  # minutes (23 et 24 octobre 2026) : trois essais de 12 minutes. Avant chaque nouvel essai, les soumissions précédentes
  # sont relues : l'une d'elles a pu aboutir entre-temps.
  verdict=""
  submissions=()
  for attempt in 1 2 3; do
    xcrun notarytool submit "$dmg" "${notary[@]}" --wait --timeout 12m --output-format json > "$out/notarisation.json" || true
    verdict=$(plutil -extract status raw -o - "$out/notarisation.json" 2>/dev/null || true)
    submission=$(plutil -extract id raw -o - "$out/notarisation.json" 2>/dev/null || true)
    [[ -n "$submission" ]] && submissions+=("$submission")
    [[ "$verdict" == "Accepted" || "$verdict" == "Invalid" || "$verdict" == "Rejected" ]] && break
    for previous in "${submissions[@]}"; do
      earlier=$(xcrun notarytool info "$previous" "${notary[@]}" --output-format json 2>/dev/null \
        | plutil -extract status raw -o - - 2>/dev/null || true)
      if [[ "$earlier" == "Accepted" ]]; then
        verdict=Accepted
        break 2
      fi
    done
    print "Notarisation sans réponse (essai $attempt, ${verdict:-aucun statut}) : nouvelle soumission."
  done
  if [[ "$verdict" != "Accepted" ]]; then
    submission=$(plutil -extract id raw -o - "$out/notarisation.json" 2>/dev/null || true)
    if [[ -n "$submission" ]]; then
      xcrun notarytool log "$submission" "${notary[@]}" "$out/notarisation-journal.json" || true
    fi
    fail "notarisation refusée (${verdict:-sans réponse}) : voir $out/notarisation.json et $out/notarisation-journal.json."
  fi
  xcrun stapler staple "$dmg"
  spctl --assess --type open --context context:primary-signature --verbose=2 "$dmg"
fi

step "Relecture du disque monté"
require_disk_image "$dmg" "$version" "$team"
digest=$(shasum -a 256 "$dmg" | cut -d ' ' -f 1)
printf 'App : %.1f Mo ; disque : %.1f Mo ; symboles : %s\n' \
  $(( $(du -sk "$app" | cut -f 1) * 1024 / 1e6 )) $(( $(stat -f %z "$dmg") / 1e6 )) "$symbols"
if (( rehearsal )); then
  step "Répétition réussie : rien n'a été publié"
  print "Disque : $PWD/$dmg"
  print "Étiquette sur GitHub : $label"
  exit 0
fi

step "Release GitHub $tag"
release_args=(--title "Wispad $version" --target "$commit")
if [[ -n "$notes_file" ]]; then
  # Notes du mainteneur, telles quelles : l'empreinte du dmg est affichée par GitHub à côté du fichier, et l'app
  # vérifie celle que l'API annonce.
  release_args+=(--notes-file "$notes_file")
else
  release_args+=(--generate-notes)
fi
if [[ "${WISPAD_RELEASE_DRAFT:-}" == 1 ]]; then
  release_args+=(--draft)
fi
gh release create "$tag" "$dmg#$label" "${release_args[@]}"
require_published_digest "$tag" "$digest"
print "Release $tag : $(gh release view "$tag" --json url --jq .url)"
print "SHA-256 de Wispad.dmg : $digest"

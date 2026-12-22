#!/bin/zsh
# Contrôles de check.sh et de release.sh, à part pour être essayés sans rien publier, signer ni monter
# (ReleaseChecksTests).

fail() { print -u2 "${ZSH_ARGZERO:t} : $1"; exit 1 }
# Le ticket d'Apple peut mettre quelques secondes à être visible de Gatekeeper.
gatekeeper_pause=20

# La vérification GitHub de ce commit de main est verte. Absente, en cours ou annulée (un envoi plus récent l'a
# remplacée), elle ne dit rien du commit : on ne publie pas non plus.
require_green_ci() {
  local commit="$1" runs conclusion
  runs=$(gh run list --commit "$commit" --branch main --event push --workflow ci.yml --limit 1 --json conclusion) \
    || fail "vérification GitHub illisible : réessaie (gh auth status)."
  conclusion=$(plutil -extract 0.conclusion raw -o - - <<< "$runs" 2>/dev/null) || conclusion="absente"
  [[ "$conclusion" == success ]] \
    || fail "la vérification GitHub de ${commit:0:7} n'est pas verte (${conclusion:-en cours}) : attends-la ou relance-la."
}

# Plantage du compilateur dans un journal : sa trace nomme le fichier et la déclaration en cause. Une tabulation suit ses
# numéros ; une liste numérotée, dans un texte d'essai, a une espace.
compiler_crash() { grep -E $'Stack dump|Please submit|^[0-9]+\\.\t' "$1" | head -40 || true }

# Types déclarés sous « #if DEBUG » : la liste se lit dans les sources, et suit donc le code.
development_types() {
  awk '
    FNR == 1 { depth = debug = 0 }
    /^[[:space:]]*#if/ { depth++; if (!debug && /#if DEBUG[[:space:]]*$/) debug = depth; next }
    /^[[:space:]]*#else/ { if (debug == depth) debug = 0; next }
    /^[[:space:]]*#endif/ { if (debug == depth) debug = 0; depth--; next }
    debug && match($0, /^([a-zA-Z@]+ )*(enum|struct|class|actor) [A-Za-z0-9_]+/) {
      count = split(substr($0, 1, RLENGTH), words, " "); print words[count]
    }
  ' Sources/**/*.swift | sort -u
}

# Aucun outil de développement dans la version Release. Se lit avant l'allègement : sans symboles, il n'y aurait plus
# rien à trouver. AppModel, toujours présent, sert de témoin.
require_no_development_tools() {
  local binary="$1" type found
  local -a types names
  types=(${(f)"$(development_types)"})
  (( $#types )) || fail "aucun type sous « #if DEBUG » dans Sources : ce contrôle ne vérifierait rien."
  # Swift écrit un nom précédé de sa longueur : 8AppModel.
  for type in AppModel $types; do names+=("$#type$type"); done
  found=$(nm "$binary" 2>/dev/null | grep -oE "${(j:|:)names}" | sort -u) || true
  [[ $'\n'"$found"$'\n' == *$'\n8AppModel\n'* ]] || fail "symboles illisibles : outils de développement non vérifiés."
  found="${(j:, :)${(f)found}:#8AppModel}"
  [[ -z "$found" ]] || fail "outils de développement dans la version Release : $found."
}

# Ressources sans lesquelles l'app s'ouvrirait, mais avec une icône vide, dans la mauvaise langue ou sans les licences de
# ce qu'elle contient.
require_app_resources() {
  local resources="$1/Contents/Resources" catalog language
  # L'icône ne vient que d'AppIcon.icon : Xcode doit en avoir tiré aussi les images de macOS 14 et 15.
  [[ -s "$resources/AppIcon.icns" ]] || fail "AppIcon.icns absent de l'app."
  catalog=$(xcrun assetutil --info "$resources/Assets.car" 2>/dev/null) || fail "catalogue d'images illisible."
  [[ "$catalog" == *'"Icon Image"'* ]] || fail "icône de macOS 14 et 15 absente du catalogue d'images."
  [[ "$catalog" == *'"IconImageStack"'* ]] || fail "icône de macOS 26 absente du catalogue d'images."
  # Français pour un Mac en français, anglais pour tous les autres (french-strings.py).
  [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleDevelopmentRegion' "$1/Contents/Info.plist" 2>/dev/null)" == en ]] \
    || fail "l'anglais n'est pas la langue par défaut de l'app."
  for language in fr en; do
    [[ -s "$resources/$language.lproj/Localizable.strings" ]] || fail "textes « $language » absents de l'app."
  done
  [[ -s "$resources/THIRD-PARTY-NOTICES.md" ]] || fail "licences absentes de l'app."
}

# Aucun fichier de l'app ne garde le dossier personnel de qui la construit. La table des symboles le contenait des
# centaines de fois, avec le nom du compte.
require_no_home_folder() {
  local app="$1" found
  found=$(LC_ALL=C grep -rlaF -- "$HOME/" "$app") || return 0
  fail "chemin personnel de ce Mac dans ${${(j:, :)${(f)found}}//$app\//}."
}

# Chaque binaire de l'app, moteur de voix compris : les deux processeurs, l'équipe attendue, le runtime renforcé et
# l'horodatage d'Apple. Un seul oublié fait refuser la notarisation, ou empêche l'app de s'ouvrir.
# Équipe « - » : répétition signée localement, où seuls les processeurs se vérifient.
require_release_code() {
  local app="$1" team="$2" file name archs details count=0
  for file in "$app"/Contents/**/*(.N); do
    archs=$(lipo -archs "$file" 2>/dev/null) || continue
    count=$((count + 1))
    name="${file#$app/}"
    [[ " $archs " == *" arm64 "* && " $archs " == *" x86_64 "* ]] || fail "$name : non universel ($archs)."
    [[ "$team" != - ]] || continue
    details=$(codesign -dvv "$file" 2>&1) || fail "$name : signature illisible."
    [[ "$details" == *"Authority=Developer ID Application"* ]] || fail "$name : pas signé par un certificat Developer ID Application."
    [[ "$details" == *"TeamIdentifier=$team"* ]] || fail "$name : pas signé par l'équipe WISPAD_TEAM_ID."
    [[ "$details" == *"runtime)"* ]] || fail "$name : runtime renforcé absent."
    [[ "$details" == *$'\n'"Timestamp="* ]] || fail "$name : horodatage d'Apple absent."
  done
  (( count > 0 )) || fail "aucun binaire dans $app."
}

# Le disque tel qu'on le téléchargera : ticket agrafé, puis monté (lecture seule, invisible dans le Finder), relu et
# toujours démonté.
require_disk_image() {
  local dmg="$1" version="$2" team="$3" mount code=0
  [[ "$team" == - ]] || xcrun stapler validate "$dmg" || fail "ticket de notarisation absent du disque."
  mount=$(mktemp -d)
  hdiutil attach -readonly -nobrowse -noautoopen -quiet -mountpoint "$mount" "$dmg" || fail "le disque ne se monte pas."
  # Sous-shell : un contrôle raté n'en sort qu'après le démontage. `set -e` n'y joue plus, chacun appelle `fail`.
  ( require_mounted_app "$mount" "$version" "$team" ) || code=1
  hdiutil detach -quiet "$mount" || hdiutil detach -force -quiet "$mount" || print -u2 "release.sh : disque resté monté."
  rmdir "$mount" 2>/dev/null || true
  (( code == 0 )) || exit 1
}

require_mounted_app() {
  local app="$1/Wispad.app" version="$2" team="$3" plist binary
  plist="$app/Contents/Info.plist"
  binary="$app/Contents/MacOS/Wispad"
  [[ -x "$binary" ]] || fail "Wispad.app absent du disque."
  [[ "$(readlink "$1/Applications")" == /Applications ]] || fail "lien vers Applications absent du disque."
  [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$plist" 2>/dev/null)" == "$version" ]] \
    || fail "l'app du disque n'est pas la $version."
  [[ "$(/usr/libexec/PlistBuddy -c 'Print :WispadRelease' "$plist" 2>/dev/null)" == true ]] \
    || fail "clé WispadRelease absente de l'app du disque."
  codesign --verify --deep --strict "$app" || fail "signature de l'app du disque refusée."
  require_release_code "$app" "$team"
  if [[ "$team" != - ]]; then
    spctl --assess --type execute "$app" || { sleep $gatekeeper_pause; spctl --assess --type execute "$app" } \
      || fail "macOS refuserait d'ouvrir l'app du disque."
  fi
  # Lancé pour de vrai, sans rien ouvrir (AppMain) : un moteur absent ou mal signé l'arrête avant son premier code.
  [[ "$("$binary" --version 2>/dev/null)" == "$version" ]] || fail "l'app du disque ne démarre pas."
  if arch -x86_64 /usr/bin/true 2>/dev/null; then
    [[ "$(arch -x86_64 "$binary" --version 2>/dev/null)" == "$version" ]] || fail "l'app du disque ne démarre pas sur un Mac Intel."
  else
    print "Rosetta absent : démarrage sur un Mac Intel non essayé."
  fi
}

# GitHub annonce l'empreinte du fichier contrôlé : celle que l'app compare à son téléchargement.
require_published_digest() {
  local tag="$1" digest="$2" published
  published=$(gh release view "$tag" --json assets --jq '.assets[] | select(.name == "Wispad.dmg") | .digest') || published=""
  [[ "$published" == "sha256:$digest" ]] \
    || fail "$tag est publiée, mais GitHub n'annonce pas l'empreinte du disque contrôlé (${published:-aucune}) : vérifie-la."
}

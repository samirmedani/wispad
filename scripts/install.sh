#!/bin/zsh
# Compile Wispad en Release (optimisé) et l'installe dans /Applications : c'est l'app de tous les jours.
# Même identifiant et même signature que l'app remplacée (local-signature.sh) : ses autorisations (micro, accessibilité)
# la suivent. La copie de développement, à côté, se fait avec scripts/build.sh.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/local-signature.sh
DEST="${WISPAD_DEST:-/Applications/Wispad.app}"
BUILT="build/DerivedData/Build/Products/Release/Wispad.app"
# Garde-fou : on ne remplace jamais autre chose qu'un paquet .app (pas /Applications tout entier).
[[ "$DEST" == *.app && "$(basename "$DEST")" != ".app" ]] || { echo "WISPAD_DEST doit désigner un paquet .app : $DEST" >&2; exit 1; }

xcodegen generate
xcodebuild -project Wispad.xcodeproj -scheme Wispad -configuration Release \
    -destination 'platform=macOS' -derivedDataPath build/DerivedData ARCHS=arm64 build

# Copie complète et signée à côté d'abord : si l'une ou l'autre échoue, l'app installée reste intacte.
STAGED="${DEST%.app}.nouveau.app"
trap 'rm -rf "$STAGED"' EXIT
rm -rf "$STAGED"
ditto "$BUILT" "$STAGED"
sign_like_installed "$STAGED" "$DEST"

# Wispad se ferme proprement (son du Mac rétabli, dictée en cours annulée) avant d'être remplacé. « Wispad Dev » reste
# ouvert : le nom du processus est le même, pas celui du paquet.
running='/Wispad\.app/Contents/MacOS/Wispad'
osascript -e 'tell application id "com.yatofix.wispad" to quit' 2>/dev/null || true
for _ in {1..20}; do pgrep -qf "$running" || break; sleep 0.25; done
pkill -f "$running" 2>/dev/null || true

rm -rf "$DEST"
mv "$STAGED" "$DEST"
# LaunchServices met parfois un instant à voir la nouvelle copie.
for _ in 1 2 3; do
    if open -g "$DEST" --args --background; then
        echo "Wispad installé : $DEST"
        exit 0
    fi
    sleep 2
done
echo "Wispad est installé dans $DEST mais ne s'est pas lancé : ouvre-le à la main." >&2
exit 1

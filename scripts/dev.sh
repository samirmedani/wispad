#!/bin/zsh
# Boucle de développement rapide (incrémentale) : compile en Debug sur l'architecture active
# (sans relancer xcodegen si project.yml n'a pas changé) et, avec --install, remplace
# /Applications/Wispad.app en gardant sa signature (local-signature.sh), donc ses autorisations macOS
# (micro, accessibilité).
#   scripts/dev.sh                    compile « Wispad Dev », la copie de développement (sans toucher à l'app installée)
#   scripts/dev.sh --install          compile en Debug, signe et relance /Applications/Wispad.app
#   scripts/dev.sh --install --show   idem et ouvre la fenêtre
#   scripts/dev.sh --install --watch  surveille Sources/ et met à jour automatiquement à chaque sauvegarde
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/local-signature.sh

INSTALL=0
SHOW=0
WATCH=0
for arg in "$@"; do
  case "$arg" in
    --install) INSTALL=1 ;;
    --show) SHOW=1 ;;
    --watch) WATCH=1 ;;
    *) echo "Usage : scripts/dev.sh [--install] [--show] [--watch]" >&2; exit 2 ;;
  esac
done

DEST="${WISPAD_DEST:-/Applications/Wispad.app}"
BUILT="build/DerivedData/Build/Products/Debug/Wispad Dev.app"
# Installée, la copie prend la place, le nom et l'identifiant de Wispad (project.yml, configuration Debug).
identity_settings=()
if [[ $INSTALL -eq 1 ]]; then
  BUILT="build/DerivedData/Build/Products/Debug/Wispad.app"
  identity_settings=(PRODUCT_BUNDLE_IDENTIFIER=com.yatofix.wispad WRAPPER_NAME=Wispad.app)
fi

rebuild() {
  local t0=$SECONDS
  if [[ ! -f Wispad.xcodeproj/project.pbxproj || project.yml -nt Wispad.xcodeproj/project.pbxproj ]]; then
    xcodegen generate --quiet
  fi

  local log=$(mktemp -t wispad-dev-build)
  if ! xcodebuild -project Wispad.xcodeproj -scheme Wispad -configuration Debug \
    -destination 'platform=macOS' -derivedDataPath build/DerivedData \
    ONLY_ACTIVE_ARCH=YES "${identity_settings[@]}" build > "$log" 2>&1; then
    grep -E "error:|BUILD FAILED" "$log" | head -30 >&2
    rm -f "$log"
    return 1
  fi
  rm -f "$log"
  [[ -d "$BUILT" ]] || { echo "Build Debug introuvable : $BUILT" >&2; return 1; }

  if [[ $INSTALL -eq 0 ]]; then
    echo "Build Debug prêt en $((SECONDS - t0)) s ($BUILT)"
    return 0
  fi

  [[ "$DEST" == *.app && "$(basename "$DEST")" != ".app" ]] || { echo "WISPAD_DEST invalide : $DEST" >&2; return 1; }
  local staged="${DEST%.app}.dev.app"
  rm -rf "$staged"
  ditto "$BUILT" "$staged"
  if ! sign_like_installed "$staged" "$DEST"; then
    rm -rf "$staged"
    return 1
  fi

  local running='/Wispad\.app/Contents/MacOS/Wispad'
  osascript -e 'tell application id "com.yatofix.wispad" to quit' 2>/dev/null || true
  for _ in {1..16}; do pgrep -qf "$running" || break; sleep 0.15; done
  pkill -f "$running" 2>/dev/null || true

  rm -rf "$DEST"
  mv "$staged" "$DEST"

  if [[ $SHOW -eq 1 ]]; then
    open "$DEST"
  else
    open -g "$DEST" --args --background
  fi
  echo "Wispad dev installé et relancé en $((SECONDS - t0)) s ($DEST)"
}

rebuild

if [[ $WATCH -eq 1 ]]; then
  echo "Surveillance de Sources/ (Ctrl+C pour arrêter)…"
  last_sig=$(find Sources -type f \( -name '*.swift' -o -name '*.xcstrings' \) -exec stat -f '%m %N' {} + | shasum)
  while true; do
    sleep 1
    sig=$(find Sources -type f \( -name '*.swift' -o -name '*.xcstrings' \) -exec stat -f '%m %N' {} + | shasum)
    if [[ "$sig" != "$last_sig" ]]; then
      last_sig="$sig"
      echo "Modification détectée, recompilation…"
      rebuild || true
    fi
  done
fi

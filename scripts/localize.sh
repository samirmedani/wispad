#!/bin/zsh
# Traductions de l'interface (français d'origine, anglais).
#   scripts/localize.sh export [dossier]   extrait tous les textes dans <dossier>/en.xcloc (XLIFF à traduire)
#   scripts/localize.sh import [dossier]   réintègre <dossier>/en.xcloc traduit dans les catalogues
#   scripts/localize.sh check              liste les textes sans traduction anglaise, et ceux du code absents du catalogue
#                                          (code de sortie 1 s'il y en a)
# Les textes s'écrivent en français dans le code : littéral SwiftUI, ou String(localized:) pour un texte construit.
set -euo pipefail
cd "$(dirname "$0")/.."
command=${1:-check}
folder=${2:-build/localizations}
case "$command" in
  export)
    xcodegen generate --quiet
    rm -rf "$folder"
    xcodebuild -exportLocalizations -project Wispad.xcodeproj -scheme Wispad -localizationPath "$folder" \
      -exportLanguage en -derivedDataPath build/DerivedData >/dev/null
    echo "À traduire : $folder/en.xcloc/Localized Contents/en.xliff"
    ;;
  import)
    xcodebuild -importLocalizations -project Wispad.xcodeproj -localizationPath "$folder/en.xcloc" >/dev/null
    echo "Traductions intégrées."
    "$0" check
    ;;
  check)
    extracted=$(mktemp -d)
    trap 'rm -rf "$extracted"' EXIT
    xcrun xcstringstool extract Sources/Wispad/**/*.swift --modern-localizable-strings --SwiftUI --output-directory "$extracted" >/dev/null
    python3 - "$extracted" Sources/Wispad/Localizable.xcstrings Sources/Wispad/InfoPlist.xcstrings <<'PY'
import glob, json, re, sys
missing = []
# Un texte neuf n'entre au catalogue qu'à l'export : sans cette comparaison, il s'afficherait en français partout. L'outil
# ne connaît pas le type des valeurs insérées, « %arg » vaut donc « %@ » comme « %lld ».
bare = lambda key: re.sub(r"%(\d+\$)?(@|lld|arg|lf|ld|d)", "%", key)
known = {bare(key) for key in json.load(open(sys.argv[2]))["strings"]}
for path in glob.glob(sys.argv[1] + "/*.stringsdata"):
    for entries in json.load(open(path))["tables"].values():
        missing += [f"absent du catalogue (localize.sh export) : {entry['key']}" for entry in entries if bare(entry["key"]) not in known]
for path in sys.argv[2:]:
    strings = json.load(open(path))["strings"]
    for key, value in strings.items():
        if value.get("shouldTranslate") is False:
            continue
        english = value.get("localizations", {}).get("en", {}).get("stringUnit", {})
        if english.get("state") != "translated" or not english.get("value"):
            missing.append(f"{path}: {key}")
print("\n".join(missing) if missing else "Tous les textes ont leur traduction anglaise.")
sys.exit(1 if missing else 0)
PY
    ;;
  *)
    print -u2 "Usage : scripts/localize.sh export|import|check [dossier]"
    exit 2
    ;;
esac

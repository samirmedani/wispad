#!/bin/zsh
# Images de tous les écrans, sans ouvrir de fenêtre, dans la langue voulue. Elles servent au site et au README.
#   scripts/screens.sh [fr|en] [dossier] [filtre de tests]     par défaut : fr, build/screens/fr, tous les écrans
# Un test lancé par `swift test` n'a ni les textes traduits ni l'icône de l'app. Le lanceur de tests est donc copié dans un
# petit paquet qui les contient.
set -euo pipefail
cd "$(dirname "$0")/.."
language=${1:-fr}
folder=${2:-build/screens/$language}
filter=${3:-SnapshotTests}
[[ "$language" == (fr|en) ]] || { print -u2 "Usage : scripts/screens.sh [fr|en] [dossier] [filtre]"; exit 2 }

swift build --build-tests 2>&1 | grep -E "error:|Compiling|Build complete" | tail -3
products=$(swift build --show-bin-path)
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
contents="$stage/Wispad.app/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources" "$folder"
cp "$(xcrun --find swift | xargs dirname)/../libexec/swift/pm/swiftpm-testing-helper" "$contents/MacOS/Wispad"
codesign --force --sign - "$contents/MacOS/Wispad" 2>/dev/null
xcrun xcstringstool compile Sources/Wispad/Localizable.xcstrings --output-directory "$contents/Resources"
python3 scripts/french-strings.py Sources/Wispad/Localizable.xcstrings "$contents/Resources"
xcrun actool Sources/Wispad/AppIcon.icon Sources/Wispad/Assets.xcassets --compile "$contents/Resources" --app-icon AppIcon --platform macosx \
  --minimum-deployment-target 14.0 --output-partial-info-plist "$stage/icon.plist" >/dev/null
cat > "$contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.yatofix.wispad.screens</string>
<key>CFBundleName</key><string>Wispad</string>
<key>CFBundleExecutable</key><string>Wispad</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleDevelopmentRegion</key><string>en</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundleIconName</key><string>AppIcon</string>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST
locale=$([[ $language == en ]] && print en_US || print fr_FR)
platform="$(xcrun --show-sdk-platform-path)/Developer"
tests="$products/WispadAppTests.xctest/Contents/MacOS/WispadAppTests"
WISPAD_APERCU="${folder:a}" WISPAD_APERCU_LANGUE=$language \
DYLD_FRAMEWORK_PATH="$products:$platform/Library/Frameworks" DYLD_LIBRARY_PATH="$platform/usr/lib" \
  "$contents/MacOS/Wispad" --test-bundle-path "$tests" --testing-library swift-testing --filter "$filter" --no-parallel \
  -AppleLanguages "($language)" -AppleLocale "$locale" 2>&1 | grep -E "✘|Test run with|rror" || true
print "Images : $folder"

#!/bin/zsh
# Compile la copie de développement, « Wispad Dev » : son identifiant, ses autorisations, ses réglages et ses données ne
# touchent pas à l'app installée (AppIdentity). Aucun compte Apple nécessaire.
set -euo pipefail
cd "$(dirname "$0")/.."
xcodegen generate
xcodebuild -project Wispad.xcodeproj -scheme Wispad -configuration Debug -destination 'platform=macOS' -derivedDataPath build/DerivedData build
print 'Pour l’ouvrir : open "build/DerivedData/Build/Products/Debug/Wispad Dev.app"'

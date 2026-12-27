#!/bin/zsh
# Vérification complète avant un commit important ou une livraison, sans réseau ni fenêtre :
# tests locaux, traductions anglaises complètes, puis compilation de la version Release.
#   scripts/check.sh            tout
#   scripts/check.sh --fast     tests et traductions, sans la compilation Release
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/release-checks.sh
step() { print -P "%B== $1%b" }

step "Réseau : une seule session, sans trace sur le disque"
if grep -rnE 'URLSession\.shared|URLSessionConfiguration\.(default|ephemeral)' Sources --include='*.swift' | grep -v '^Sources/WispadCore/Support/Network.swift:'; then
  print -u2 "Passe par Network.session ou Network.configuration() : les autres sessions gardent clés et textes sur le disque."
  exit 1
fi

step "Dépôt : aucun chemin de machine"
# Même recherche que GitHub (.github/workflows/ci.yml), fichiers pas encore indexés compris.
if git grep --untracked -nE '/(Users|home)/[A-Za-z0-9._-]+/' -- . ':!.github/workflows/'; then
  print -u2 "Dossier d'un compte cité dans le dépôt : GitHub refuserait la pull request. Invente un autre chemin."
  exit 1
fi

step "Tests locaux"
test_log=$(mktemp -t wispad-tests)
trap 'rm -f "$test_log"' EXIT
# Ces suites mesurent des durées réelles. Lancées avec les 1 500 autres sur une machine GitHub, elles attendaient leur
# tour et dépassaient leurs limites sans aucun défaut (15 et 16 décembre 2026) : elles passent seules, l'une après l'autre.
# Les images des écrans, elles, retiennent le fil principal et feraient attendre les autres.
timed='SpeechNetworkAndConsensusTests|WelcomePollTests|CorrectionBudgetTests|SnapshotTests'
run_tests() {
  # Les trois cœurs d'une machine GitHub ne suivent pas : là-bas, tout passe l'un après l'autre (22 décembre 2026).
  if [[ -n "${CI:-}" ]]; then
    scripts/test.sh --no-parallel
  else
    scripts/test.sh --skip "$timed" && scripts/test.sh --no-parallel --filter "$timed"
  fi
}
if ! run_tests > "$test_log" 2>&1; then
  grep -E "Test run with|tests skipped|error:|✘" "$test_log" | sort -u
  compiler_crash "$test_log"
  exit 1
fi
grep -E "Test run with|tests skipped|error:|✘" "$test_log" | sort -u

step "Traductions"
scripts/localize.sh check

if [[ "${1:-}" != "--fast" ]]; then
  step "Compilation Release (sans outils de développement, avec ses ressources)"
  xcodegen generate --quiet
  xcodebuild -project Wispad.xcodeproj -scheme Wispad -configuration Release -destination 'platform=macOS' \
    -derivedDataPath build/DerivedData ARCHS=arm64 build 2>&1 | grep -E "error:|warning:|BUILD (SUCCEEDED|FAILED)" | sort -u
  app=build/DerivedData/Build/Products/Release/Wispad.app
  require_no_development_tools "$app/Contents/MacOS/Wispad"
  require_app_resources "$app"
fi
step "Tout est vert."

#!/bin/bash
# Fait venir de macOS les mots français et anglais dont les tests du texte ont besoin (macOS les télécharge à la demande).
# Un programme demande et reste ouvert : le fermer annulerait le téléchargement. D'autres, neufs à chaque fois, regardent :
# celui qui a vu une langue absente la croit absente jusqu'à sa fin.
set -euo pipefail
work=$(mktemp -d -t wispad-langues)
asker=
trap 'if [ -n "$asker" ]; then kill "$asker" 2>/dev/null || true; fi; rm -rf "$work"' EXIT
cat > "$work/langues.swift" <<'SWIFT'
import Foundation
import NaturalLanguage

let languages = [NLLanguage.french, .english]
if CommandLine.arguments.contains("demande") {
    for language in languages { NLTagger.requestAssets(for: language, tagScheme: .lemma) { _, _ in } }
    Thread.sleep(forTimeInterval: 60)
    exit(0)
}
exit(languages.allSatisfy { NLTagger.availableTagSchemes(for: .word, language: $0).contains(.lemma) } ? 0 : 1)
SWIFT
swiftc "$work/langues.swift" -o "$work/langues"
for _ in $(seq 150); do
  if "$work/langues"; then
    echo "Mots français et anglais présents."
    exit 0
  fi
  if [ -z "$asker" ] || ! kill -0 "$asker" 2>/dev/null; then
    "$work/langues" demande &
    asker=$!
  fi
  sleep 2
done
echo "macOS n'a pas livré les mots français ou anglais." >&2
exit 1

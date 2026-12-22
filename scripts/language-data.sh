#!/bin/bash
# Fait venir de macOS les mots français et anglais dont les tests du texte ont besoin (macOS les télécharge à la demande).
# Un programme neuf à chaque essai : celui qui a vu une langue absente la croit absente jusqu'à sa fin.
set -euo pipefail
work=$(mktemp -d -t wispad-langues)
trap 'rm -rf "$work"' EXIT
cat > "$work/langues.swift" <<'SWIFT'
import Foundation
import NaturalLanguage

let missing = [NLLanguage.french, .english].filter { !NLTagger.availableTagSchemes(for: .word, language: $0).contains(.lemma) }
if missing.isEmpty { exit(0) }
for language in missing { NLTagger.requestAssets(for: language, tagScheme: .lemma) { _, _ in } }
Thread.sleep(forTimeInterval: 4)
exit(1)
SWIFT
swiftc "$work/langues.swift" -o "$work/langues"
for _ in $(seq 60); do
  if "$work/langues"; then
    echo "Mots français et anglais présents."
    exit 0
  fi
done
echo "macOS n'a pas livré les mots français ou anglais." >&2
exit 1

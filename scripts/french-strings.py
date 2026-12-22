#!/usr/bin/env python3
"""Phase de compilation Xcode (project.yml) : écrit les textes français dans l'app (fr.lproj).

Le français est la langue du code : Xcode ne produit que en.lproj. La langue par défaut de l'app (Info.plist) étant
l'anglais, pour qu'un Mac en allemand ou en espagnol n'affiche pas du français, un Mac en français a besoin de sa
propre table. Elle est complète, pour ne pas dépendre de ce que chaque macOS fait d'un texte absent.

  scripts/french-strings.py <catalogue.xcstrings>… <dossier de ressources>
"""
import json, os, plistlib, sys

*catalogs, resources = sys.argv[1:]
folder = os.path.join(resources, "fr.lproj")
os.makedirs(folder, exist_ok=True)
for path in catalogs:
    with open(path, encoding="utf-8") as file:
        strings = json.load(file)["strings"]
    # Sans texte français à part, la clé est le texte.
    table = {key: entry.get("localizations", {}).get("fr", {}).get("stringUnit", {}).get("value", key)
             for key, entry in strings.items()}
    name = os.path.splitext(os.path.basename(path))[0]
    with open(os.path.join(folder, name + ".strings"), "wb") as file:
        plistlib.dump(table, file, fmt=plistlib.FMT_BINARY)

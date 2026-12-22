#!/bin/zsh
# Signature d'une app construite ici (install.sh, dev.sh), à part pour être essayée sans trousseau ni app installée
# (LocalSignatureTests).
#
# macOS attache l'accès au micro et aux autres apps à la signature de Wispad. Remplacée par une copie signée autrement,
# l'app le perd : le raccourci ne répond plus, et rien ne se colle.

# Empreinte du certificat à employer : celui de l'app installée, sinon un « Developer ID Application » du trousseau.
# WISPAD_DEV_SIGN en impose un autre. Vide sans certificat : l'app garde la signature donnée par Xcode (Signing.xcconfig).
signing_identity() {
  local installed="$1" signer
  if [[ -n "${WISPAD_DEV_SIGN:-}" ]]; then
    print -r -- "$WISPAD_DEV_SIGN"
    return
  fi
  signer=$(codesign -dvv "$installed" 2>&1 | sed -n 's/^Authority=//p' | head -n 1) || true
  security find-identity -v -p codesigning 2>/dev/null | SIGNER="$signer" awk -F'"' '
    NF < 3 { next }
    { split($1, words, " ") }
    $2 == ENVIRON["SIGNER"] && !same { same = words[2] }
    $2 ~ /^Developer ID Application:/ && !other { other = words[2] }
    END { print same ? same : other }
  ' || true
}

# Code imbriqué d'abord (moteur de voix) : le runtime renforcé refuse une bibliothèque d'une autre équipe. Signée sans
# compte (« - »), l'app n'en a pas du tout, et ne démarrerait pas avec lui.
sign_app() {
  local app="$1" identity="$2" nested
  local -a sign=(codesign --force --timestamp=none --sign "$identity")
  if [[ "$identity" != - ]]; then sign+=(--options runtime); fi
  for nested in "$app"/Contents/MacOS/*.dylib(N) "$app"/Contents/Frameworks/*(N); do
    "${sign[@]}" "$nested" || return 1
  done
  "${sign[@]}" --entitlements Sources/Wispad/Wispad.entitlements "$app"
}

# Signe la copie qui va remplacer l'app installée, ou s'arrête avant que celle-ci soit touchée.
sign_like_installed() {
  local app="$1" installed="$2" identity requirement
  identity=$(signing_identity "$installed")
  if [[ -n "$identity" ]]; then sign_app "$app" "$identity" || return 1; fi
  codesign --verify --deep --strict "$app" || return 1
  # L'exigence que macOS garde avec chaque autorisation. Une app signée sans compte n'en a pas d'autre que son contenu.
  requirement=$(codesign -d -r- "$installed" 2>/dev/null | sed -n 's/^designated => //p') || true
  if [[ -n "$requirement" ]] && ! codesign --verify -R="$requirement" "$app" 2>/dev/null; then
    print -u2 "Rien n'a changé : le certificat de l'app installée n'est pas dans ton trousseau. Remplacée par cette copie,"
    print -u2 "elle perdrait l'accès au micro et aux autres apps. Mets-la d'abord à la Corbeille, ou choisis un autre"
    print -u2 "emplacement avec WISPAD_DEST."
    return 1
  fi
  if [[ "$(codesign -dvv "$app" 2>&1)" == *"Signature=adhoc"* ]]; then
    print "Signée sans compte Apple : macOS redemandera les autorisations à chaque installation (CONTRIBUTING.md)."
  fi
}

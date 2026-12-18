#!/bin/bash
# Legt einmalig das selbst signierte Codesignatur-Zertifikat "Lotse Dev" im Login-Schlüsselbund an.
set -euo pipefail

if security find-identity -p codesigning | grep -q '"Lotse Dev"'; then
  echo "Die Identität \"Lotse Dev\" existiert schon. Nichts zu tun."
  echo "Neu anlegen würde die erteilten Rechte (Bedienungshilfen usw.) entwerten."
  exit 0
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -subj "/CN=Lotse Dev" \
  -addext "keyUsage=critical,digitalSignature" -addext "extendedKeyUsage=critical,codeSigning" \
  -keyout "$TMP/key.pem" -out "$TMP/cert.pem"
/usr/bin/openssl pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" -out "$TMP/lotse.p12" -passout pass:lotse
security import "$TMP/lotse.p12" -k ~/Library/Keychains/login.keychain-db -P lotse -T /usr/bin/codesign

if ! security find-identity -p codesigning | grep -q '"Lotse Dev"'; then
  cat >&2 <<'MSG'
Das Zertifikat wurde importiert, aber codesign hält die Identität nicht für gültig.
Lege es stattdessen von Hand an: Schlüsselbundverwaltung -> Menü "Schlüsselbundverwaltung"
-> Zertifikatsassistent -> Zertifikat erstellen. Name "Lotse Dev", Identitätstyp
"Selbstsigniertes Root-Zertifikat", Zertifikatstyp "Codesignatur". Danach erneut `make cert` prüfen.
MSG
  exit 1
fi
echo "Identität \"Lotse Dev\" angelegt."

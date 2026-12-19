#!/bin/bash
# Optional, for people who rebuild Copista often.
#
# Creates a self-signed code-signing certificate, "Copista Local Signing", in your login keychain
# and tells the build to use it. macOS then ties the Screen Recording permission to the
# certificate instead of to one exact build, so rebuilding no longer asks for it again.
#
# Trade-off: anything signed with this certificate under Copista's identifier inherits that
# permission. The private key stays in your keychain. To undo, delete the certificate in
# Keychain Access (login > My Certificates) and remove ~/.config/copista/signing-identity.
set -euo pipefail

NAME="Copista Local Signing"
if security find-certificate -c "$NAME" >/dev/null 2>&1; then
  echo "Certificate \"$NAME\" already exists."
else
  WORK="$(mktemp -d)"
  trap 'rm -rf "${WORK:?}"' EXIT
  cat > "$WORK/cert.cnf" <<CNF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
CNF
  PASS="$(/usr/bin/openssl rand -hex 16)"
  /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -keyout "$WORK/key.pem" -out "$WORK/cert.pem" \
    -days 3650 -config "$WORK/cert.cnf" 2>/dev/null
  /usr/bin/openssl pkcs12 -export -inkey "$WORK/key.pem" -in "$WORK/cert.pem" -name "$NAME" \
    -out "$WORK/id.p12" -passout "pass:$PASS"
  security import "$WORK/id.p12" -k "$HOME/Library/Keychains/login.keychain-db" -P "$PASS" -T /usr/bin/codesign
  echo "Created certificate \"$NAME\" in your login keychain."
fi
mkdir -p "$HOME/.config/copista"
echo "$NAME" > "$HOME/.config/copista/signing-identity"
echo "Builds will now be signed with it. Run scripts/install.sh, then allow Screen Recording once more."

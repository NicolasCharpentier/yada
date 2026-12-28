#!/usr/bin/env bash
# Creates a local self-signed "Yada Dev" certificate in the login keychain, so that run-app.sh signs
# Yada.app with a stable identity (Designated Requirement based on the certificate rather than on
# the binary's cdhash). macOS then keeps the Microphone and Accessibility permissions across builds.
set -euo pipefail

IDENTITY="${YADA_SIGN_IDENTITY:-Yada Dev}"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

EXISTING="$(security find-identity -p codesigning "$KEYCHAIN" 2>/dev/null \
    | awk -v name="\"$IDENTITY\"" 'index($0, name) > 0 { print $2; exit }')"

if [ -n "$EXISTING" ]; then
    echo "$IDENTITY is already in $KEYCHAIN ($EXISTING)."
    exit 0
fi

TMPDIR_CERT="$(mktemp -d)"
trap 'rm -rf "$TMPDIR_CERT"' EXIT

cat > "$TMPDIR_CERT/cert.cnf" <<EOF
[ req ]
default_bits       = 2048
distinguished_name = req_dn
x509_extensions    = v3_codesign
prompt             = no

[ req_dn ]
CN = $IDENTITY
C  = FR

[ v3_codesign ]
basicConstraints     = critical, CA:FALSE
keyUsage             = critical, digitalSignature
extendedKeyUsage     = critical, codeSigning
subjectKeyIdentifier = hash
EOF

/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes \
    -keyout "$TMPDIR_CERT/key.pem" \
    -out "$TMPDIR_CERT/cert.pem" \
    -days 3650 \
    -config "$TMPDIR_CERT/cert.cnf" 2>/dev/null

PASS="yada-local-codesign"
/usr/bin/openssl pkcs12 -export \
    -inkey "$TMPDIR_CERT/key.pem" \
    -in "$TMPDIR_CERT/cert.pem" \
    -out "$TMPDIR_CERT/cert.p12" \
    -passout "pass:$PASS"

security import "$TMPDIR_CERT/cert.p12" \
    -k "$KEYCHAIN" \
    -P "$PASS" \
    -T /usr/bin/codesign \
    -T /usr/bin/security >/dev/null

HASH="$(security find-identity -p codesigning "$KEYCHAIN" 2>/dev/null \
    | awk -v name="\"$IDENTITY\"" 'index($0, name) > 0 { print $2; exit }')"

echo "$IDENTITY imported into $KEYCHAIN ($HASH)."
echo "On the first run of run-app.sh, click Always Allow if Keychain asks."

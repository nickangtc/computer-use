#!/usr/bin/env bash
set -euo pipefail

CERT_NAME="${1:-ComputerUse Local Sign}"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

if security find-identity -p codesigning 2>/dev/null | grep -q "\"${CERT_NAME}\""; then
  echo "Code signing identity \"${CERT_NAME}\" already exists in keychain."
  security find-identity -p codesigning | grep "\"${CERT_NAME}\"" || true
  exit 0
fi

TMPD="$(mktemp -d)"
trap 'rm -rf "$TMPD"' EXIT

cat > "$TMPD/cert.cfg" <<EOF
[req]
distinguished_name = req_distinguished_name
x509_extensions = v3_codesign
prompt = no

[req_distinguished_name]
CN = ${CERT_NAME}

[v3_codesign]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
subjectKeyIdentifier = hash
EOF

echo "==> Generating 10-year self-signed Code Signing certificate: ${CERT_NAME}..."
openssl req -x509 -newkey rsa:2048 -nodes \
  -keyout "$TMPD/key.pem" \
  -out "$TMPD/cert.pem" \
  -days 3650 \
  -config "$TMPD/cert.cfg" 2>/dev/null

# Use PBE-SHA1-3DES / SHA1 MAC for compatibility with macOS Security.framework import
openssl pkcs12 -export \
  -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES -macalg sha1 \
  -out "$TMPD/cert.p12" \
  -inkey "$TMPD/key.pem" \
  -in "$TMPD/cert.pem" \
  -passout pass:tempimport123

echo "==> Importing into ${KEYCHAIN}..."
security import "$TMPD/cert.p12" \
  -k "$KEYCHAIN" \
  -P tempimport123 \
  -T /usr/bin/codesign \
  -T /usr/bin/security

echo "==> Done! Identity installed:"
security find-identity -p codesigning | grep "\"${CERT_NAME}\"" || true
echo ""
echo "Now run ./build.sh to sign ComputerUse.app with \"${CERT_NAME}\"."

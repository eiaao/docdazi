#!/bin/bash
# For .github/workflows/desktop.yml: puts the Developer ID certificate in a keychain of its own and the notary key in
# a file, both in RUNNER_TEMP, and tells the next steps where they are. The workflow deletes both when it is done.
# Anything missing, or a certificate of another team, stops the release: nothing falls back to an unsigned build.
set -euo pipefail

missing=0
for name in MACOS_CERTIFICATE MACOS_CERTIFICATE_PASSWORD MACOS_NOTARY_KEY MACOS_NOTARY_KEY_ID MACOS_NOTARY_ISSUER DOCDAZI_TEAM_ID; do
    if [ -z "${!name:-}" ]; then echo "::error::$name is missing. See desktop/ROADMAP.md."; missing=1; fi
done
[ "$missing" = 0 ] || exit 1

umask 077
KEYCHAIN="$RUNNER_TEMP/signing.keychain-db"
CERTIFICATE="$RUNNER_TEMP/certificate.p12"
NOTARY_KEY="$RUNNER_TEMP/notary.p8"
trap 'rm -f "$CERTIFICATE"' EXIT

printf '%s' "$MACOS_NOTARY_KEY" | base64 --decode > "$NOTARY_KEY"
grep -q '^-----BEGIN PRIVATE KEY-----' "$NOTARY_KEY" || { echo "::error::MACOS_NOTARY_KEY is not a .p8 key in base64."; exit 1; }

printf '%s' "$MACOS_CERTIFICATE" | base64 --decode > "$CERTIFICATE"
password=$(openssl rand -hex 24)
security create-keychain -p "$password" "$KEYCHAIN"
security set-keychain-settings -lut 3600 "$KEYCHAIN"
security unlock-keychain -p "$password" "$KEYCHAIN"
# Without the format, a file written by a newer OpenSSL fails as if the password were wrong.
security import "$CERTIFICATE" -f pkcs12 -k "$KEYCHAIN" -P "$MACOS_CERTIFICATE_PASSWORD" -T /usr/bin/codesign
security set-key-partition-list -S apple-tool:,apple: -s -k "$password" "$KEYCHAIN" > /dev/null
security list-keychains -d user -s "$KEYCHAIN" login.keychain-db

# Only identities that are valid today are listed.
identity=$(security find-identity -v -p codesigning "$KEYCHAIN" |
    awk -v team="($DOCDAZI_TEAM_ID)\"" '/"Developer ID Application: / && index($0, team) { print $2; exit }')
[ -n "$identity" ] || { echo "::error::MACOS_CERTIFICATE has no valid Developer ID Application identity of team $DOCDAZI_TEAM_ID."; exit 1; }
{
    echo "DOCDAZI_SIGNING_IDENTITY=$identity"
    echo "ASC_API_KEY_PATH=$NOTARY_KEY"
} >> "$GITHUB_ENV"
echo "Signing as team $DOCDAZI_TEAM_ID, certificate $identity"

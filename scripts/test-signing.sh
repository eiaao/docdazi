#!/bin/bash
# Tests that signing and notarizing stop when something is missing or refused. Needs no certificate and no network:
# Apple's tools are stand-ins that answer what a test wants, in a copy of the scripts. Real keychains stay untouched.
set -euo pipefail
cd "$(dirname "$0")/.."
T=$(mktemp -d "${TMPDIR:-/tmp}/docdazi-signing.XXXXXX")
trap 'HOME="$T/home" security delete-keychain "$T/runner/signing.keychain-db" 2>/dev/null || true; rm -rf "$T"' EXIT
mkdir -p "$T/home/Library/Preferences" "$T/runner" "$T/bin" "$T/repo/dist.noindex/DocDazi.app/Contents/MacOS"
failed=0
check() { if eval "$2"; then echo "ok    $1"; else echo "FAIL  $1"; sed 's/^/      /' "$T/out"; failed=1; fi; }

# --- import-signing.sh ---
openssl req -x509 -newkey rsa:2048 -nodes -keyout "$T/key.pem" -out "$T/cert.pem" -days 2 \
    -subj "/CN=Developer ID Application: Test (TESTTEAM01)/OU=TESTTEAM01" -addext extendedKeyUsage=codeSigning 2>/dev/null
openssl pkcs12 -export -inkey "$T/key.pem" -in "$T/cert.pem" -out "$T/cert.p12" -passout pass:right 2>/dev/null
openssl pkcs8 -topk8 -nocrypt -in "$T/key.pem" -out "$T/notary.p8"
# import <NAME=value>...: all six values, then what the test changes
import() {
    HOME="$T/home" security delete-keychain "$T/runner/signing.keychain-db" 2>/dev/null || true
    rm -f "$T/runner/"*; : > "$T/github-env"
    env HOME="$T/home" RUNNER_TEMP="$T/runner" GITHUB_ENV="$T/github-env" DOCDAZI_TEAM_ID=TESTTEAM01 \
        MACOS_CERTIFICATE="$(base64 -i "$T/cert.p12")" MACOS_CERTIFICATE_PASSWORD=right \
        MACOS_NOTARY_KEY="$(base64 -i "$T/notary.p8")" MACOS_NOTARY_KEY_ID=id MACOS_NOTARY_ISSUER=issuer \
        "$@" ./scripts/import-signing.sh > "$T/out" 2>&1
}
imported() { grep -q TESTTEAM01 <<< "$(HOME="$T/home" security find-identity -p codesigning "$T/runner/signing.keychain-db")"; }
for name in MACOS_CERTIFICATE MACOS_CERTIFICATE_PASSWORD MACOS_NOTARY_KEY MACOS_NOTARY_KEY_ID MACOS_NOTARY_ISSUER DOCDAZI_TEAM_ID; do
    check "without $name nothing is imported" '! import $name= && grep -q "::error::$name is missing" "$T/out" && [ -z "$(ls "$T/runner")" ]'
done
check "a notary key that is no .p8 is refused" '! import MACOS_NOTARY_KEY=bm8= && grep -q "not a .p8" "$T/out"'
check "a wrong password is refused" '! import MACOS_CERTIFICATE_PASSWORD=wrong && ! imported'
check "a certificate Apple did not issue is imported, but not signed with" \
    '! import && imported && grep -q "no valid Developer ID" "$T/out" && [ ! -s "$T/github-env" ]'
check "the certificate file is gone afterwards" '[ ! -e "$T/runner/certificate.p12" ]'

# --- notarize-app.sh ---
cp -R scripts LICENSE Resources "$T/repo/"
rm -f "$T/repo/scripts/notarize.env"
APP="$T/repo/dist.noindex/DocDazi.app"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp /bin/ls "$APP/Contents/MacOS/DocDazi"
cat > "$T/bin/codesign" <<'STUB'
#!/bin/bash
case "$*" in
    *--sign*) echo "sign $(basename "${@: -1}")" >> "$CALLS" ;;
    -dvv*) echo "Authority=Developer ID Application: Test (TESTTEAM01)" ;;
esac
STUB
cat > "$T/bin/xcrun" <<'STUB'
#!/bin/bash
echo "$1 $2 $(basename "$3")" >> "$CALLS"
[ "$1 $2" = "notarytool submit" ] || exit 0
case "$3" in *.zip) status=$ZIP ;; *) status=$IMAGE ;; esac
printf '  id: 00000000-test\nCurrent status: %s...\n' "$status"
[ "$status" = "In Progress" ] || printf 'Processing complete\n  id: 00000000-test\n  status: %s\n' "$status"
STUB
chmod +x "$T/bin/"*
# notarize <answer for the app> <answer for the disk image> <NAME=value>...
notarize() {
    local zip="$1" image="$2"; shift 2
    : > "$T/calls"
    # Left by an earlier run: it must not pass for the result of this one.
    echo old > "$T/repo/dist.noindex/DocDazi-0.0.0-universal.dmg"
    env PATH="$T/bin:$PATH" CALLS="$T/calls" ZIP="$zip" IMAGE="$image" DOCDAZI_SKIP_BUILD=1 \
        DOCDAZI_SIGNING_IDENTITY=test ASC_KEY_ID=id ASC_ISSUER_ID=issuer ASC_API_KEY_PATH="$T/notary.p8" \
        "$@" "$T/repo/scripts/notarize-app.sh" > "$T/out" 2>&1
}
images() { find "$T/repo/dist.noindex" -name '*.dmg*' | wc -l | tr -d ' '; }
for name in DOCDAZI_SIGNING_IDENTITY ASC_KEY_ID ASC_ISSUER_ID; do
    check "without $name nothing is signed" '! notarize Accepted Accepted $name= && [ ! -s "$T/calls" ]'
done
check "without the key file nothing is signed" '! notarize Accepted Accepted ASC_API_KEY_PATH=/nowhere && [ ! -s "$T/calls" ]'
check "an app Apple refuses stops everything" \
    '! notarize Invalid Accepted && [ "$(images)" = 0 ] && ! grep -q staple "$T/calls" && grep -q "notarytool log" "$T/calls"'
check "an app without an answer in time stops everything" '! notarize "In Progress" Accepted && [ "$(images)" = 0 ]'
check "a disk image Apple refuses is not left behind" '! notarize Accepted Invalid && [ "$(images)" = 0 ]'
check "both accepted: one disk image, with the checksum of the final file" \
    'notarize Accepted Accepted && [ "$(images)" = 2 ] && (cd "$T/repo/dist.noindex" && shasum -c ./*.sha256 >/dev/null)'
cat > "$T/expected" <<'CALLS'
sign DocDazi.app
notarytool submit DocDazi.zip
stapler staple DocDazi.app
stapler validate DocDazi.app
sign DocDazi-VERSION-universal.dmg
notarytool submit DocDazi-VERSION-universal.dmg
stapler staple DocDazi-VERSION-universal.dmg
stapler validate DocDazi-VERSION-universal.dmg
CALLS
version=$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)
check "in the order Apple asks for" 'sed "s/VERSION/$version/" "$T/expected" | diff - "$T/calls" >> "$T/out"'
exit $failed

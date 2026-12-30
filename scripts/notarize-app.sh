#!/bin/bash
# Builds the app, signs it with a Developer ID, has Apple notarize it, and does the same with the disk image around it.
# DOCDAZI_SKIP_BUILD=1 takes the app that is already in dist.noindex. A step that fails leaves no disk image behind.
set -euo pipefail
cd "$(dirname "$0")/.."

# Local signing settings live in a git-ignored file so account identifiers stay out of the repository.
if [ -f scripts/notarize.env ]; then
    # shellcheck source=/dev/null
    source scripts/notarize.env
fi
export DOCDAZI_SIGNING_IDENTITY ASC_KEY_ID ASC_ISSUER_ID ASC_API_KEY_PATH

: "${DOCDAZI_SIGNING_IDENTITY:?Set DOCDAZI_SIGNING_IDENTITY to your Developer ID Application certificate name}"
: "${ASC_KEY_ID:?Set ASC_KEY_ID to your App Store Connect key ID}"
: "${ASC_ISSUER_ID:?Set ASC_ISSUER_ID to your App Store Connect issuer ID}"

KEY_PATH="${ASC_API_KEY_PATH:-$HOME/.app-store-connect/AuthKey_${ASC_KEY_ID}.p8}"
APP="dist.noindex/DocDazi.app"

if [ ! -f "$KEY_PATH" ]; then
    echo "App Store Connect key not found: $KEY_PATH" >&2
    exit 1
fi

WORK=$(mktemp -d "${TMPDIR:-/tmp}/docdazi-notarize.XXXXXX")
DONE=0
trap 'rm -rf "$WORK"; [ "$DONE" = 1 ] || rm -f dist.noindex/DocDazi-*.dmg dist.noindex/DocDazi-*.dmg.sha256' EXIT

# Only "Accepted" counts, whatever the exit code. Otherwise Apple's log says what is wrong.
notarize() {
    local key=(--key "$KEY_PATH" --key-id "$ASC_KEY_ID" --issuer "$ASC_ISSUER_ID") out="$WORK/notary.txt" id
    echo "Notarizing $(basename "$1"), SHA-256 $(shasum -a 256 "$1" | cut -d' ' -f1)"
    xcrun notarytool submit "$1" "${key[@]}" --wait --timeout 30m 2>&1 | tee "$out" || true
    if grep -q '^ *status: Accepted$' "$out"; then return; fi
    id=$(awk '$1 == "id:" { print $2; exit }' "$out")
    echo "Apple did not accept $(basename "$1"). Submission: ${id:-none}" >&2
    if [ -n "$id" ]; then xcrun notarytool log "$id" "${key[@]}" >&2 || true; fi
    exit 1
}

rm -f dist.noindex/DocDazi-*.dmg dist.noindex/DocDazi-*.dmg.sha256
if [ "${DOCDAZI_SKIP_BUILD:-0}" = 1 ]; then ./scripts/sign-app.sh "$APP"; else ./scripts/build-app.sh; fi
codesign --verify --deep --strict "$APP"

# The app carries its own ticket, so it also opens offline once it is out of the disk image.
ditto -c -k --keepParent "$APP" "$WORK/DocDazi.zip"
notarize "$WORK/DocDazi.zip"
xcrun stapler staple "$APP"
xcrun stapler validate "$APP"

DOCDAZI_SKIP_BUILD=1 ./scripts/build-dmg.sh
DMG=$(ls dist.noindex/DocDazi-*.dmg)
codesign --force --timestamp --sign "$DOCDAZI_SIGNING_IDENTITY" "$DMG"
notarize "$DMG"
xcrun stapler staple "$DMG"
xcrun stapler validate "$DMG"
# Signing and stapling changed the file.
(cd dist.noindex && shasum -a 256 "$(basename "$DMG")" | tee "$(basename "$DMG").sha256")
DONE=1
echo "Notarized disk image: $DMG"

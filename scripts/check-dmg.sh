#!/bin/bash
# Checks a finished disk image, and the app inside, the way a Mac that downloaded it would.
# Usage: check-dmg.sh <disk image> <team ID>
set -euo pipefail
cd "$(dirname "$0")/.." && ROOT=$PWD && cd "$OLDPWD"
DMG="$1"
TEAM="$2"
ID=io.github.eiaao.docdazi

fail() { echo "$1" >&2; exit 1; }
requirement() { echo "anchor apple generic and identifier \"$1\" and certificate leaf[subject.OU] = \"$TEAM\""; }
json() { plutil -convert json -r -o - "$1"; }

# The exit code alone says yes on a machine where Gatekeeper is off.
gatekeeper() {
    local verdict
    verdict=$(spctl --assess --verbose=4 "$@" 2>&1) || fail "$verdict"
    echo "$verdict"
    grep -q '^source=Notarized Developer ID$' <<< "$verdict" || fail "Gatekeeper does not see a notarized Developer ID."
}

# <path> <identifier> <entitlements it should have, or nothing>
component() {
    local info entitlements
    codesign --verify --strict --all-architectures -R="$(requirement "$2")" "$1"
    info=$(codesign -dvv "$1" 2>&1)
    grep -Eq '^CodeDirectory .*flags=0x[0-9a-f]+\(([a-z-]+,)*runtime(,[a-z-]+)*\)' <<< "$info" || fail "$2: no Hardened Runtime"
    grep -q '^Timestamp=' <<< "$info" || fail "$2: no secure timestamp"
    entitlements=$(codesign -d --entitlements - --xml "$1" 2>/dev/null)
    if [ -n "${3:-}" ]; then
        [ "$(json - <<< "$entitlements")" = "$(json "$3")" ] || fail "$2: entitlements differ from $3"
    else
        [ -z "$entitlements" ] || fail "$2: entitlements that were not asked for"
    fi
    echo "$2: team $TEAM, Hardened Runtime, $(grep '^Timestamp=' <<< "$info")"
}

shasum -a 256 "$DMG"
codesign --verify --deep --strict --verbose=2 "$DMG"
codesign --verify -R="anchor apple generic and certificate leaf[subject.OU] = \"$TEAM\"" "$DMG"
xcrun stapler validate "$DMG"
gatekeeper --type open --context context:primary-signature "$DMG"

MOUNT=$(mktemp -d "${TMPDIR:-/tmp}/docdazi-check.XXXXXX")
trap 'hdiutil detach "$MOUNT" -quiet; rmdir "$MOUNT"' EXIT
hdiutil attach "$DMG" -readonly -nobrowse -mountpoint "$MOUNT" > /dev/null
APP="$MOUNT/DocDazi.app"
APPEX="$APP/Contents/PlugIns/DocDaziQuickLook.appex"

codesign --verify --deep --strict --verbose=2 "$APP"
xcrun stapler validate "$APP"
gatekeeper --type execute "$APP"
component "$APP/Contents/Helpers/docdazi" $ID.helper
component "$APPEX" $ID.quicklook "$ROOT/Resources/QuickLook/QuickLook.entitlements"
component "$APP" $ID

for binary in "$APP/Contents/MacOS/DocDazi" "$APP/Contents/Helpers/docdazi" "$APPEX/Contents/MacOS/DocDaziQuickLook"; do
    case "$(lipo -archs "$binary")" in
        "x86_64 arm64" | "arm64 x86_64") ;;
        *) fail "$(basename "$binary") is not universal" ;;
    esac
done
echo "DocDazi $(plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist"), universal: every check passed"

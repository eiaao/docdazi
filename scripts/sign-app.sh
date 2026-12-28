#!/bin/bash
# Signs what is inside first, the helper and the Quick Look extension (it must run sandboxed), then the app around it.
# `--deep` is not used: it would re-sign the extension without its entitlements.
set -euo pipefail
cd "$(dirname "$0")/.."
APP="${1:-dist.noindex/DocDazi.app}"
APPEX="$APP/Contents/PlugIns/DocDaziQuickLook.appex"
if [ -n "${DOCDAZI_SIGNING_IDENTITY:-}" ]; then
    FLAGS=(--force --options runtime --timestamp --sign "$DOCDAZI_SIGNING_IDENTITY")
else
    FLAGS=(--force --sign -)
fi
if [ -f "$APP/Contents/Helpers/docdazi" ]; then
    codesign "${FLAGS[@]}" --identifier io.github.eiaao.docdazi.helper "$APP/Contents/Helpers/docdazi"
fi
if [ -d "$APPEX" ]; then
    codesign "${FLAGS[@]}" --entitlements Resources/QuickLook/QuickLook.entitlements "$APPEX"
fi
codesign "${FLAGS[@]}" "$APP"

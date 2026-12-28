#!/bin/bash
# Builds what the app and its tests call for following changes: the command line of desktop/src-tauri without
# Tauri, at .build/helper/docdazi. Needs Rust (https://rustup.rs). DOCDAZI_ARCH as in build-app.sh.
set -euo pipefail
cd "$(dirname "$0")/../desktop/src-tauri"
command -v cargo >/dev/null || { echo "Rust is missing: install it from https://rustup.rs" >&2; exit 1; }
export MACOSX_DEPLOYMENT_TARGET=14.0
TARGETS=() BUILT=()
for arch in ${DOCDAZI_ARCH:-arm64 x86_64}; do
    target="${arch/arm64/aarch64}-apple-darwin"
    TARGETS+=(--target "$target")
    BUILT+=("target/$target/release/docdazi-cli")
    if command -v rustup >/dev/null; then rustup target add "$target" 2>/dev/null; fi
done
cargo build --release --locked --no-default-features --bin docdazi-cli "${TARGETS[@]}"
OUT=../../.build/helper
mkdir -p "$OUT"
# Under another name first: one that runs keeps its file.
lipo -create "${BUILT[@]}" -output "$OUT/docdazi.new"
mv -f "$OUT/docdazi.new" "$OUT/docdazi"
echo "Helper created: .build/helper/docdazi"

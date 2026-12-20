#!/bin/sh
# Fetch only the two named spike artifacts into a local evidence directory (Apple Silicon).
set -eu
: "${EVIDENCE:?absolute evidence path required}"
mkdir -p "$EVIDENCE"
cd "$EVIDENCE"
fetch() {
    if [ ! -f "$2" ]; then curl -fLsS --retry 2 "$1" -o "$2.part" && mv "$2.part" "$2"; fi
    printf '%s  %s\n' "$3" "$2" | shasum -a 256 -c -
}
fetch https://release.files.ghostty.org/libghostty-vt/1.0.2/ghostty-vt-1.0.2.xcframework.zip vt.zip \
    15477209ce86ad1c944f217e925c84acf796ecc51aba7a935aaa1a7769890bd6
unzip -qo vt.zip
fetch https://ziglang.org/download/0.17.1/zig-aarch64-macos-0.17.1.tar.xz zig-aarch64-macos-0.17.1.tar.xz \
    75f1bc7a1e9852f17ec9a0c1895f767c4ec56d46bc8a834920eece1d0359dd8d
tar xf zig-aarch64-macos-0.17.1.tar.xz

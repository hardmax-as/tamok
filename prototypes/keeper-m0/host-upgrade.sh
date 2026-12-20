#!/bin/sh
# Run from any directory. EVIDENCE holds the native keeper and screen decoder.
set -eu
umask 077
cd "$(dirname "$0")/../.."
: "${EVIDENCE:?set the absolute keeper build directory}"
case "$EVIDENCE" in /*) ;; *) echo "EVIDENCE must be absolute" >&2; exit 2 ;; esac
export TAMOK_TEST_KEEPER="$EVIDENCE/zig-keeper"
test -x "$TAMOK_TEST_KEEPER" && test -r "$EVIDENCE/screen.dylib" || {
    echo "Build the Zig shell fixture and screen.dylib first." >&2
    exit 1
}
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
run_cmd() {
    if [ -n "${TAMOK_BUILD_WRAPPER:-}" ] && [ -x "$TAMOK_BUILD_WRAPPER" ]; then
        "$TAMOK_BUILD_WRAPPER" "$@"
    else
        "$@"
    fi
}
old=8242994e7053b8e1c7c75df213b61224de52aa1c
new=1336959a5d14a5a8cceb19b6a1b9071ac5a0e05a
sha() { shasum -a 256 "$1" | cut -d' ' -f1; }

# A cached executable is accepted only by its measured digest. Otherwise build
# from the immutable tree so local edits and stale products cannot relabel it.
prepare() {
    role=$1 revision=$2 cache=$3 known=$4
    dest="$scratch/$role"
    if [ -n "$cache" ]; then
        cp "$cache" "$dest"
        [ "$(sha "$dest")" = "$known" ] || { echo "Unverified $role host digest" >&2; exit 1; }
    else
        src="$scratch/$role-src"
        mkdir "$src"
        git archive --output="$src/source.tar" "$revision" packages/host packages/protocol
        tar -xf "$src/source.tar" -C "$src"
        run_cmd swift build --quiet --package-path "$src/packages/host" --force-resolved-versions -j 3 --product tamok-host
        cp "$src/packages/host/.build/debug/tamok-host" "$dest"
    fi
    test -x "$dest"
    echo "$role revision=$revision sha256=$(sha "$dest")"
}

if [ -n "${TAMOK_CACHED_OLD:-}" ] && [ -n "${TAMOK_CACHED_NEW:-}" ] && cmp -s "$TAMOK_CACHED_OLD" "$TAMOK_CACHED_NEW"; then
    echo "Equal host executables" >&2
    exit 1
fi
echo "keeper sha256=$(sha "$TAMOK_TEST_KEEPER")"
prepare old "$old" "${TAMOK_CACHED_OLD:-}" d2605e2ab0b0a554f7db560056762023ac04d3ca6b71ac2a7b9cca2e5566c60f
prepare new "$new" "${TAMOK_CACHED_NEW:-}" 0a2fcad03d9e6da0370f47194da2b37b99960bf860931a17de0d5a9b72b0a163
[ "$(sha "$scratch/old")" != "$(sha "$scratch/new")" ] || { echo "Equal host digests" >&2; exit 1; }
export TAMOK_UPGRADE_OLD="$scratch/old" TAMOK_UPGRADE_NEW="$scratch/new"
export TAMOK_UPGRADE_DRIVER="$PWD/prototypes/keeper-m0/host_upgrade.py" PYTHONDONTWRITEBYTECODE=1
export TAMOK_UPGRADE_RECEIPT="$scratch/passed"
run_cmd swift test --quiet --package-path packages/host --force-resolved-versions -j 3 --filter KeeperPairedTests.pairedHostUpgrade
[ -s "$TAMOK_UPGRADE_RECEIPT" ] || { echo "pairedHostUpgrade did not complete" >&2; exit 1; }

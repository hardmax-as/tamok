#!/bin/sh
# From any directory, replay one unsigned 32-bit seed or the fixed corpus.
set -eu
cd "$(dirname "$0")/../.."
: "${EVIDENCE:?absolute keeper build directory required}"
case "$#" in
    0) seeds='68 83 85' ;;
    1) case "$1" in ''|*[!0-9]*) exit 2 ;; esac
       [ "$1" -le 4294967295 ] || exit 2
       seeds=$1 ;;
    *) exit 2 ;;
esac
export TAMOK_TEST_KEEPER="$EVIDENCE/zig-keeper"
export TAMOK_TEST_HOST="${TAMOK_TEST_HOST:-$PWD/packages/host/.build/debug/tamok-host}"
export TAMOK_RECOVERY_DRIVER="$PWD/prototypes/keeper-m0/recovery.py"
export TAMOK_RECOVERY_SEEDS="$seeds" PYTHONDONTWRITEBYTECODE=1
test -x "$TAMOK_TEST_KEEPER" && test -x "$TAMOK_TEST_HOST" && test -r "$EVIDENCE/screen.dylib" || {
    echo "Build the native keeper and host as described in the README." >&2
    exit 1
}
if [ -n "${TAMOK_BUILD_WRAPPER:-}" ] && [ -x "$TAMOK_BUILD_WRAPPER" ]; then
    exec "$TAMOK_BUILD_WRAPPER" swift test --package-path packages/host --force-resolved-versions -j 3 \
        --filter KeeperPairedTests.seededShellRecovery
fi
exec swift test --package-path packages/host --force-resolved-versions -j 3 \
    --filter KeeperPairedTests.seededShellRecovery

#!/bin/sh
# Reproduce a linker that leaves an executable-looking partial output.
set -eu
cd "$(dirname "$0")"
: "${EVIDENCE:?existing build required}"
root="$EVIDENCE"
scratch=$(mktemp -d "$root/.failure-check.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
export EVIDENCE="$scratch"
for source in ghostty-vt.xcframework zig-aarch64-macos-0.17.1; do
    ln -s "$root/$source" "$scratch/$source"
done
cp "$root/rosta" "$scratch/rosta"
ln "$scratch/rosta" "$scratch/zig-keeper"
mkdir "$scratch/bin"
export SYSTEM_CLANG
SYSTEM_CLANG=$(command -v clang)
cat > "$scratch/bin/clang" <<'SH'
#!/bin/sh
for arg do
    case "$arg" in
        */.keeper-build.*/rosta)
            : > "$arg"
            chmod 700 "$arg"
            touch "$EVIDENCE/injected-link-error"
            exit 1 ;;
    esac
done
exec "$SYSTEM_CLANG" "$@"
SH
chmod 700 "$scratch/bin/clang"
if PATH="$scratch/bin:$PATH" ./build.sh zig; then exit 1; fi
test -f "$scratch/injected-link-error"
cmp "$root/rosta" "$scratch/rosta"
test "$scratch/rosta" -ef "$scratch/zig-keeper"
# A launchable program that cannot serve a fixture must fail the memory preflight.
cp /usr/bin/false "$scratch/zig-keeper"
echo preserved > "$scratch/zig-attached.jsonl"
if ./footprint.sh zig 2>"$scratch/expected-errors"; then exit 1; fi
test "$(cat "$scratch/zig-attached.jsonl")" = preserved
test ! -f "$scratch/zig-detached.jsonl"
echo 'passed partial-link rollback and failed executable preflight'

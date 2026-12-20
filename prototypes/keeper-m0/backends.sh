#!/bin/sh
# The backend comparison (TAM-167): the per-session footprint detached and attached, then four
# balanced echo rounds of 1,000 keys, for every backend given. Raw results go to $EVIDENCE/backends.
#   EVIDENCE=/abs/dir backends.sh [footprint|echo|all] [backend...]
#   default: all, for zig zmx zmx-1.0.2 tmux screen dtach abduco shpool zellij
# Footprint runs first so a slow echo phase cannot starve it; the workflow runs each phase as its
# own step. M0_KEYS (default 1000) and M0_SETTLE (default 300 s) shorten a harness check; keep both
# for results. M0_PACING=spin keeps the 25 ms key interval on a virtual Mac (see compare.py).
# Needs screen.dylib and zig-keeper in $EVIDENCE (fetch.sh, then build.sh zig), 0.8.1 at M0_ZMX, 1.0.2 at M0_ZMX_1 and
# the other multiplexers in /opt/homebrew/bin, /usr/local/bin or M0_<NAME>. Each session runs in its
# own temporary directory with its own sockets, so no session outside the run is reachable.
set -eu
cd "$(dirname "$0")"
: "${EVIDENCE:?absolute evidence path required}"
export PYTHONDONTWRITEBYTECODE=1
phase=all
case "${1:-}" in footprint|echo|all) phase=$1; shift ;; esac
[ "$#" -gt 0 ] || set -- zig zmx zmx-1.0.2 tmux screen dtach abduco shpool zellij
out="$EVIDENCE/backends"
mkdir -p "$out"

say() { echo "$(date -u +%H:%M:%SZ) $*"; }

link() {
    for file in screen.dylib zig-keeper swift-keeper; do
        if [ -e "$EVIDENCE/$file" ]; then ln -sf "$EVIDENCE/$file" "$1/$file"; fi
    done
}

version() {
    path=$(PATH=/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin command -v "$1" 2>/dev/null) || { echo "$1: not installed"; return 0; }
    # A version lookup never stops the run.
    case "$1" in
        tmux) v=$("$path" -V 2>&1) || true ;;
        screen) v=$("$path" -v 2>&1 | head -1) || true ;;
        shpool) v=$("$path" version 2>&1) || true ;;
        zellij) v=$("$path" --version 2>&1) || true ;;
        *) v=$(brew list --versions "$1" 2>/dev/null) || v="version unknown" ;;
    esac
    echo "$1: $path, $v, sha256 $(shasum -a 256 "$(realpath "$path")" | cut -c1-64)"
}

zmx_versions() {
    for mode do
        case "$mode" in
            zmx) path=${M0_ZMX:-/Applications/supacode.app/Contents/Resources/zmx/zmx}; expected=0.8.1 ;;
            zmx-1.0.2) path=${M0_ZMX_1:?set M0_ZMX_1 to the absolute zmx 1.0.2 executable}; expected=1.0.2 ;;
            *) continue ;;
        esac
        case "$path" in /*) ;; *) echo "$mode requires an absolute executable path" >&2; exit 2 ;; esac
        probe=$(mktemp -d)
        reported=$(HOME="$probe" ZMX_DIR="$probe" "$path" version | awk '$1=="zmx"{print $2}')
        rmdir "$probe" 2>/dev/null || rm -rf "$probe"
        [ "$reported" = "$expected" ] || { echo "$path: expected zmx $expected, got '$reported'" >&2; exit 2; }
        echo "$mode: $path, $reported, sha256 $(shasum -a 256 "$path" | cut -c1-64)"
    done
}

zmx_report=$(zmx_versions "$@")
if [ ! -f "$out/machine.txt" ]; then
    {
        date -u +%Y-%m-%dT%H:%M:%SZ
        sw_vers
        echo "model: $(sysctl -n hw.model), cpu: $(sysctl -n machdep.cpu.brand_string), cores: $(sysctl -n hw.ncpu), memory: $(sysctl -n hw.memsize) bytes"
        echo "runner image: ${ImageOS:-none} ${ImageVersion:-}"
        echo "load: $(sysctl -n vm.loadavg)"
        for name in tmux screen dtach abduco shpool zellij; do version "$name"; done
        if [ -n "$zmx_report" ]; then printf '%s\n' "$zmx_report"; fi
        echo "keeper: sha256 $(shasum -a 256 "$EVIDENCE/zig-keeper" | cut -c1-64)"
        echo "modes: $*"
        echo "pacing: ${M0_PACING:-sleep}, keys: ${M0_KEYS:-1000}, settle: ${M0_SETTLE:-300} s"
    } > "$out/machine.txt"
fi

status=0
if [ "$phase" != echo ]; then
    mkdir -p "$out/footprint"
    link "$out/footprint"
    say "footprint: $# backends, detached and attached, side by side"
    if ! EVIDENCE="$out/footprint" ./footprint.sh "$@"; then
        echo "footprint: a configuration failed" >> "$out/failures.txt"
        status=1
    fi
    say "footprint: done"
fi

if [ "$phase" != footprint ]; then
    forward="$*"
    backward=""
    for mode do backward="$mode $backward"; done
    for round in 1 2 3 4; do
        dir="$out/echo-$round"
        mkdir -p "$dir"
        link "$dir"
        if [ $((round % 2)) -eq 1 ]; then order=$forward; else order=$backward; fi
        for mode in $order; do
            started=$(date +%s)
            say "echo round $round/4 $mode: start"
            if EVIDENCE="$dir" python3 compare.py "$mode" --keys "${M0_KEYS:-1000}" > "$dir/$mode.jsonl" 2> "$dir/$mode.stderr"; then
                say "echo round $round/4 $mode: ok in $(( $(date +%s) - started )) s"
            else
                say "echo round $round/4 $mode: FAILED after $(( $(date +%s) - started )) s, see echo-$round/$mode.stderr"
                echo "echo round $round: $mode failed" >> "$out/failures.txt"
                status=1
            fi
        done
    done
fi
exit "$status"

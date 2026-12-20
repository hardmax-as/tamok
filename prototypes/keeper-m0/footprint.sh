#!/bin/sh
# Age configurations side by side. Only publish completed measurements.
set -eu
cd "$(dirname "$0")"
: "${EVIDENCE:?absolute evidence path required}"
export PYTHONDONTWRITEBYTECODE=1
if [ "${1-}" = --history ]; then
    shift
    [ "$#" -gt 0 ] || set -- zig zmx
    for mode do
        case "$mode" in zig|zmx) ;; *) exit 2 ;; esac
        python3 compare.py "$mode" --history-footprint
    done
    exit
fi
[ "$#" -gt 0 ] || set -- swift zig zmx
for mode do
    case "$mode" in swift|zig|zmx|zmx-1.0.2|tmux|screen|dtach|abduco|shpool|zellij) ;; *) exit 2 ;; esac
done
measure() (
    mode="$1"
    state="$2"
    started=$(date +%s)
    tmp=$(mktemp "$EVIDENCE/.$mode-$state.XXXXXX")
    trap 'rm -f "$tmp"' EXIT
    if python3 compare.py "$mode" --footprint "$state" > "$tmp" 2> "$EVIDENCE/$mode-$state.stderr" &&
        mv -f "$tmp" "$EVIDENCE/$mode-$state.jsonl"; then
        echo "$(date -u +%H:%M:%SZ) footprint $mode $state: ok in $(( $(date +%s) - started )) s"
    else
        echo "$(date -u +%H:%M:%SZ) footprint $mode $state: FAILED after $(( $(date +%s) - started )) s, see $mode-$state.stderr"
        exit 1
    fi
)
pids=""
for mode do
    for state in detached attached; do
        measure "$mode" "$state" &
        pids="$pids $!"
    done
done
status=0
for pid in $pids; do wait "$pid" || status=1; done
exit "$status"

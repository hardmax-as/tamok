#!/bin/sh
# Run all three spaced-key workloads concurrently to share the load window.
set -eu
cd "$(dirname "$0")"
: "${EVIDENCE:?absolute evidence path required}"
export PYTHONDONTWRITEBYTECODE=1
run_dir=$(mktemp -d "$EVIDENCE/echo.XXXXXX")
echo "Echo evidence in $run_dir"
for file in screen.dylib swift-keeper zig-keeper; do
    ln -s "$EVIDENCE/$file" "$run_dir/$file"
done
if [ -f "$EVIDENCE/build-info.txt" ]; then cp "$EVIDENCE/build-info.txt" "$run_dir/"; fi
export EVIDENCE="$run_dir"
python3 observe.py "$run_dir" &
observer=$!
pids=""
for backend in swift zig zmx; do
    python3 compare.py "$backend" > "$run_dir/$backend.jsonl" 2> "$run_dir/$backend.stderr" &
    pids="$pids $!"
done
status=0
for pid in $pids; do wait "$pid" || status=1; done
touch "$run_dir/complete"
wait "$observer" || status=1
printf '%s\n' "$status" > "$run_dir/.exit-status"
mv "$run_dir/.exit-status" "$run_dir/exit-status"
exit "$status"

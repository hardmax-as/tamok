#!/bin/sh
# Claude Code PostToolUse hook: lint the one Swift file an Edit/Write touched. Never fixes.
# Exit 2 with findings on stderr so the agent sees them; exit 0 for anything it cannot check.
input=$(cat)
file=$(printf '%s' "$input" | /usr/bin/python3 -I -c 'import json,sys
try: print(json.load(sys.stdin).get("tool_input",{}).get("file_path",""))
except Exception: print("")')
case "$file" in *.swift) ;; *) exit 0 ;; esac
[ -f "$file" ] || exit 0
root="$CLAUDE_PROJECT_DIR"
case "$file" in "$root"/prototypes/*|"$root"/research/*) exit 0 ;; esac
command -v mise >/dev/null 2>&1 || exit 0
out=$( (cd "$root" && mise exec -- swiftformat --lint --quiet "$file" 2>&1; mise exec -- swiftlint lint --quiet --strict "$file" 2>&1) )
if [ -n "$out" ]; then
  printf 'Lint findings in %s (fix before committing; swiftformat may fix formatting):\n%s\n' "$file" "$out" >&2
  exit 2
fi
exit 0

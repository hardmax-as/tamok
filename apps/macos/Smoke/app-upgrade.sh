#!/bin/bash
# Two builds from immutable git trees. All signing and launches use private copies.
set -euo pipefail
umask 077
cd "$(dirname "$0")/../../.."
root=$PWD
run_cmd() {
    if [[ -n "${TAMOK_BUILD_WRAPPER:-}" && -x "$TAMOK_BUILD_WRAPPER" ]]; then
        "$TAMOK_BUILD_WRAPPER" "$@"
    else
        "$@"
    fi
}
old=$(git rev-parse "${TAMOK_OLD_REV:-135d32920fbda0790c6bbb78f25ef75de05e9929}^{commit}")
new=$(git rev-parse "${TAMOK_NEW_REV:-6821de47cb5d06d8d35d1f8fb008ffbe5a74154c}^{commit}")
host=6821de47cb5d06d8d35d1f8fb008ffbe5a74154c
base=${2:?use build or run and an absolute private build directory}
[[ "$base" = /* && "$old" != "$new" ]] && git merge-base --is-ancestor "$old" "$new" || exit 2

fingerprints() (
    cd "$base"
    for role in old new; do
        bundle="$role/apps/macos/.build/Tamok Workspace.app"
        shasum -a 256 "$bundle/Contents/Info.plist" "$bundle/Contents/MacOS/TamokWorkspace"
    done
    shasum -a 256 host/packages/host/.build/debug/tamok-host
)

build() {
    mkdir -m 700 "$base"
    for role in old new; do
        src="$base/$role"
        mkdir "$src"
        git archive "${!role}" apps/macos packages/client packages/protocol | tar -x -C "$src"
        run_cmd "$src/apps/macos/build-local"
    done
    mkdir "$base/host"
    git archive "$host" packages/host packages/protocol | tar -x -C "$base/host"
    # DeviceStore normally persists a push-preview key even with APNs off. The
    # private host omits it from the device file. Both apps use the real pairing API.
    /usr/bin/python3 - "$base/host/packages/host/Sources/TamokHost/DeviceStore.swift" <<'PY'
from pathlib import Path
import sys
source = Path(sys.argv[1])
text = source.read_text()
if text.count("pushPreviewKey: pushKey") != 1:
    sys.exit("Unexpected fixture host source")
source.write_text(text.replace("pushPreviewKey: pushKey", "pushPreviewKey: nil"))
PY
    run_cmd swift build -j 3 --package-path "$base/host/packages/host" --force-resolved-versions --product tamok-host
    fingerprints > "$base/build.sha256"
    printf '%s\n' "$old" "$new" > "$base/revisions"
}

run() (
    if [[ "${TAMOK_ALLOW_FOREGROUND_TESTS:-}" != 1 ]]; then
        echo "The upgrade test requires a reserved desktop and TAMOK_ALLOW_FOREGROUND_TESTS=1." >&2
        exit 2
    fi
    : "${EVIDENCE:?absolute managed-fixture build directory}"
    [[ "$EVIDENCE" = /* && -x "$EVIDENCE/fixture-keeper" && -r "$EVIDENCE/screen.dylib" ]]
    diff -u "$base/build.sha256" <(fingerprints)
    diff -u "$base/revisions" <(printf '%s\n' "$old" "$new")
    scratch=$(mktemp -d)
    trap 'rm -rf "$scratch"' EXIT
    exe=Contents/MacOS/TamokWorkspace
    for role in old new; do
        bundle="$base/$role/apps/macos/.build/Tamok Workspace.app"
        copy="$scratch/$role.app"
        ditto "$bundle" "$copy"
        printf '%s source=%s ' "$role" "${!role}"
        shasum -a 256 "$copy/$exe"
        cp "$copy/$exe" "$scratch/$role.bare"
        codesign --verify --strict "$scratch/$role.bare"
        codesign -d -r- "$copy"
        if codesign --verify --strict "$copy"; then
            echo "$role original bundle verifies"
        else
            echo "$role original bundle fails strict verification"
        fi
        if [[ -n "${TAMOK_SIGN_IDENTITY:-}" ]]; then
            codesign --force --sign "$TAMOK_SIGN_IDENTITY" --timestamp=none "$copy" </dev/null
            codesign --verify --strict -R='anchor apple generic and certificate leaf[subject.OU] = "QS22KUQ4QT" and certificate leaf[field.1.2.840.113635.100.6.1.12] exists' "$copy"
            shasum -a 256 "$copy/$exe"
        fi
        codesign -d -r- "$copy" 2>&1 | tee "$scratch/$role.signature"
        sed -n '/designated =>/p' "$scratch/$role.signature" > "$scratch/$role.requirement"
        test -s "$scratch/$role.requirement"
    done
    ! cmp -s "$base/old/apps/macos/.build/Tamok Workspace.app/$exe" \
        "$base/new/apps/macos/.build/Tamok Workspace.app/$exe" || { echo "Identical input executables"; exit 1; }
    if [[ -n "${TAMOK_SIGN_IDENTITY:-}" ]]; then
        cmp "$scratch/old.requirement" "$scratch/new.requirement"
    fi
    export TAMOK_OLD_APP="$scratch/old.app" TAMOK_NEW_APP="$scratch/new.app"
    export TAMOK_UPGRADE_HOST="$base/host/packages/host/.build/debug/tamok-host"
    shasum -a 256 "$TAMOK_UPGRADE_HOST" "$EVIDENCE/fixture-keeper"
    export TAMOK_UPGRADE_SHELL="$root/apps/macos/Smoke/upgrade_shell.py"
    export TAMOK_UPGRADE_RECEIPT="$scratch/passed" PYTHONDONTWRITEBYTECODE=1
    export TAMOK_UPGRADE_REMEMBER=0
    if git grep -q TAMOK_DISPOSABLE_WORKSPACE "$old" -- apps/macos/Sources; then
        export TAMOK_UPGRADE_REMEMBER=1
    fi
    git grep -q TAMOK_DISPOSABLE_WORKSPACE "$new" -- apps/macos/Sources || exit 2
    run_cmd swift test -j 2 -Xswiftc -j2 --package-path apps/macos --filter reopenManagedShellAcrossAppVersions
    test -s "$TAMOK_UPGRADE_RECEIPT"
)

case "$1" in build) build ;; run) run ;; *) exit 2 ;; esac

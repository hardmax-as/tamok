#!/bin/sh
set -eu
cd "$(dirname "$0")"
: "${EVIDENCE:?absolute evidence path required}"
mode="${1:-all}"
case "$mode" in all|swift|zig|universal|zmx|managed-test|managed-fixture) ;; *) exit 2 ;; esac
vt="$EVIDENCE/ghostty-vt.xcframework/macos-arm64_x86_64"
lib="$vt/libghostty-vt.a"
stage=$(mktemp -d "$EVIDENCE/.keeper-build.XXXXXX")
trap 'rm -rf "$stage"' EXIT
clang -O2 -dynamiclib -I"$vt/Headers" screen.c "$lib" -lc++ -o "$stage/screen.dylib"
mv -f "$stage/screen.dylib" "$EVIDENCE/screen.dylib"
[ "$mode" = zmx ] && exit 0
clang -O2 -Wall -Wextra -Werror -c frame_io.c -o "$stage/frame_io.o"
clang -O2 "-DFIXTURE=\"$PWD/fixture.sh\"" -I"$vt/Headers" -c io.c -o "$stage/io.o"
clang -O2 -Wall -Wextra -Werror -c resume_io.c -o "$stage/resume_io.o"
clang -O2 -Wall -Wextra -Werror -I"$vt/Headers" -c history.c -o "$stage/history.o"
clang -O2 -I"$vt/Headers" abi-check.c "$stage/io.o" "$stage/frame_io.o" "$stage/resume_io.o" "$stage/history.o" "$lib" -lc++ -o "$stage/abi-check"
"$stage/abi-check"
status=0
if [ "$mode" = all ] || [ "$mode" = swift ]; then
    swiftc -O -swift-version 6 -module-cache-path "$EVIDENCE/swift-cache" \
        -import-objc-header io.h keeper.swift "$stage/io.o" "$stage/frame_io.o" "$stage/resume_io.o" "$stage/history.o" "$lib" -lc++ \
        -o "$stage/swift-keeper" && mv -f "$stage/swift-keeper" "$EVIDENCE/swift-keeper" || status=1
fi
if [ "$mode" != swift ]; then
    zig="$EVIDENCE/zig-aarch64-macos-0.17.1/zig"
    [ "$("$zig" version)" = 0.17.1 ] || { echo "Zig 0.17.1 required" >&2; exit 1; }
    "$zig" fmt --check build.zig sim_keeper.zig sim/schedule.zig protocol_properties.zig stream_properties.zig testdata/protocol_corpus.zig testdata/keeper_doubles.zig keeper.zig history_ring.zig history.zig rest.zig io.zig program_resume.zig program_status.zig status_text.zig
    # Use the SDK's native linker for the pinned macOS universal archive.
    link_keeper() {
        clang "$stage/keeper-zig.o" "$stage/io.o" "$stage/frame_io.o" "$stage/resume_io.o" "$stage/history.o" "$stage/history_store.o" "$stage/history_pack.o" "$stage/blank_pages.o" "$1" "$lib" -lc++ \
            -o "$2"
    }
    clang -O2 -Wall -Wextra -Werror -I"$vt/Headers" -c history_store.c -o "$stage/history_store.o"
    clang -O2 -Wall -Wextra -Werror -c history_pack.c -o "$stage/history_pack.o"
    clang -O2 -Wall -Wextra -Werror -c blank_pages.c -o "$stage/blank_pages.o"
    # The terminal reads the same with and without its blank pages given back, for every seed.
    clang -O2 -Wall -Wextra -Werror -I"$vt/Headers" blank_pages_check.c "$stage/blank_pages.o" "$lib" -lc++ -o "$stage/blank-pages-check"
    for seed in 1 2 3 4 5 6 7 8; do
        kept=$("$stage/blank-pages-check" keep "$seed")
        [ -n "$kept" ] && [ "$kept" = "$("$stage/blank-pages-check" release "$seed")" ] ||
            { echo "blank pages: the terminal differs for seed $seed" >&2; exit 1; }
    done
    # A visit takes bounded steps through a fragmented and sparse address space.
    "$stage/blank-pages-check" bounds 0
    # A terminal that followed the output at another size shows the grid again after a repaint, for every seed.
    clang -O2 -Wall -Wextra -Werror -I"$vt/Headers" repaint_check.c "$lib" -lc++ -o "$stage/repaint-check"
    "$stage/repaint-check" 2000
    if [ "$mode" = universal ]; then
        clang -O2 -Wall -Wextra -Werror -arch arm64 -arch x86_64 rosta_attach.c -o "$stage/rosta-attach"
        mv -f "$stage/rosta-attach" "$EVIDENCE/rosta-attach"
        build_keeper_arch() {
            arch="$1"
            zig_target="$2"
            out_dir="$stage/$arch"
            mkdir -p "$out_dir"
            clang -O2 -Wall -Wextra -Werror -arch "$arch" -c frame_io.c -o "$out_dir/frame_io.o"
            clang -O2 -arch "$arch" "-DFIXTURE=\"$PWD/fixture.sh\"" -I"$vt/Headers" -c io.c -o "$out_dir/io.o"
            clang -O2 -Wall -Wextra -Werror -arch "$arch" -c resume_io.c -o "$out_dir/resume_io.o"
            clang -O2 -Wall -Wextra -Werror -arch "$arch" -I"$vt/Headers" -c history.c -o "$out_dir/history.o"
            clang -O2 -Wall -Wextra -Werror -arch "$arch" -I"$vt/Headers" -c history_store.c -o "$out_dir/history_store.o"
            clang -O2 -Wall -Wextra -Werror -arch "$arch" -c history_pack.c -o "$out_dir/history_pack.o"
            clang -O2 -Wall -Wextra -Werror -arch "$arch" -c blank_pages.c -o "$out_dir/blank_pages.o"
            clang -O2 -Wall -Wextra -Werror -arch "$arch" -c peer.c -o "$out_dir/peer.o"
            "$zig" build-obj keeper.zig -j2 -O ReleaseFast -target "$zig_target" -lc \
                -femit-bin="$out_dir/keeper-zig.o" --cache-dir "$EVIDENCE/zig-cache" \
                --global-cache-dir "$EVIDENCE/zig-global"
            clang -arch "$arch" "$out_dir/keeper-zig.o" "$out_dir/io.o" "$out_dir/frame_io.o" \
                "$out_dir/resume_io.o" "$out_dir/history.o" "$out_dir/history_store.o" \
                "$out_dir/history_pack.o" "$out_dir/blank_pages.o" "$out_dir/peer.o" \
                "$lib" -lc++ -o "$out_dir/rosta"
        }
        build_keeper_arch arm64 aarch64-macos && \
            build_keeper_arch x86_64 x86_64-macos && \
            lipo -create "$stage/arm64/rosta" "$stage/x86_64/rosta" -output "$stage/rosta" && \
            ln "$stage/rosta" "$stage/zig-keeper" && \
            mv -f "$stage/rosta" "$EVIDENCE/rosta" && \
            mv -f "$stage/zig-keeper" "$EVIDENCE/zig-keeper" || status=1
    else
        clang -O2 -Wall -Wextra -Werror rosta_attach.c -o "$stage/rosta-attach"
        mv -f "$stage/rosta-attach" "$EVIDENCE/rosta-attach"
        clang -O2 -Wall -Wextra -Werror -c peer.c -o "$stage/peer.o"
        "$zig" build-obj keeper.zig -j2 -O ReleaseFast -lc \
            -femit-bin="$stage/keeper-zig.o" --cache-dir "$EVIDENCE/zig-cache" \
            --global-cache-dir "$EVIDENCE/zig-global" && \
            link_keeper "$stage/peer.o" "$stage/rosta" && \
            ln "$stage/rosta" "$stage/zig-keeper" && \
            mv -f "$stage/rosta" "$EVIDENCE/rosta" && \
            mv -f "$stage/zig-keeper" "$EVIDENCE/zig-keeper" || status=1
    fi
fi
if { [ "$mode" = managed-test ] || [ "$mode" = managed-fixture ]; } && [ "$status" -eq 0 ]; then
    clang -O2 -Wall -Wextra -Werror -DKEEPER_FIXTURE_NC -c peer.c -o "$stage/fixture-peer.o"
    link_keeper "$stage/fixture-peer.o" "$stage/fixture-keeper"
    if [ "$mode" = managed-fixture ]; then
        mv "$stage/fixture-keeper" "$EVIDENCE/fixture-keeper"
        exit 0
    fi
    clang -dynamiclib "$stage/peer.o" -o "$stage/peer.dylib"
    KEEPER_TEST_STAGE="$stage" PYTHONDONTWRITEBYTECODE=1 python3 managed_test.py
fi
if [ "$mode" = all ] && [ "$status" -eq 0 ]; then
    {
        echo "Zig $("$zig" version) -O ReleaseFast; Apple Swift -O -swift-version 6"
        swiftc --version
        clang --version | head -2
        echo "libghostty-vt 1.0.2 macos-arm64_x86_64"
        echo "XCFramework archive SHA-256 15477209ce86ad1c944f217e925c84acf796ecc51aba7a935aaa1a7769890bd6"
        echo "Zig arm64 archive SHA-256 75f1bc7a1e9852f17ec9a0c1895f767c4ec56d46bc8a834920eece1d0359dd8d"
        echo "Repository base $(git rev-parse HEAD)"
        (cd "$EVIDENCE" && shasum -a 256 ghostty-vt.xcframework/macos-arm64_x86_64/libghostty-vt.a \
            swift-keeper rosta screen.dylib)
        shasum -a 256 fixture.sh shell_test.py status_test.py program_resume.zig program_status.zig status_text.zig keeper.zig io.zig keeper.swift io.c io.h frame_io.c resume_io.c resume_test.py peer.c history.c history.h history.zig history_ring.zig history_store.c history_pack.c blank_pages.c rest.zig history_test.py
    } > "$stage/build-info.txt"
    mv "$stage/build-info.txt" "$EVIDENCE/build-info.txt"
fi
exit "$status"

# Keeper garbage-stream regressions

`zig build test` replays every `.bin` file here through `stream_properties.zig`, and `frames/` and `osc/`
hold one case per file. A case is a program for that file's decoder (`Source`): any byte string is valid,
and the same bytes always produce the same stream.

## When a case fails

- **A property fails.** The test saves the input as `<target>/<hash>.bin` and names it in the failure.
- **The keeper crashes.** The input of the running case stays behind as `<target>/pending-<test>.bin`.
  The next run replays it and crashes again.

Give the file a name that describes the bug, fix the keeper, and check the file in with the fix. A
`pending-*.bin` left by an interrupted run that then passes can simply be deleted.

## Checked-in edge cases

Frame programs start with the launch (0 fixture, 1 shell, 2 managed shell, 3 sized shell), the flags
(0x49: a verified host and a free grant), the purpose choice, and 2 for "open with the purpose's frame".

| File | Stream |
|---|---|
| `frames/keyboard-input-length-65535.bin` | Keyboard grant, then an I frame declaring 65,535 bytes, followed by all of them |
| `frames/command-length-0.bin` | C frame with length 0 |
| `frames/command-payload-cut-short.bin` | 1,023-byte command whose payload stops one byte short, one byte per write, then a disconnect |
| `frames/fixture-typing-split.bin` | Fixture screen: A, G, then five K frames delivered one byte per write |
| `frames/size-requests-at-bounds.bin` | Size grant on a sized shell, then R at 160 × 64, one past each bound, 0 × 1 and 1 × 1 |
| `osc/unterminated-7501-5000-bytes.bin` | OSC 7501 with a 5,000-byte body and no terminator |
| `osc/embedded-esc-bel-st.bin` | A report cut by ESC X, a BEL inside a DCS string, then a report closed by ST |
| `osc/authenticated-7577-garbage-fields.bin` | OSC 7577 with a valid MAC over invalid argv, cwd and need fields |

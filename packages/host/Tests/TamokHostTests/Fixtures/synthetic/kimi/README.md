# Kimi Code fixtures

Written by hand from the source of [`MoonshotAI/kimi-code`](https://github.com/MoonshotAI/kimi-code) at commit
`41deae39a84bb96f02e4837d4feddc564cd96ccf` (version 2.10.1, wire protocol 1.5, 21 December 2026). They are **not**
recorded from a real session: Kimi Code was not installed where they were made. Replace them with scrubbed real files
when someone has some, and keep `KimiFixtureTests` passing.

| File | Source in that commit |
|---|---|
| `wire.jsonl` | `packages/agent-core-v2/docs/wire-manifest.d.ts` (records), `src/wire/record.ts` (first line), `src/agent/loop/journal.ts` (order and fields), `src/agent/contextMemory/loopEventFold.ts` (`LoopRecordedEvent`), `src/features/interaction/interactionOps.ts` |
| `state.json` | `packages/agent-core-v2/src/session/sessionMetadata/sessionMetadata.ts` (`SessionMeta`) and `encodeSessionMeta` |
| `session.lock` | `packages/agent-core-v2/src/persistence/backends/node-fs/sessionLockService.ts` (`payload`) |
| `approval-panel.txt` | `apps/kimi-code/src/tui/components/dialogs/approval-panel.ts` |
| `question-dialog.txt` | `apps/kimi-code/src/tui/components/dialogs/question-dialog.ts` |

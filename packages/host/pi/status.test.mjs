import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { mkdtempSync, mkdirSync, readFileSync, readdirSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { pathToFileURL, fileURLToPath } from "node:url";
import test from "node:test";

test("opt-in extension reports only verified Pi lifecycle and blocking prompts", async (t) => {
  const agent = mkdtempSync(join(tmpdir(), "tamok-pi-"));
  t.after(() => rmSync(agent, { recursive: true, force: true }));
  process.env.PI_CODING_AGENT_DIR = agent;
  const installer = fileURLToPath(new URL("../../../scripts/pi-status", import.meta.url));
  const extensions = join(agent, "extensions");
  const own = join(extensions, "tamok-status");
  mkdirSync(extensions);
  writeFileSync(join(extensions, "existing.ts"), "other extension");
  writeFileSync(join(agent, "settings.json"), '{"other":true}');
  const install = (action) => execFileSync(installer, [action], { stdio: "pipe" });
  assert.deepEqual(readdirSync(extensions), ["existing.ts"]);
  install("install");
  install("install");

  // The real registration code runs in a fake Pi API with no commands, tools or input methods.
  const { default: register } = await import(pathToFileURL(join(own, "index.ts")));
  const handlers = new Map();
  register({ on: (event, fn) => handlers.set(event, fn) });
  const ctx = { sessionManager: { getSessionId: () => "fixture" }, isIdle: () => true };
  const emit = (type, fields = {}) => handlers.get(type)?.({ type, ...fields }, ctx);
  const files = () => readdirSync(own).filter(n => n.startsWith("live-"));
  const reportState = () => {
    assert.equal(files().length, 1);
    const report = JSON.parse(readFileSync(join(own, files()[0]), "utf8"));
    const expected = ["at", "fd", "pid", "run", "session", "version"];
    if (report.prompt !== undefined) expected.push("prompt");
    assert.deepEqual(Object.keys(report).sort(), expected.sort());
    assert.equal(report.session, "fixture");
    return [report.run, report.prompt];
  };

  emit("session_start");
  assert.deepEqual(reportState(), ["session_idle", undefined]);
  for (const phase of ["initial run", "retry", "queued follow-up"]) {
    emit("agent_start");
    assert.deepEqual(reportState(), ["agent_start", undefined], phase);
    emit("agent_end", { messages: [{ content: "Can I proceed?" }] });
    assert.deepEqual(reportState(), ["agent_end", undefined], phase);
  }
  emit("agent_settled", { aborted: false });
  assert.deepEqual(reportState(), ["agent_settled", undefined]);
  emit("agent_start");
  for (const [kind, expected] of [["input", "input"], ["select", "select"], ["confirm", "confirm"],
                                  ["custom", undefined], ["editor", undefined]]) {
    emit("ui_prompt_start", { reason: "ui_prompt", kind, title: "private" });
    assert.deepEqual(reportState(), ["agent_start", expected]);
    emit("ui_prompt_end", { reason: "ui_prompt", kind });
    assert.deepEqual(reportState(), ["agent_start", undefined]);
  }
  emit("agent_end");
  assert.deepEqual(reportState(), ["agent_end", undefined]);
  emit("agent_settled", { aborted: true });
  assert.deepEqual(reportState(), ["agent_settled", undefined]);
  emit("session_shutdown");
  assert.deepEqual(files(), []);
  emit("session_start");
  install("remove");
  emit("agent_start");
  emit("session_shutdown");
  assert.deepEqual(readdirSync(extensions), ["existing.ts"]);
  assert.equal(readFileSync(join(extensions, "existing.ts"), "utf8"), "other extension");
  assert.equal(readFileSync(join(agent, "settings.json"), "utf8"), '{"other":true}');

  mkdirSync(own);
  writeFileSync(join(own, "index.ts"), "user-owned module");
  for (const action of ["install", "remove"]) assert.throws(() => install(action));
  assert.equal(readFileSync(join(own, "index.ts"), "utf8"), "user-owned module");
});

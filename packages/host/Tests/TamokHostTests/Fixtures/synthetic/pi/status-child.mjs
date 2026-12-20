// A disposable Pi API double, kept alive until the test closes stdin.
import { join } from "node:path";
import { pathToFileURL } from "node:url";
const { default: register } = await import(pathToFileURL(join(process.env.PI_CODING_AGENT_DIR, "extensions/tamok-status/index.ts")));
const handlers = new Map();
register({ on: (event, fn) => handlers.set(event, fn) });
const ctx = { sessionManager: { getSessionId: () => "fixture-session" }, isIdle: () => true };
handlers.get("session_start")({}, ctx);
handlers.get("agent_start")({}, ctx);
handlers.get("ui_prompt_start")({ reason: "ui_prompt", kind: "confirm" }, ctx);
process.stdin.resume();
process.stdin.on("end", () => process.exit(0)); // Leave the snapshot as after a crash.
setTimeout(() => process.exit(1), 15000).unref();

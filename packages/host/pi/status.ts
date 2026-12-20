// This extension publishes only the state of the live Pi runtime.
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import { randomUUID } from "node:crypto";
import { closeSync, fstatSync, lstatSync, openSync, unlinkSync, writeSync } from "node:fs";
import { homedir } from "node:os";
import { isAbsolute, join } from "node:path";

export default function status(pi: ExtensionAPI) {
  let fd: number | undefined;
  let path: string;
  let session: string;
  let run: "session_idle" | "session_busy" | "agent_start" | "agent_end" | "agent_settled";
  let prompt: "input" | "select" | "confirm" | undefined;

  function close() {
    if (fd === undefined) return;
    try {
      const own = fstatSync(fd);
      const named = lstatSync(path);
      if (own.dev === named.dev && own.ino === named.ino) unlinkSync(path);
    } catch { /* Removed while Pi was running. */ }
    closeSync(fd);
    fd = undefined;
  }

  function publish() {
    if (fd === undefined) return;
    try {
      const json = JSON.stringify({ version: 1, session, pid: process.pid, fd,
        run, prompt, at: Date.now() });
      const bytes = Buffer.alloc(1024, " ");
      if (Buffer.byteLength(json) > bytes.length) return close();
      bytes.write(json);
      if (writeSync(fd, bytes, 0, bytes.length, 0) !== bytes.length) close();
    } catch { close(); }
  }

  pi.on("session_start", (_event, ctx) => {
    close();
    session = ctx.sessionManager.getSessionId();
    if (!session || Buffer.byteLength(session) > 128 || /[\u0000-\u001f\u007f]/u.test(session)) return;
    const configured = process.env.PI_CODING_AGENT_DIR || join(homedir(), ".pi", "agent");
    const agent = configured.startsWith("~/") ? join(homedir(), configured.slice(2)) : configured;
    if (!isAbsolute(agent)) return;
    const dir = join(agent, "extensions", "tamok-status");
    run = ctx.isIdle() ? "session_idle" : "session_busy";
    prompt = undefined;
    try {
      const st = lstatSync(dir);
      if (!st.isDirectory() || st.uid !== process.getuid?.() || (st.mode & 0o777) !== 0o700) return;
      if (!lstatSync(join(dir, "index.ts")).isSymbolicLink()) return;
      path = join(dir, `live-${process.pid}-${randomUUID()}.json`);
      fd = openSync(path, "wx", 0o600);
      publish();
    } catch { close(); }
  });
  pi.on("session_shutdown", close);
  pi.on("agent_start", () => { run = "agent_start"; publish(); });
  // A low-level run ending can still leave a retry, recovery or follow-up queued.
  pi.on("agent_end", () => { run = "agent_end"; publish(); });
  pi.on("agent_settled", () => { run = "agent_settled"; publish(); });
  pi.on("ui_prompt_start", (event) => {
    if (event.reason !== "ui_prompt") return;
    const { kind } = event;
    prompt = kind === "confirm" || kind === "select" || kind === "input" ? kind : undefined;
    publish();
  });
  pi.on("ui_prompt_end", (event) => {
    if (event.reason === "ui_prompt") { prompt = undefined; publish(); }
  });
}

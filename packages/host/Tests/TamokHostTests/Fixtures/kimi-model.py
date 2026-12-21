"""A scripted OpenAI-compatible model on loopback for testing Kimi Code. No real model is involved.

The last user message picks the script: plain, long, approve, ask, slow. A request without tools is Kimi asking for
a session title. Every request body is appended to requests.jsonl next to this file when LOG is set."""
import json
import os
import sys
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


def text_of(message):
    content = message.get("content")
    if isinstance(content, str):
        return content
    return " ".join(part.get("text", "") for part in content or [] if isinstance(part, dict))


def script(body):
    messages = body.get("messages", [])
    if not body.get("tools"):
        return [("text", "Fixture title")]
    if messages and messages[-1].get("role") == "tool":
        return [("text", "The tool answered. Done.")]
    said = next((text_of(m) for m in reversed(messages)
                 if m.get("role") == "user" and "<system-reminder>" not in text_of(m)[:40]), "")
    if "approve" in said:
        call = ("Bash", {"command": "touch approved.txt && echo created"})
        return [("text", "I need to run a command."), ("tool", call)]
    if "ask" in said:
        question = {"question": "Which database should the tests use?", "header": "Database", "options": [
            {"label": "SQLite", "description": "Fast, no server"},
            {"label": "Postgres", "description": "Same as production"}]}
        return [("tool", ("AskUserQuestion", {"questions": [question]}))]
    if "long" in said:
        return [("text", "".join(f"Line {n} of a long answer.\n" for n in range(1, 121)))]
    if "slow" in said:
        return [("slow", "This answer takes its time. " * 40)]
    return [("text", f"You said: {said.strip()[-80:]}")]


class Model(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *_):
        pass

    def do_GET(self):
        self.reply({"object": "list", "data": [{"id": "fixture-model", "object": "model"}]})

    def reply(self, value):
        data = json.dumps(value).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        if os.environ.get("LOG"):
            with open(os.environ["LOG"], "a") as log:
                log.write(json.dumps({"path": self.path, "body": body}) + "\n")
        steps = script(body)
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Connection", "close")
        self.end_headers()
        try:
            self.stream(steps)
        except (BrokenPipeError, ConnectionResetError):
            pass
        self.close_connection = True

    def event(self, delta, finish=None):
        chunk = {"id": "chatcmpl-fixture", "object": "chat.completion.chunk", "created": 1, "model": "fixture-model",
                 "choices": [{"index": 0, "delta": delta, "finish_reason": finish}]}
        self.wfile.write(b"data: " + json.dumps(chunk).encode() + b"\n\n")
        self.wfile.flush()

    def stream(self, steps):
        self.event({"role": "assistant", "content": ""})
        finish = "stop"
        for kind, value in steps:
            if kind == "tool":
                finish = "tool_calls"
                call = {"index": 0, "id": f"call_{time.time_ns()}", "type": "function",
                        "function": {"name": value[0], "arguments": json.dumps(value[1])}}
                self.event({"tool_calls": [call]})
                continue
            for word in value.split(" "):
                self.event({"content": word + " "})
                time.sleep(0.25 if kind == "slow" else 0.002)
        self.event({}, finish)
        usage = {"prompt_tokens": 10, "completion_tokens": 10, "total_tokens": 20}
        end = {"id": "chatcmpl-fixture", "object": "chat.completion.chunk", "created": 1, "model": "fixture-model",
               "choices": [], "usage": usage}
        self.wfile.write(b"data: " + json.dumps(end).encode() + b"\n\ndata: [DONE]\n\n")
        self.wfile.flush()


server = ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1]) if len(sys.argv) > 1 else 0), Model)
print(server.server_port, flush=True)
server.serve_forever()

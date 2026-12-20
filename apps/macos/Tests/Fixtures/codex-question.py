"""Serve one question to a real Codex TUI in LocalTerminalTests' disposable home."""

import json
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
import subprocess
import threading
import time


class Question(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_POST(self):
        self.rfile.read(int(self.headers.get("Content-Length", "0")))
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.end_headers()
        self.event("response.created", response={"id": "fixture", "status": "in_progress"})
        # Keep the turn working until the test has observed it in Workspace.
        deadline = time.monotonic() + 35
        while not (home / "observed-working").exists() and time.monotonic() < deadline:
            time.sleep(0.1)
        question = {
            "id": "choice", "header": "Choice", "question": "Select a fixture option",
            "options": [{"label": name, "description": name} for name in ("One", "Two")],
        }
        item = {
            "type": "function_call", "id": "fc_1", "call_id": "call_1",
            "name": "request_user_input", "arguments": json.dumps({"questions": [question]}),
        }
        self.event("response.output_item.done", output_index=0, item=item)
        self.event("response.completed", response={"id": "fixture", "status": "completed", "output": [item]})

    def event(self, name, **fields):
        self.wfile.write(("data: " + json.dumps(dict(type=name, **fields)) + "\n\n").encode())
        self.wfile.flush()


if __name__ == "__main__":
    home = Path(__file__).parent.parent
    with HTTPServer(("127.0.0.1", 0), Question) as server:
        threading.Thread(target=server.serve_forever, daemon=True).start()
        config = [
            'check_for_update_on_startup=false', 'analytics.enabled=false', 'model_provider="fixture"',
            'model_providers.fixture.name="Fixture"', 'model_providers.fixture.wire_api="responses"',
            f'model_providers.fixture.base_url="http://127.0.0.1:{server.server_port}/v1"',
        ]
        args = [home / "bin/codex", "--no-alt-screen", "-m", "gpt-5.4", "--sandbox", "read-only",
                "--enable", "default_mode_request_user_input"]
        for setting in config:
            args.extend(["-c", setting])
        raise SystemExit(subprocess.call(args + ["Ask the fixture question."]))

import json
import os
import subprocess
import sys
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

received: list[str] = []
both = threading.Barrier(2)
cancelled = threading.Event()


class Upstream(BaseHTTPRequestHandler):
    def log_message(self, format: str, *args: object) -> None:
        pass

    def do_POST(self) -> None:
        if self.path != "/v1/chat/completions" or self.headers.get("Authorization") != "Bearer fixture-host":
            self.send_error(403)
            return
        request = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        model = request["model"]
        received.append(model)
        if "models" in request or model not in {"chosen", "changed"}:
            self.send_error(400)
            return
        if model == "chosen":
            both.wait(timeout=8)
        action = request["messages"][-1]["content"]
        if action == "after" and not cancelled.wait(5):
            self.send_error(408)
            return
        if action == "hold":
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.end_headers()
            self.wfile.write(b'data: {"choices":[]}' + b" " * 8192 + b"\n\n")
            self.wfile.flush()
            self.connection.settimeout(6)
            try:
                if self.connection.recv(1) == b"":
                    cancelled.set()
            except ConnectionResetError:
                cancelled.set()
            return
        status = 200
        if action == "retry" and request.get("stream_options"):
            body = b'{"error":{"message":"include_usage unsupported fixture-host"}}'
            status = 400
            kind = "application/json"
        elif action == "error":
            body = b'{"error":{"message":"Bearer fixture-host"}}'
            if request.get("stream"):
                body = b"data: " + body + b"\n\n"
            kind = "text/event-stream" if request.get("stream") else "application/json"
        elif request.get("stream"):
            choice = {"delta": {"content": model}, "finish_reason": "stop", "index": 0}
            body = ("data: " + json.dumps({"choices": [choice]}) + "\n\ndata: [DONE]\n\n").encode()
            kind = "text/event-stream"
        else:
            body = json.dumps({"choices": [{"message": {"content": model}, "finish_reason": "stop"}]}).encode()
            kind = "application/json"
        self.send_response(status)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


def run(binary: Path) -> None:
    with ThreadingHTTPServer(("127.0.0.1", 0), Upstream) as server:
        worker = threading.Thread(target=server.serve_forever, daemon=True)
        worker.start()
        try:
            environment = dict(os.environ, TANDEM_SETTINGS_ENVIRONMENT_SELFTEST="1",
                               TANDEM_SHARE_FIXTURE_PORT=str(server.server_port))
            subprocess.run([binary.resolve(), "--selftest", "--exercise-model-sharing"],
                           env=environment, check=True, timeout=60)
        finally:
            server.shutdown()
            worker.join()
    if not cancelled.wait(6):
        raise RuntimeError("The upstream chat continued after cancellation")
    if received != ["chosen", "chosen"] + ["changed"] * 7:
        raise RuntimeError("Unexpected model or request count")
    print("Shared model verified at the upstream server")


if __name__ == "__main__":
    run(Path(sys.argv[1]))

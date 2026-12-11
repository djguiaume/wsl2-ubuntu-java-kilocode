"""Minimal OpenAI-compatible endpoint for offline tests: answers every chat completion with
FAKE-LLM-OK (streaming or not) and logs each request. Usage: fake_llm.py <port> [log-file]"""
import json, sys, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer as HTTPServer
LOG = open(sys.argv[2] if len(sys.argv) > 2 else "/tmp/fake_llm.log", "a")
class H(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def _log(self, body=b""):
        LOG.write("%s %s auth=%s body=%s\n" % (self.command, self.path, self.headers.get("Authorization"), body)); LOG.flush()
    def do_GET(self):
        self._log()
        data = json.dumps({"object": "list", "data": [{"id": "coder", "object": "model"}]}).encode()
        self.send_response(200); self.send_header("Content-Type", "application/json"); self.send_header("Content-Length", str(len(data))); self.end_headers(); self.wfile.write(data)
    def do_POST(self):
        n = int(self.headers.get("Content-Length") or 0); body = self.rfile.read(n); self._log(body)
        req = json.loads(body or b"{}")
        if not req.get("stream"):
            data = json.dumps({"id": "x", "object": "chat.completion", "created": 0, "model": "coder",
                "choices": [{"index": 0, "message": {"role": "assistant", "content": "FAKE-LLM-OK"}, "finish_reason": "stop"}],
                "usage": {"prompt_tokens": 1, "completion_tokens": 1, "total_tokens": 2}}).encode()
            self.send_response(200); self.send_header("Content-Type", "application/json"); self.send_header("Content-Length", str(len(data))); self.end_headers(); self.wfile.write(data); return
        self.send_response(200); self.send_header("Content-Type", "text/event-stream"); self.end_headers()
        def ev(o): self.wfile.write(b"data: " + json.dumps(o).encode() + b"\n\n"); self.wfile.flush()
        base = {"id": "x", "object": "chat.completion.chunk", "created": 0, "model": "coder"}
        ev(dict(base, choices=[{"index": 0, "delta": {"role": "assistant", "content": "FAKE-LLM-OK"}, "finish_reason": None}]))
        ev(dict(base, choices=[{"index": 0, "delta": {}, "finish_reason": "stop"}], usage={"prompt_tokens": 1, "completion_tokens": 1, "total_tokens": 2}))
        self.wfile.write(b"data: [DONE]\n\n"); self.wfile.flush()
port = int(sys.argv[1]) if len(sys.argv) > 1 else 8080
HTTPServer(("127.0.0.1", port), H).serve_forever()

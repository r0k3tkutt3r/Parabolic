#!/usr/bin/env python3
"""Reconstructs what `claude` writes when a turn is refused with a 429, without spending any usage.

usage: capture-limit.py
Writes Fixtures/claude/usage-limit.jsonl (the account is out of usage) and server-limit.jsonl (the
server is busy). The CLI is the real one, but it talks to a server in this script with a made-up
token, so the refusal's headers are our guess at the API's, from the session log of a real limit.
"""
import http.server, json, os, re, subprocess, tempfile, threading

HERE = os.path.dirname(os.path.abspath(__file__))
RESET = "4102444800"  # 2100, so the CLI never finds it in the past
LIMIT = {"status": "rejected", "reset": RESET, "representative-claim": "five_hour", "5h-status": "rejected",
         "5h-utilization": "1.0", "5h-reset": RESET, "overage-status": "rejected",
         "overage-disabled-reason": "org_level_disabled"}
SCENARIOS = {
    "usage-limit": {f"anthropic-ratelimit-unified-{k}": v for k, v in LIMIT.items()},
    "server-limit": {"x-should-retry": "false"},
}

def server(headers):
    body = json.dumps({"type": "error", "error": {"type": "rate_limit_error", "message": "Too many requests"}}).encode()
    class Refuse(http.server.BaseHTTPRequestHandler):
        def log_message(self, *args): pass
        def do_POST(self):
            self.rfile.read(int(self.headers.get("content-length") or 0))
            self.send_response(429)
            for k, v in {**headers, "content-type": "application/json", "content-length": str(len(body))}.items():
                self.send_header(k, v)
            self.end_headers()
            self.wfile.write(body)
    s = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Refuse)
    threading.Thread(target=s.serve_forever, daemon=True).start()
    return s

def run(name):
    with tempfile.TemporaryDirectory() as home, tempfile.TemporaryDirectory() as cwd:
        s = server(SCENARIOS[name])
        env = {k: v for k, v in os.environ.items() if not k.startswith(("ANTHROPIC_", "CLAUDE"))}
        env.update(TZ="UTC", CLAUDE_CONFIG_DIR=home, CLAUDE_CODE_OAUTH_TOKEN="made-up", CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC="1",
                   ANTHROPIC_BASE_URL=f"http://127.0.0.1:{s.server_port}")
        out = subprocess.run(["claude", "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
                              "--include-partial-messages", "--model", "haiku", "--strict-mcp-config"],
                             cwd=cwd, env=env, text=True, stdout=subprocess.PIPE, timeout=60,
                             input=json.dumps({"type": "user", "message": {"role": "user", "content": "hi"}}) + "\n").stdout
        s.shutdown()
    lines = []
    for line in map(json.loads, out.splitlines()):
        if line.get("subtype") == "init":
            line = {k: line[k] for k in ("type", "subtype", "session_id", "model", "permissionMode", "claude_code_version")}
            line["cwd"] = "/Users/me/scratch"
        lines.append(json.dumps(line))
    ids = {}
    text = re.sub(r"[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}",
                  lambda m: ids.setdefault(m[0], f"00000000-0000-0000-0000-{len(ids):012d}"), "\n".join(lines) + "\n")
    with open(os.path.join(HERE, name + ".jsonl"), "w") as f: f.write(text)
    print(name, len(lines), "lines")

for name in SCENARIOS: run(name)

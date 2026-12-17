#!/usr/bin/env python3
"""Records the approval, permission-mode and compaction fixtures from the real `claude` CLI.

usage: capture-approvals.py <scenario|all> [--no-init] [--keep]
Writes Fixtures/claude/<scenario>.jsonl (stdout only, home and cwd scrubbed) and prints every
control message in both directions. --no-init skips the `initialize` control request.
"""
import json, os, re, subprocess, sys, tempfile, threading, time

HERE = os.path.dirname(os.path.abspath(__file__))
HOME = os.path.expanduser("~")

def allow(req): return {"behavior": "allow", "updatedInput": req["input"]}
def allow_session(req):
    # setMode would widen "this command" to every edit for the rest of the session.
    perms = [dict(s, destination="session") for s in req.get("permission_suggestions", []) if s.get("type") != "setMode"]
    return dict(allow(req), updatedPermissions=perms)
def deny(req): return {"behavior": "deny", "message": "The user denied this action."}

TOUCH = "Run exactly this with the Bash tool: `touch {name}`. Then reply with only the word: done."

# Colours, a carriage-return progress bar, runs of blank lines, and more lines than a card shows.
NOISY = r"""#!/bin/sh
printf '\033[1;34mBuilding\033[0m widgets\n\n\n\n'
i=0; while [ $i -le 100 ]; do printf '\rProgress: %3d%%' $i; i=$((i+10)); done; printf '\n'
i=1; while [ $i -le 40 ]; do printf '\033[32mok\033[0m   test %d passed\n' $i; i=$((i+1)); done
printf '\n\n\n\033[1mAll 40 tests passed\033[0m\n'
"""

def seed_heavy(cwd):
    os.mkdir(os.path.join(cwd, "src"))
    for i, name in enumerate(["alpha", "beta", "gamma", "delta", "epsilon"]):
        body = "".join(f"def {name}_{n}(x):\n    return x + {n}\n\n" for n in range(4 + i))
        with open(os.path.join(cwd, "src", name + ".py"), "w") as f: f.write(body)
    with open(os.path.join(cwd, "noisy.sh"), "w") as f: f.write(NOISY)

HEAVY = ("Do these steps in order, with no commentary between them. "
         "1. Make a todo list with your todo or task tools holding two items: read sources, run build. "
         "2. Read all five files in src/ with the Read tool, one call per file. "
         "3. Mark the first item completed. 4. Run exactly `sh noisy.sh` with the Bash tool. "
         "5. Mark the second item completed. Then reply with only the word: done.")
MCP = ("Make these three calls to the parabolic MCP tools, in order, whatever each returns: send_message to 'Claude 1' with "
       "text 'hi'; send_message to 'nobody' with text 'hi'; spawn_agent with harness 'claude' and prompt 'hi'. "
       "Then reply with only the word: done.")
# spawn_agent asks and send_message doesn't: what Parabolic passes for an agent that asks first.
MCP_ARGS = ["--mcp-config", json.dumps({"mcpServers": {"parabolic": {
                "command": "/usr/bin/python3", "args": [os.path.join(HERE, "..", "mcp-server.py")]}}}),
            "--allowedTools", "mcp__parabolic__send_message"]
SEEDS = {"heavy-tools": seed_heavy}
SCENARIOS = {
    "heavy-tools": [(HEAVY, allow)],
    "mcp": [(MCP, allow)],
    "approval-allow-once": [(TOUCH.format(name="once.txt"), allow)],
    "approval-allow-session": [
        (TOUCH.format(name="again.txt"), allow_session),
        ("Run exactly the same command again with the Bash tool: `touch again.txt`. Then reply with only the word: done.", None),
    ],
    "approval-deny": [(TOUCH.format(name="denied.txt") + " If it is denied, do not retry; reply with only the word: denied.", deny)],
    "approval-interrupt": [(TOUCH.format(name="pending.txt"), "interrupt"), ("Reply with only the word: ok", None)],
    "steer-after-result": [("Reply with only the word: one", None), ("Reply with only the word: two", None)],
    "auto-mode": [(TOUCH.format(name="asked.txt"), allow), ("mode:auto", None), (TOUCH.format(name="unasked.txt"), None)],
    "auto-mode-refused": [("mode:auto", None), ("Reply with only the word: ok", None)],
    "compact": [("Reply with only the word: ok", None), ("/compact", None)],
}
# Auto mode needs a model that supports it, and its refusal one that doesn't.
MODELS = {"auto-mode-refused": "claude-haiku-4-5-20251001"}

def run(name, init=True, keep=False):
    cwd = os.path.realpath(tempfile.mkdtemp(prefix="parabolic-capture-"))
    if name in SEEDS: SEEDS[name](cwd)
    args = ["claude", "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
            "--include-partial-messages", "--permission-prompt-tool", "stdio", "--model", MODELS.get(name, "haiku"),
            "--setting-sources", "project"]
    if name == "mcp": args += MCP_ARGS
    # Some models get the todo tools only when asked for.
    env = dict(os.environ, CLAUDE_CODE_ENABLE_TODO_TOOLS="1") if name == "heavy-tools" else None
    p = subprocess.Popen(args, cwd=cwd, env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
    turns = SCENARIOS[name]
    lines, results, lock = [], [0], threading.Lock()
    current = [None]  # the permission handler of the turn in flight

    def send(o):
        print("  >>", json.dumps(o)[:400], flush=True)
        with lock:
            p.stdin.write(json.dumps(o) + "\n"); p.stdin.flush()

    def user(text):
        if text.startswith("mode:"):
            send({"type": "control_request", "request_id": "mode-1",
                  "request": {"subtype": "set_permission_mode", "mode": text[5:]}})
            return
        send({"type": "user", "message": {"role": "user", "content": text}})

    def reader():
        for l in p.stdout:
            o = json.loads(l)
            # Both list every skill on this machine, and the answer to `initialize` the account too;
            # the parser ignores them.
            about_me = o.get("subtype") == "commands_changed" or o.get("response", {}).get("request_id") == "init-1"
            if not about_me: lines.append(l)
            t = o.get("type")
            if t in ("control_request", "control_cancel_request", "control_response"):
                print("  <<", l.strip()[:600], flush=True)
            if t == "control_request" and o["request"].get("subtype") == "can_use_tool":
                handler = current[0]
                if handler == "interrupt":
                    send({"type": "control_request", "request_id": "int-1", "request": {"subtype": "interrupt"}})
                elif handler is None:
                    print("  !! unexpected prompt", flush=True)
                    send({"type": "control_response", "response": {"subtype": "success", "request_id": o["request_id"], "response": deny(o["request"])}})
                else:
                    send({"type": "control_response", "response": {"subtype": "success", "request_id": o["request_id"], "response": handler(o["request"])}})
            elif t == "control_request":
                print("  !! unknown inbound control_request", flush=True)
            if t == "result" or (t == "control_response" and o["response"].get("request_id") == "mode-1"):
                results[0] += 1
                # steer-after-result: the next message goes out the moment the turn ends.
                if name == "steer-after-result" and results[0] == 1:
                    current[0] = turns[1][1]; user(turns[1][0])

    threading.Thread(target=reader, daemon=True).start()
    if init:
        send({"type": "control_request", "request_id": "init-1", "request": {"subtype": "initialize"}})
    for i, (text, handler) in enumerate(turns):
        if name == "steer-after-result" and i == 1: break
        current[0] = handler
        user(text)
        end = time.time() + 120
        while results[0] < i + 1 and time.time() < end: time.sleep(0.1)
    end = time.time() + 120
    while results[0] < len(turns) and time.time() < end: time.sleep(0.1)
    p.stdin.close(); p.wait(timeout=30)

    print("  files:", sorted(os.listdir(cwd)), "settings:", os.path.exists(os.path.join(cwd, ".claude")))
    text = "".join(lines).replace(cwd, "/Users/me/scratch").replace(HOME, "/Users/me")
    text = re.sub(r"/(private/)?(var/folders|tmp)/[^\"\s]*parabolic-capture-[A-Za-z0-9_]+", "/Users/me/scratch", text)
    text = re.sub(r"-(private-)?(var-folders|tmp)-[A-Za-z0-9-]*parabolic-capture-[A-Za-z0-9_]+", "-Users-me-scratch", text)
    text = re.sub(r"[\w.+-]+@[\w-]+\.[\w.]+", "me@example.com", text)
    if keep:
        with open(os.path.join(HERE, name + ".jsonl"), "w") as f: f.write(text)
    print(f"{name}: {len(lines)} lines, {results[0]} results", flush=True)

if __name__ == "__main__":
    which = sys.argv[1]
    for n in (SCENARIOS if which == "all" else [which]):
        print("==", n, flush=True)
        run(n, init="--no-init" not in sys.argv, keep="--keep" in sys.argv)

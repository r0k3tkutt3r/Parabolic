#!/usr/bin/env python3
"""Records the M13 fixtures (plan mode, questions, subagents, todos, mid-session control requests,
attachments, fork and rewind) and M14's usage limits from the real `claude` CLI.

usage: capture-m13.py <scenario|all> [--keep]
Writes Fixtures/claude/<scenario>.jsonl (stdout only, home and cwd scrubbed) and prints every
control message in both directions.
"""
import base64, json, os, re, subprocess, sys, tempfile, threading, time

HERE = os.path.dirname(os.path.abspath(__file__))
HOME = os.path.expanduser("~")

def png(size=16, rgb=(220, 30, 30)):
    import struct, zlib
    row = b"\x00" + bytes(rgb) * size
    def chunk(kind, data): return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", size, size, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(row * size)) + chunk(b"IEND", b""))

PNG = base64.b64encode(png()).decode()

def allow(req, **extra): return dict({"behavior": "allow", "updatedInput": req["input"]}, **extra)
def deny(req, message="The user denied this action."): return {"behavior": "deny", "message": message}

def answer_question(req):
    questions = req["input"]["questions"]
    answers = {q["question"]: q["options"][0]["label"] for q in questions}
    return {"behavior": "allow", "updatedInput": dict(req["input"], answers=answers)}

def approve_plan(req):
    # What the Agent SDK's hosts send: allow, and leave plan mode for the default one.
    return allow(req, updatedPermissions=[{"type": "setMode", "mode": "default", "destination": "session"}])

def keep_planning(req):
    return deny(req, "Keep planning. Also add a step that prints the file at the end.")

def by_tool(**handlers):
    def handle(req):
        h = handlers.get(req["tool_name"], handlers.get("*"))
        return h(req) if h else deny(req)
    return handle

def seed_notes(cwd):
    with open(os.path.join(cwd, "notes.txt"), "w") as f: f.write("The secret word is pelican.\n")

QUESTION = ("Before doing anything, use the AskUserQuestion tool to ask me one question: which greeting file "
            "to create, with the options 'hello.txt' and 'hi.txt'. Then create the file I pick with the Write tool, "
            "containing the word hi, and reply with only the word: done.")
PLAN = "Plan how to create a file named plan.txt containing the word plan. Keep the plan to two steps."
PLAN_TWICE = PLAN
SUBAGENT = ("Use the Agent tool with the general-purpose subagent to run `ls` with Bash in the current folder "
            "and report the file names. Then reply with only the file names.")
TODOS = ("Make a todo list with your todo or task tools holding two items: say hi, say bye. Mark the first "
         "completed, then the second. Then reply with only the word: done.")

SCENARIOS = {
    "ask-question": {"turns": [(QUESTION, by_tool(AskUserQuestion=answer_question, Write=allow))]},
    "plan-approve": {"mode": "plan", "turns": [(PLAN, by_tool(ExitPlanMode=approve_plan, Write=allow, Bash=allow))]},
    "plan-keep-planning": {"mode": "plan", "turns": [(PLAN, by_tool(ExitPlanMode=keep_planning))],
                           "max_prompts": 2},
    "subagent": {"turns": [(SUBAGENT, by_tool(**{"*": allow}))]},
    "todos": {"todo_tools": True, "turns": [(TODOS, by_tool(**{"*": allow}))]},
    "mid-session": {"turns": [
        ("Reply with only the word: one", None),
        ("ctl:" + json.dumps({"subtype": "set_model", "model": "sonnet"}), None),
        ("ctl:" + json.dumps({"subtype": "apply_flag_settings", "settings": {"effortLevel": "low"}}), None),
        ("ctl:" + json.dumps({"subtype": "set_permission_mode", "mode": "acceptEdits"}), None),
        ("ctl:" + json.dumps({"subtype": "get_context_usage", "detail": "summary"}), None),
        ("ctl:" + json.dumps({"subtype": "rename_session", "title": "Renamed by Parabolic", "source": "host"}), None),
        ("Reply with only the name of the model you are.", None),
    ]},
    "usage-limits": {"turns": [
        ("Reply with only the word: one", None),
        ("ctl:" + json.dumps({"subtype": "get_usage", "skip_behaviors": True}), None),
    ]},
    "attachments": {"seed": seed_notes, "turns": [
        ("img:What color is this image? Reply with one word.", None),
        ("What does @notes.txt say the secret word is? Reply with only the word.", by_tool(**{"*": allow})),
    ]},
}

def scrub(text, cwd):
    text = text.replace(cwd, "/Users/me/scratch").replace(HOME, "/Users/me")
    text = re.sub(r"/(private/)?(var/folders|tmp)/[^\"\s]*parabolic-capture-[A-Za-z0-9_]+", "/Users/me/scratch", text)
    text = re.sub(r"-(private-)?(var-folders|tmp)-[A-Za-z0-9-]*parabolic-capture-[A-Za-z0-9_]+", "-Users-me-scratch", text)
    return re.sub(r"[\w.+-]+@[\w-]+\.[\w.]+", "me@example.com", text)

class Session:
    """One `claude -p` process, driven one message at a time."""

    def __init__(self, cwd, extra=(), mode=None, todo_tools=False):
        args = ["claude", "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
                "--include-partial-messages", "--permission-prompt-tool", "stdio", "--model", "haiku",
                "--setting-sources", "project", "--permission-mode", mode or "default", *extra]
        env = dict(os.environ, CLAUDE_CODE_ENABLE_TODO_TOOLS="1") if todo_tools else None
        self.p = subprocess.Popen(args, cwd=cwd, env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
        self.lines, self.results, self.answers, self.prompts = [], 0, 0, 0
        self.lock, self.handler, self.uuids = threading.Lock(), None, []
        self.session_id = None
        threading.Thread(target=self.read, daemon=True).start()

    def write(self, o):
        print("  >>", json.dumps(o)[:300], flush=True)
        with self.lock:
            self.p.stdin.write(json.dumps(o) + "\n"); self.p.stdin.flush()

    def read(self):
        for l in self.p.stdout:
            o = json.loads(l)
            about_me = o.get("subtype") == "commands_changed"
            if not about_me: self.lines.append(l)
            t = o.get("type")
            if o.get("session_id"): self.session_id = o["session_id"]
            if t in ("assistant", "user") and o.get("uuid") and not o.get("parent_tool_use_id"):
                self.uuids.append((t, o["uuid"]))
            if t in ("control_request", "control_cancel_request", "control_response"):
                print("  <<", l.strip()[:500], flush=True)
            if t == "control_request" and o["request"].get("subtype") == "can_use_tool":
                self.prompts += 1
                req = o["request"]
                body = self.handler(req) if self.handler else deny(req)
                self.write({"type": "control_response", "response": {"subtype": "success", "request_id": o["request_id"], "response": body}})
            elif t == "control_request":
                print("  !! unknown inbound control_request", flush=True)
            if t == "result": self.results += 1
            if t == "control_response" and o["response"].get("request_id", "").startswith("ctl-"): self.answers += 1

    def turn(self, text, handler=None, wait=180):
        self.handler = handler
        if text.startswith("ctl:"):
            before = self.answers
            self.write({"type": "control_request", "request_id": f"ctl-{before + 1}", "request": json.loads(text[4:])})
            end = time.time() + wait
            while self.answers == before and time.time() < end: time.sleep(0.1)
            return
        before = self.results
        if text.startswith("img:"):
            content = [{"type": "image", "source": {"type": "base64", "media_type": "image/png", "data": PNG}},
                       {"type": "text", "text": text[4:]}]
        else:
            content = text
        self.write({"type": "user", "message": {"role": "user", "content": content}})
        end = time.time() + wait
        while self.results == before and time.time() < end: time.sleep(0.1)

    def close(self):
        self.p.stdin.close(); self.p.wait(timeout=60)

def save(name, lines, cwd, keep):
    print(f"{name}: {len(lines)} lines", flush=True)
    if keep:
        with open(os.path.join(HERE, name + ".jsonl"), "w") as f: f.write(scrub("".join(lines), cwd))

def run(name, keep):
    cwd = os.path.realpath(tempfile.mkdtemp(prefix="parabolic-capture-"))
    spec = SCENARIOS[name]
    if "seed" in spec: spec["seed"](cwd)
    s = Session(cwd, mode=spec.get("mode"), todo_tools=spec.get("todo_tools", False))
    for text, handler in spec["turns"]: s.turn(text, handler)
    s.close()
    print("  files:", sorted(os.listdir(cwd)), flush=True)
    save(name, s.lines, cwd, keep)

def run_branches(keep):
    """fork: resume the whole conversation under a new id. rewind: resume it only up to the end of
    the first turn, under a new id, and ask what came after."""
    cwd = os.path.realpath(tempfile.mkdtemp(prefix="parabolic-capture-"))
    s = Session(cwd)
    s.turn("Remember the word apple. Reply with only the word: ok")
    first_turn_end = s.uuids[-1][1]
    s.turn("Remember the word banana too. Reply with only the word: ok")
    s.close()
    save("branch-source", s.lines, cwd, keep)
    source = s.session_id

    f = Session(cwd, extra=["--resume", source, "--fork-session"])
    f.turn("Which words did I ask you to remember? Reply with only the words.")
    f.close()
    save("fork", f.lines, cwd, keep)

    r = Session(cwd, extra=["--resume", source, "--fork-session", "--resume-session-at", first_turn_end])
    r.turn("Which words did I ask you to remember? Reply with only the words.")
    r.close()
    save("rewind", r.lines, cwd, keep)
    print("  source", source, "fork", f.session_id, "rewind", r.session_id, "at", first_turn_end, flush=True)

if __name__ == "__main__":
    which, keep = sys.argv[1], "--keep" in sys.argv
    for n in (list(SCENARIOS) + ["branches"] if which == "all" else [which]):
        print("==", n, flush=True)
        run_branches(keep) if n == "branches" else run(n, keep)

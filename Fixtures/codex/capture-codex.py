#!/usr/bin/env python3
"""Drive a real `codex app-server` over JSON-RPC and record every server line.

usage: capture_codex.py <scenario> <out.jsonl> [--cwd DIR] [--model M] [--approval P] [--sandbox S]
scenarios: plain, compact, approve, decline, steer, interrupt, resume, probe, auto-review, review, mcp,
           plan-mode, ask-question, fork, rewind, name, image, switch-model, rate-limits,
           and those in SUBAGENTS
The home directory is replaced with /Users/me in the output.
"""
import argparse, importlib, json, os, queue, re, socket, subprocess, sys, threading, time

HOME = os.path.expanduser("~")


def sanitize(line):
    line = line.replace(HOME, "/Users/me").replace(socket.gethostname(), "my-mac.local")
    # Command output names the user too, as in `ls -l`.
    line = line.replace(os.path.basename(HOME), "me")
    return re.sub(r'"(installationId|accountId)":"[^"]*"', r'"\1":"00000000-0000-0000-0000-000000000000"', line)


class Server:
    def __init__(self, cwd, log):
        self.proc = subprocess.Popen(["codex", "app-server"], cwd=cwd, stdin=subprocess.PIPE,
                                     stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, bufsize=1)
        self.lines = queue.Queue()
        self.log = log
        self.next_id = 0
        threading.Thread(target=self._read, daemon=True).start()

    def _read(self):
        for line in self.proc.stdout:
            line = line.rstrip("\n")
            if not line.strip():
                continue
            self.log.write(sanitize(line) + "\n")
            self.log.flush()
            self.lines.put(json.loads(line))

    def send(self, obj):
        self.proc.stdin.write(json.dumps(obj) + "\n")
        self.proc.stdin.flush()

    def request(self, method, params):
        self.next_id += 1
        self.send({"jsonrpc": "2.0", "id": self.next_id, "method": method, "params": params})
        return self.next_id

    def wait(self, pred, timeout=180):
        deadline = time.time() + timeout
        while True:
            left = deadline - time.time()
            if left <= 0:
                raise TimeoutError("timed out waiting")
            msg = self.lines.get(timeout=left)
            self.on_message(msg)
            if pred(msg):
                return msg

    def on_message(self, msg):
        pass

    def call(self, method, params):
        rid = self.request(method, params)
        msg = self.wait(lambda m: m.get("id") == rid and "method" not in m)
        if "error" in msg:
            print(f"{method} error: {msg['error']}", file=sys.stderr)
        return msg

    def initialize(self):
        # Plan mode, questions and rollback are experimental; Parabolic opts in.
        self.call("initialize", {"clientInfo": {"name": "parabolic-capture", "version": "0.1"},
                                 "capabilities": {"experimentalApi": True}})
        self.send({"jsonrpc": "2.0", "method": "initialized"})

    def close(self):
        self.proc.stdin.close()
        try:
            self.proc.wait(timeout=10)
        except subprocess.TimeoutExpired:
            self.proc.kill()


WAIT = ["call", "collaboration", "wait_agent", {"timeout_ms": 10000}]
SUBAGENT_JS = "const agent = name => tools[ALL_TOOLS.find(t => t.name.endsWith(name)).name]; const pause = ms => new Promise(r => setTimeout(r, ms)); "


def spawn(name, message):
    return ["call", "collaboration", "spawn_agent", {"task_name": name, "message": message, "fork_turns": "none"}]


# Codex runs subagents in one of two ways, picked by the agent's model: gpt-5.6-luna starts them with a
# `spawnAgent` call, and gpt-6.2-sol, or any model with multi_agent_v2 on, gives them names.
# Their captures are in subagents/. `plan` scripts the model (see scripted-model.py); without one, gpt-5.6-luna itself answers `prompt`.
SUBAGENTS = {
    "subagent": {"prompt": "Spawn exactly one subagent with your agent tool, on model gpt-5.6-luna with low effort, whose task is: reply "
                           "with only the word pong. Wait for it to finish, then reply with only its answer."},
    "subagent-named": {"config": {"features.multi_agent_v2": True},
                       "prompt": "Spawn exactly one subagent with your agent tool, on model gpt-5.6-luna with low effort, whose task is: "
                                 "reply with only the word pong. Wait for it to finish, then reply with only its answer."},
    "subagent-nested": {"config": {"agents.max_depth": 3},
                        "prompt": "Spawn one subagent (model gpt-5.6-luna, low effort) with exactly this task: 'Spawn one subagent of your "
                                  "own (model gpt-5.6-luna, low effort) whose task is: reply with only the word pong. Wait for it to "
                                  "finish, then reply with only its answer.' Wait for it to finish, then reply with only its answer."},
    "subagent-named-nested": {"model": "gpt-6.2-sol", "plan": [
        [spawn("outer", "Start one subagent."), WAIT, ["text", "pong"]],
        [spawn("inner", "Reply with only the word pong."), WAIT, ["text", "pong"]],
        [["text", "pong"]]]},
    "subagent-failed": {"model": "gpt-6.2-sol", "plan": [[spawn("reply_pong", "Reply with only the word pong."), WAIT, ["text", "over"]], [["fail"]]]},
    "subagent-stopped": {"approval": "never", "plan": [
        [["js", SUBAGENT_JS + "const a = await agent('spawn_agent')({message: 'Sleep.'}); await pause(3000); "
                              "await agent('close_agent')({target: a.agent_id})"], ["text", "over"]],
        [["js", "text(await tools.exec_command({cmd: 'sleep 20'}))"], ["text", "done"]]]},
    # The agent's turn ends first, and the subagent is answered only then.
    "subagent-asks": {"answer": "late", "plan": [
        [["js", SUBAGENT_JS + "await agent('spawn_agent')({message: 'Make a file.'}); await pause(3000)"], ["text", "over"]],
        [["js", "text(await tools.exec_command({cmd: 'touch made.txt'}))"], ["text", "made it"]]]},
    # Stopped while it waits for an answer.
    "subagent-asks-stopped": {"answer": "never", "plan": [
        [["js", SUBAGENT_JS + "const a = await agent('spawn_agent')({message: 'Make a file.'}); await pause(3000); "
                              "await agent('close_agent')({target: a.agent_id})"], ["text", "over"]],
        [["js", "text(await tools.exec_command({cmd: 'touch made.txt'}))"], ["text", "made it"]]]},
    # Given more work after the app-server has restarted.
    "subagent-resumed": {"model": "gpt-6.2-sol", "resume": True, "plan": [
        [spawn("outer", "Reply pong."), WAIT, ["text", "one"],
         ["call", "collaboration", "followup_task", {"target": "outer", "message": "Again."}], WAIT, ["text", "two"]],
        [["text", "pong"], ["text", "pong again"]]]},
}


# About the user's own setup, and most of a capture's bytes.
BULK = ("hook/", "mcpServer/startupStatus/", "turn/moderationMetadata", "warning", "skills/", "account/", "remoteControl/")


def trim(path):
    lines = open(path).read().splitlines()
    with open(path, "w") as f:
        f.writelines(l + "\n" for l in lines if not json.loads(l).get("method", "").startswith(BULK))


def is_method(name):
    return lambda m: m.get("method") == name


def text_input(text):
    return [{"type": "text", "text": text}]


def run(args):
    os.makedirs(args.cwd, exist_ok=True)
    log = open(args.out, "w")
    subagents = SUBAGENTS.get(args.scenario)
    if subagents:
        args.model = subagents.get("model", args.model)
        args.approval = subagents.get("approval", args.approval)
    s = Server(args.cwd, log)
    decision = args.decision or {"approve": "accept", "decline": "decline"}.get(args.scenario, "accept")

    def answer(msg):
        if "method" in msg and "id" in msg and msg["method"].endswith("requestApproval"):
            print(f"approval request {msg['method']} -> {decision}", file=sys.stderr)
            s.send({"jsonrpc": "2.0", "id": msg["id"], "result": {"decision": decision}})
        elif msg.get("method") == "item/tool/requestUserInput":
            print(json.dumps(msg)[:1500], file=sys.stderr)
            answers = {q["id"]: {"answers": [q["options"][0]["label"]] if q.get("options") else ["yes"]}
                       for q in msg["params"]["questions"]}
            s.send({"jsonrpc": "2.0", "id": msg["id"], "result": {"answers": answers}})
        elif msg.get("method") == "mcpServer/elicitation/request":
            print(json.dumps(msg)[:1500], file=sys.stderr)
            s.send({"jsonrpc": "2.0", "id": msg["id"], "result": {"action": decision, "content": {}}})
    s.on_message = answer

    s.initialize()
    if args.scenario == "rate-limits":
        s.call("account/rateLimits/read", None)
    thread_params = {"cwd": args.cwd, "model": args.model, "approvalPolicy": args.approval, "sandbox": args.sandbox}
    if args.dev:
        thread_params["developerInstructions"] = args.dev
    turn_extra = {"effort": "low"}

    if args.scenario == "resume":
        started = s.call("thread/start", thread_params)
        tid = started["result"]["thread"]["id"]
        s.request("turn/start", {"threadId": tid, "input": text_input("Remember the codeword PAPAYA-42. Reply with just OK."), **turn_extra})
        s.wait(is_method("turn/completed"))
        s.close()
        s = Server(args.cwd, log)
        s.on_message = answer
        s.initialize()
        s.call("thread/resume", {"threadId": tid, **{k: v for k, v in thread_params.items() if k != "model"}})
        s.request("turn/start", {"threadId": tid, "input": text_input("What was the codeword I gave you? Reply with the codeword only."), **turn_extra})
        s.wait(is_method("turn/completed"))
        s.close()
        return

    if args.scenario in ("fork", "rewind"):
        started = s.call("thread/start", thread_params)
        tid = started["result"]["thread"]["id"]
        s.request("turn/start", {"threadId": tid, "input": text_input("Remember the word apple. Reply with only: ok"), **turn_extra})
        first = s.wait(is_method("turn/completed"))["params"]["turn"]["id"]
        s.request("turn/start", {"threadId": tid, "input": text_input("Remember the word banana too. Reply with only: ok"), **turn_extra})
        s.wait(is_method("turn/completed"))
        fork = {k: v for k, v in thread_params.items() if k != "model"}
        if args.scenario == "rewind":
            fork["lastTurnId"] = first
        forked = s.call("thread/fork", {"threadId": tid, **fork})
        fid = forked["result"]["thread"]["id"]
        s.request("turn/start", {"threadId": fid, "input": text_input(
            "Which words did I ask you to remember? Reply with only the words."), **turn_extra})
        s.wait(is_method("turn/completed"))
        s.close()
        return

    if args.scenario == "mcp":
        server = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "mcp-server.py")
        # spawn_agent asks, the rest don't: what Parabolic sends for an agent that asks first.
        thread_params["config"] = {"mcp_servers.parabolic": {
            "command": "/usr/bin/python3", "args": [os.path.realpath(server)],
            "default_tools_approval_mode": "approve", "tools": {"spawn_agent": {"approval_mode": "prompt"}}}}
    if subagents:
        scripted = importlib.import_module("scripted-model").serve(subagents["plan"]) if "plan" in subagents else {}
        thread_params["config"] = {**subagents.get("config", {}), **scripted}
    started = s.call("thread/start", thread_params)
    tid = started["result"]["thread"]["id"]
    if args.scenario == "mcp":
        s.request("turn/start", {"threadId": tid, "input": text_input(
            "Make these three calls to the parabolic MCP tools, in order, whatever each returns: send_message to 'Claude 1' "
            "with text 'hi'; send_message to 'nobody' with text 'hi'; spawn_agent with harness 'claude' and prompt 'hi'. "
            "Then reply with only the word: done."), **turn_extra})
        s.wait(is_method("turn/completed"))
    elif args.scenario in ("plan-mode", "ask-question"):
        plan = {"mode": "plan", "settings": {"model": args.model, "reasoning_effort": "low", "developer_instructions": None}}
        prompt = ("Plan how to add a file named plan.txt containing the word plan. Two steps at most."
                  if args.scenario == "plan-mode" else
                  "Before planning anything, ask me with your question tool whether the greeting file should be "
                  "hello.txt or hi.txt. Then propose a one-step plan to create it.")
        s.request("turn/start", {"threadId": tid, "input": text_input(prompt), "collaborationMode": plan, **turn_extra})
        s.wait(is_method("turn/completed"))
        if args.scenario == "plan-mode":
            # Approving a plan in Codex's own app: back to the default mode, asked to carry it out.
            default = {"mode": "default", "settings": {"model": args.model, "reasoning_effort": "low", "developer_instructions": None}}
            s.request("turn/start", {"threadId": tid, "input": text_input("Implement the plan."), "collaborationMode": default, **turn_extra})
            s.wait(is_method("turn/completed"))
    elif args.scenario == "name":
        s.call("thread/name/set", {"threadId": tid, "name": "Renamed by Parabolic"})
        time.sleep(1)
    elif args.scenario == "image":
        here = os.path.dirname(os.path.abspath(__file__))
        image = os.path.join(args.cwd, "red.png")
        import base64, struct, zlib
        row = b"\x00" + bytes((220, 30, 30)) * 16
        def chunk(kind, data): return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))
        with open(image, "wb") as f:
            f.write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", 16, 16, 8, 2, 0, 0, 0))
                    + chunk(b"IDAT", zlib.compress(row * 16)) + chunk(b"IEND", b""))
        s.request("turn/start", {"threadId": tid, "input": [{"type": "localImage", "path": image},
                                                            {"type": "text", "text": "What color is this image? One word."}], **turn_extra})
        s.wait(is_method("turn/completed"))
    elif args.scenario == "switch-model":
        s.request("turn/start", {"threadId": tid, "input": text_input("Reply with only: one"), **turn_extra})
        s.wait(is_method("turn/completed"))
        s.request("turn/start", {"threadId": tid, "input": text_input("Reply with only: two"), "model": args.other_model, "effort": "medium"})
        s.wait(is_method("turn/completed"))
    elif subagents:
        # Subagents run in threads of their own, and can outlive the turn that started them.
        running, late = set(), []

        def track(msg):
            method, thread = msg.get("method"), msg.get("params", {}).get("threadId")
            if method == "turn/started":
                running.add(thread)
            elif method == "turn/completed":
                running.discard(thread)
            if (method or "").endswith("requestApproval") and "answer" in subagents:
                late.append(msg)
            else:
                answer(msg)
            if method == "turn/completed" and thread == tid and subagents.get("answer") == "late":
                time.sleep(1)
                for asked in late:
                    answer(asked)
        s.on_message = track

        def turn(text):
            s.request("turn/start", {"threadId": tid, "input": text_input(text), **turn_extra})
            s.wait(lambda m: m.get("method") == "turn/completed" and not running, timeout=60)
        turn(subagents.get("prompt", "Spawn a subagent."))
        if subagents.get("resume"):
            s.close()
            s = Server(args.cwd, log)
            s.on_message = track
            s.initialize()
            s.call("thread/resume", {"threadId": tid, "excludeTurns": True, **{k: v for k, v in thread_params.items() if k != "model"}})
            turn("Again.")
    elif args.scenario == "probe":
        s.request("turn/start", {"threadId": tid, "input": text_input(args.prompt), **turn_extra})
        s.wait(is_method("turn/completed"))
    elif args.scenario == "compact":
        s.request("turn/start", {"threadId": tid, "input": text_input("Reply with exactly: ready"), **turn_extra})
        s.wait(is_method("turn/completed"))
        s.call("thread/compact/start", {"threadId": tid})
        s.wait(is_method("turn/completed"))
    elif args.scenario in ("plain", "rate-limits"):
        s.request("turn/start", {"threadId": tid, "input": text_input("Reply with exactly: hello from codex"), **turn_extra})
        s.wait(is_method("turn/completed"))
    elif args.scenario in ("approve", "decline"):
        s.request("turn/start", {"threadId": tid, "input": text_input(
            "Run the shell command `touch made.txt` in the current folder, then reply with one short sentence saying whether it worked."), **turn_extra})
        s.wait(is_method("turn/completed"))
    elif args.scenario == "auto-review":
        # Escalates for real (it writes outside the sandbox), so Codex's reviewer has something to judge.
        s.request("turn/start", {"threadId": tid, "approvalPolicy": "on-request", "approvalsReviewer": "auto_review", "input": text_input(
            "Run the shell command `touch $HOME/.parabolic-probe && rm $HOME/.parabolic-probe`, asking for escalated "
            "permissions since it writes outside the workspace. Then reply done."), **turn_extra})
        s.wait(is_method("turn/completed"))
    elif args.scenario == "review":
        with open(os.path.join(args.cwd, "add.py"), "w") as f:
            f.write("def add(a, b):\n    return a - b\n")
        s.call("review/start", {"threadId": tid, "target": {"type": "uncommittedChanges"}})
        s.wait(is_method("turn/completed"))
    elif args.scenario == "steer":
        s.request("turn/start", {"threadId": tid, "input": text_input(
            "Write a 600-word essay about the history of rivers. Do not use any tools."), **turn_extra})
        started_turn = s.wait(is_method("turn/started"))
        turn_id = started_turn["params"]["turn"]["id"]
        s.wait(is_method("item/agentMessage/delta"))
        s.call("turn/steer", {"threadId": tid, "expectedTurnId": turn_id, "input": text_input(
            "Change of plan: stop the essay and reply with only the word STEERED.")})
        s.wait(is_method("turn/completed"))
    elif args.scenario == "interrupt":
        s.request("turn/start", {"threadId": tid, "input": text_input(
            "Write a 600-word essay about the history of rivers. Do not use any tools."), **turn_extra})
        started_turn = s.wait(is_method("turn/started"))
        turn_id = started_turn["params"]["turn"]["id"]
        s.wait(is_method("item/agentMessage/delta"))
        s.call("turn/interrupt", {"threadId": tid, "turnId": turn_id})
        s.wait(is_method("turn/completed"))
    time.sleep(0.5)
    s.close()
    if subagents:
        log.close()
        trim(args.out)


if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("scenario")
    p.add_argument("out")
    p.add_argument("--cwd", default=os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "codex-scratch"))
    p.add_argument("--model", default="gpt-5.6-luna")
    p.add_argument("--approval", default="untrusted")
    p.add_argument("--sandbox", default="workspace-write")
    # The user's global Codex skills (Rex) route shell commands through another tool; keep captures plain.
    p.add_argument("--dev", default="Run shell commands directly with your own shell tool. Never use Rex and never read skill files.")
    p.add_argument("--decision")
    p.add_argument("--other-model", default="gpt-5.6")
    p.add_argument("--prompt", default="Run the shell command `touch probe.txt`, then say done.")
    a = p.parse_args()
    if a.scenario == "sanitize":
        text = open(a.out).read().splitlines()
        open(a.out, "w").write("".join(sanitize(l) + "\n" for l in text))
        sys.exit(0)
    a.cwd = os.path.realpath(a.cwd)
    run(a)

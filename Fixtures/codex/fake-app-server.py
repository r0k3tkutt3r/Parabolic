"""A scripted stand-in for `codex app-server`, for CodexHarnessTests. The first word of a turn's
text picks what the turn does: hello, approve, policy, config, mcp, ask, params, init, opened, name, limits, plan, overtake, ghost, die,
injected, refuse-injection, slow-compaction, subagent, early-subagent, busy-subagent, running, stray, stray-count, stray-bytes."""
import json, sys, time

threads = 0
turns = 0
waiting = {}  # server request id -> (thread, turn, item)
active = {}   # thread -> turn
reviewing = set()
opened = {}   # thread -> the params it was started with
names = {}    # thread -> the name it was given
initialized = {}  # the initialize params
plan = "plus"
overtaken = False
injected = {}    # thread -> the items put in its history
injects = True
slow = False      # a compaction runs until it's interrupted


def out(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()


def note(method, **params):
    out({"method": method, "params": params})


def finish(thread, turn, text, status="completed"):
    note("item/completed", threadId=thread, turnId=turn, item={"type": "agentMessage", "id": f"msg-{turn}", "text": text})
    note("turn/completed", threadId=thread, turn={"id": turn, "status": status, "error": None, "durationMs": 5})
    active.pop(thread, None)


for raw in sys.stdin:
    msg = json.loads(raw)
    method, params, rid = msg.get("method"), msg.get("params") or {}, msg.get("id")
    if method is None:
        thread, turn, item = waiting.pop(rid)
        note("serverRequest/resolved", threadId=thread, requestId=rid)
        if "answers" in msg.get("result", {}):
            finish(thread, turn, json.dumps(msg["result"], sort_keys=True, separators=(",", ":")))
            continue
        if "error" in msg or "action" in msg["result"]:
            finish(thread, turn, "rejected" if "error" in msg else f"action:{msg['result']['action']}")
            continue
        decision = msg["result"]["decision"]
        status = "declined" if decision == "decline" else "completed"
        note("item/completed", threadId=thread, turnId=turn,
             item={"type": "commandExecution", "id": item, "command": "/bin/zsh -lc 'touch x'", "status": status,
                   "exitCode": 0 if status == "completed" else None, "aggregatedOutput": ""})
        finish(thread, turn, f"done:{decision}")
    elif method == "initialize":
        initialized.update(params)
        out({"id": rid, "result": {"userAgent": "fake"}})
    elif method == "initialized":
        pass
    elif method == "account/rateLimits/read":
        codex = {"limitId": "codex", "primary": {"usedPercent": 10, "windowDurationMins": 300, "resetsAt": 1000},
                 "secondary": {"usedPercent": 20, "windowDurationMins": 10080, "resetsAt": 2000}}
        if plan == "free":
            codex = {"limitId": "codex", "primary": {"usedPercent": 30, "windowDurationMins": 43200, "resetsAt": 3000}}
        out({"id": rid, "result": {"rateLimits": codex, "rateLimitsByLimitId": {"codex": codex}}})
        if overtaken:
            note("account/rateLimits/updated", rateLimits={"limitId": "codex", "primary": dict(codex["primary"], usedPercent=85)})
    elif method == "model/list":
        out({"id": rid, "result": {"nextCursor": None, "data": [
            {"id": "small", "isDefault": False}, {"id": "secret", "hidden": True}, {"id": "big", "isDefault": True}]}})
    elif method == "config/read":
        mine = "Be terse." if params["cwd"].endswith("instructed") else None
        out({"id": rid, "result": {"config": {"developer_instructions": mine}, "origins": {}}})
    elif method == "thread/list":
        page = {"nextCursor": "2", "data": [
            {"id": "t-2", "name": "Named", "preview": "hi", "updatedAt": 2000, "originator": "codex-tui"},
            {"id": "own", "name": None, "preview": "hi", "updatedAt": 1500, "originator": "parabolic"}]}
        if params.get("cursor"):
            page = {"nextCursor": None, "data": [
                {"id": "t-1", "name": None, "preview": "Fix the parser\nplease", "updatedAt": 1000, "originator": "codex-tui"}]}
        out({"id": rid, "result": page})
    elif method == "thread/read":
        out({"id": rid, "result": {"thread": {"id": params["threadId"], "turns": [{"id": "turn-a", "status": "completed", "items": [
            {"type": "userMessage", "id": "u", "content": [{"type": "text", "text": "Fix it"}, {"type": "localImage", "path": "/a.png"}]},
            {"type": "reasoning", "id": "r", "content": ["hm"]},
            {"type": "agentMessage", "id": "a", "text": "Fixed."}]}]}}})
    elif method == "thread/start":
        threads += 1
        thread = f"thread-{threads}"
        opened[thread] = params
        out({"id": rid, "result": {"thread": {"id": thread}, "model": params.get("model") or "fake-default"}})
        note("thread/started", threadId=thread)
    elif method == "thread/fork":
        threads += 1
        thread = f"thread-{threads}"
        opened[thread] = dict(params, method=method)
        out({"id": rid, "result": {"thread": {"id": thread}, "model": "fake-default"}})
    elif method == "thread/name/set":
        names[params["threadId"]] = params["name"]
        out({"id": rid, "result": {}})
        note("thread/name/updated", threadId=params["threadId"], threadName=params["name"])
    elif method == "thread/resume":
        if params["threadId"] == "missing":
            out({"id": rid, "error": {"code": -32600, "message": "no rollout found for thread id missing"}})
        elif params["threadId"] == "broken":
            out({"id": rid, "error": {"code": -32600, "message": "failed to read thread"}})
        else:
            out({"id": rid, "result": {"thread": {"id": params["threadId"]}, "model": "fake-default"}})
    elif method == "turn/start":
        thread = params["threadId"]
        text = [item["text"] for item in params["input"] if item["type"] == "text"][-1]
        turns += 1
        turn = f"turn-{turns}"
        out({"id": rid, "result": {"turn": {"id": turn}}})
        active[thread] = turn
        note("turn/started", threadId=thread, turn={"id": turn, "status": "inProgress"})
        word = text.split()[0]
        if word == "policy":
            finish(thread, turn, f"{params.get('approvalPolicy')}/{params.get('approvalsReviewer')}")
        elif word == "config":
            finish(thread, turn, json.dumps([opened[thread].get("config"), opened[thread].get("developerInstructions")]))
        elif word in ("mcp", "form"):
            # As Codex asks to run an MCP tool; "form" is an MCP server's own question.
            ask = 100 + turns
            waiting[ask] = (thread, turn, None)
            meta = {"codex_approval_kind": "mcp_tool_call", "tool_name": "spawn_agent", "tool_params": {"harness": "claude", "prompt": "hi"}}
            out({"id": ask, "method": "mcpServer/elicitation/request",
                 "params": {"threadId": thread, "turnId": turn, "serverName": "parabolic", "mode": "form", "message": "Allow?",
                            "requestedSchema": {"type": "object", "properties": {}}, "_meta": meta if word == "mcp" else None}})
        elif word == "params":
            keys = ("model", "effort", "collaborationMode", "input", "approvalPolicy")
            finish(thread, turn, json.dumps({k: params.get(k) for k in keys}, sort_keys=True))
        elif word == "init":
            finish(thread, turn, json.dumps(initialized, sort_keys=True))
        elif word == "opened":
            finish(thread, turn, json.dumps(opened.get(thread), sort_keys=True))
        elif word == "name":
            finish(thread, turn, names.get(thread, ""))
        elif word == "ask":
            ask = 100 + turns
            waiting[ask] = (thread, turn, None)
            out({"id": ask, "method": "item/tool/requestUserInput",
                 "params": {"threadId": thread, "turnId": turn, "itemId": f"ask-{turn}", "isBlocking": True,
                            "questions": [{"id": "file", "header": "File", "question": "Which file?", "isOther": True,
                                           "isSecret": False, "options": [{"label": "a.txt", "description": "The first"},
                                                                          {"label": "b.txt", "description": "The second"}]}]}})
        elif word == "limits":
            # Server-wide and sparse: no thread, and only the window that moved.
            note("account/rateLimits/updated", rateLimits={"limitId": "codex", "primary":
                 {"usedPercent": 85, "windowDurationMins": 300, "resetsAt": 1000}, "secondary": None})
            finish(thread, turn, "ok")
        elif word == "plan":
            plan = "free"
            note("account/updated", authMode="chatgpt", planType=plan)
            finish(thread, turn, "ok")
        elif word == "overtake":
            # The next read's answer comes with an update right behind it.
            overtaken = True
            finish(thread, turn, "ok")
        elif word == "refuse-injection":
            injects = False
            finish(thread, turn, "ok")
        elif word == "slow-compaction":
            slow = True
            finish(thread, turn, "ok")
        elif word == "injected":
            finish(thread, turn, json.dumps(injected.get(thread, []), sort_keys=True))
        elif word == "hello":
            finish(thread, turn, f"hi from {thread}")
        elif word == "approve":
            item = f"exec-{turn}"
            note("item/started", threadId=thread, turnId=turn,
                 item={"type": "commandExecution", "id": item, "command": "/bin/zsh -lc 'touch x'", "status": "inProgress"})
            ask = 100 + turns
            waiting[ask] = (thread, turn, item)
            out({"id": ask, "method": "item/commandExecution/requestApproval",
                 "params": {"threadId": thread, "turnId": turn, "itemId": item, "command": "/bin/zsh -lc 'touch x'"}})
        elif word in ("subagent", "early-subagent", "busy-subagent"):
            # A subagent, which asks before its command and outlives the turn unless the answer comes first.
            child, item = f"{thread}-sub", f"exec-sub-{turn}"
            spawn = {"type": "collabAgentToolCall", "id": f"spawn-{turn}", "tool": "spawnAgent", "status": "completed",
                     "senderThreadId": thread, "receiverThreadIds": [child], "prompt": "Touch x", "model": "small"}
            if word != "early-subagent":
                note("item/completed", threadId=thread, turnId=turn, item=spawn)
            active[child] = f"sub-{turn}"
            note("turn/started", threadId=child, turn={"id": f"sub-{turn}", "status": "inProgress"})
            note("item/started", threadId=child, turnId=f"sub-{turn}",
                 item={"type": "commandExecution", "id": item, "command": "touch x", "status": "inProgress"})
            ask = 100 + turns
            waiting[ask] = (child, f"sub-{turn}", item)
            out({"id": ask, "method": "item/commandExecution/requestApproval",
                 "params": {"threadId": child, "turnId": f"sub-{turn}", "itemId": item, "command": "/bin/zsh -lc 'touch x'"}})
            if word == "early-subagent":
                note("item/completed", threadId=thread, turnId=turn, item=spawn)
            if word != "busy-subagent":
                finish(thread, turn, "spawned")
        elif word == "running":
            finish(thread, turn, " ".join(sorted(t for t in active if t != thread)))
        elif word in ("stray", "stray-count", "stray-bytes"):
            # Asked in a thread that belongs to no agent.
            waiting[100 + turns] = (thread, turn, None)
            out({"id": 100 + turns, "method": "item/commandExecution/requestApproval",
                 "params": {"threadId": "nobody", "turnId": "t", "itemId": "i", "command": "touch x"}})
            if word != "stray":
                count, size = (256, 0) if word == "stray-count" else (4, 300_000)
                for _ in range(count):
                    note("thread/status/changed", threadId="noise", extra="x" * size)
                note("item/completed", threadId=thread, turnId=turn,
                     item={"type": "collabAgentToolCall", "id": f"spawn-{turn}", "tool": "spawnAgent",
                           "status": "completed", "receiverThreadIds": ["nobody"], "prompt": "Claim the thread"})
        elif word == "ghost":
            # Ends the turn without telling the client, as when turn/completed is still in flight.
            active.pop(thread, None)
        elif word == "die":
            sys.stderr.write("boom\n")
            sys.stderr.flush()
            sys.exit(3)
    elif method == "review/start":
        # As Codex does: the answer names one turn, turn/started another, and only the second can be interrupted.
        thread, target = params["threadId"], params["target"]
        turns += 1
        turn = f"turn-{turns}"
        out({"id": rid, "result": {"turn": {"id": f"outer-{turn}"}}})
        active[thread] = turn
        reviewing.add(thread)
        note("item/started", threadId=thread, item={"type": "enteredReviewMode", "id": f"review-{turn}",
                                                    "review": target.get("instructions") or target["type"]})
        time.sleep(0.1)  # long enough for a stop to arrive before the turn is named
        note("turn/started", threadId=thread, turn={"id": turn, "status": "inProgress"})
    elif method == "turn/steer":
        thread = params["threadId"]
        if thread in reviewing:
            out({"id": rid, "error": {"code": -32600, "message": "cannot steer a review turn"}})
        elif active.get(thread) != params["expectedTurnId"]:
            out({"id": rid, "error": {"code": -32600, "message": "no active turn"}})
        else:
            out({"id": rid, "result": {"turnId": params["expectedTurnId"]}})
            finish(thread, params["expectedTurnId"], "steered:" + params["input"][0]["text"])
    elif method == "turn/interrupt":
        if params["turnId"] != active.get(params["threadId"]):
            out({"id": rid, "error": {"code": -32600, "message": "expected active turn id"}})
            continue
        out({"id": rid, "result": {}})
        reviewing.discard(params["threadId"])
        finish(params["threadId"], params["turnId"], "", status="interrupted")
    elif method == "thread/compact/start":
        out({"id": rid, "result": {}})
        thread = params["threadId"]
        turns += 1
        turn = f"turn-{turns}"
        note("turn/started", threadId=thread, turn={"id": turn, "status": "inProgress"})
        item = {"type": "contextCompaction", "id": f"compact-{turn}"}
        note("item/started", threadId=thread, turnId=turn, item=item)
        if slow:
            active[thread] = turn
            continue
        note("item/completed", threadId=thread, turnId=turn, item=item)
        note("turn/completed", threadId=thread, turn={"id": turn, "status": "completed", "error": None, "durationMs": 5})
    elif method == "thread/inject_items":
        if injects:
            time.sleep(0.1)  # long enough for a turn's end reported too soon to show
            injected.setdefault(params["threadId"], []).extend(params["items"])
            out({"id": rid, "result": {}})
        else:
            out({"id": rid, "error": {"code": -32600, "message": "no injecting"}})
    elif method == "thread/unsubscribe":
        out({"id": rid, "result": {"status": "unsubscribed"}})
    else:
        out({"id": rid, "error": {"code": -32601, "message": f"unknown method {method}"}})

"""A scripted stand-in for `codex app-server`, for CodexHarnessTests. The first word of a turn's
text picks what the turn does: hello, approve, policy, long, ghost, die."""
import json, sys, time

threads = 0
turns = 0
waiting = {}  # server request id -> (thread, turn, item)
active = {}   # thread -> turn
reviewing = set()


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
        decision = msg["result"]["decision"]
        note("serverRequest/resolved", threadId=thread, requestId=rid)
        status = "declined" if decision == "decline" else "completed"
        note("item/completed", threadId=thread, turnId=turn,
             item={"type": "commandExecution", "id": item, "command": "/bin/zsh -lc 'touch x'", "status": status,
                   "exitCode": 0 if status == "completed" else None, "aggregatedOutput": ""})
        finish(thread, turn, f"done:{decision}")
    elif method == "initialize":
        out({"id": rid, "result": {"userAgent": "fake"}})
    elif method == "initialized":
        pass
    elif method == "model/list":
        out({"id": rid, "result": {"nextCursor": None, "data": [
            {"id": "small", "isDefault": False}, {"id": "secret", "hidden": True}, {"id": "big", "isDefault": True}]}})
    elif method == "thread/start":
        threads += 1
        thread = f"thread-{threads}"
        out({"id": rid, "result": {"thread": {"id": thread}, "model": params.get("model") or "fake-default"}})
        note("thread/started", threadId=thread)
    elif method == "thread/resume":
        if params["threadId"] == "missing":
            out({"id": rid, "error": {"code": -32600, "message": "no rollout found"}})
        else:
            out({"id": rid, "result": {"thread": {"id": params["threadId"]}, "model": "fake-default"}})
    elif method == "turn/start":
        thread, text = params["threadId"], params["input"][0]["text"]
        turns += 1
        turn = f"turn-{turns}"
        out({"id": rid, "result": {"turn": {"id": turn}}})
        active[thread] = turn
        note("turn/started", threadId=thread, turn={"id": turn, "status": "inProgress"})
        word = text.split()[0]
        if word == "policy":
            finish(thread, turn, f"{params.get('approvalPolicy')}/{params.get('approvalsReviewer')}")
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
        note("item/completed", threadId=thread, turnId=turn, item=item)
        note("turn/completed", threadId=thread, turn={"id": turn, "status": "completed", "error": None, "durationMs": 5})
    elif method == "thread/unsubscribe":
        out({"id": rid, "result": {"status": "unsubscribed"}})
    else:
        out({"id": rid, "error": {"code": -32601, "message": f"unknown method {method}"}})

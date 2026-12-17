#!/usr/bin/env python3
"""A stand-in for `parabolic-mcp`, so the capture scripts can record how each CLI reports a call to
the bridge without the app running. Answers every tool call with one line of text."""
import json, sys

AGENT = {"type": "object", "properties": {"to": {"type": "string"}, "text": {"type": "string"}}, "required": ["to", "text"]}
SPAWN = {"type": "object", "properties": {"harness": {"type": "string"}, "prompt": {"type": "string"}}, "required": ["harness", "prompt"]}
TOOLS = [{"name": "send_message", "description": "Sends a message to another agent.", "inputSchema": AGENT},
         {"name": "spawn_agent", "description": "Starts a new agent.", "inputSchema": SPAWN}]

for line in sys.stdin:
    msg = json.loads(line)
    if "id" not in msg: continue
    method, params = msg["method"], msg.get("params") or {}
    if method == "initialize":
        result = {"protocolVersion": params["protocolVersion"], "capabilities": {"tools": {}},
                  "serverInfo": {"name": "parabolic", "version": "0"}}
    elif method == "tools/list":
        result = {"tools": TOOLS}
    elif method == "tools/call":
        args = params["arguments"]
        failed = args.get("to") == "nobody"
        text = "No agent is named nobody." if failed else "Delivered." if params["name"] == "send_message" else "Started."
        result = {"content": [{"type": "text", "text": text}], "isError": failed}
    else:
        result = {}
    print(json.dumps({"jsonrpc": "2.0", "id": msg["id"], "result": result}), flush=True)

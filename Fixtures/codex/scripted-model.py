"""A stand-in for the model behind a real `codex app-server`, so capture-codex.py can record what no
prompt brings about reliably, such as a subagent whose turn fails.

`plan` holds each thread's replies in the order the threads first ask: ["text", words],
["js", code for Codex's exec tool], ["call", namespace, tool, arguments], or ["fail"]."""
import http.server, json, threading


def serve(plan):
    """Starts the model on a free port and returns the thread config that points Codex at it."""
    replies, lock = {}, threading.Lock()

    class Handler(http.server.BaseHTTPRequestHandler):
        def log_message(self, *args):
            pass

        def do_POST(self):
            body = json.loads(self.rfile.read(int(self.headers["content-length"])))
            thread = body["client_metadata"]["thread_id"]
            with lock:
                if thread not in replies:
                    replies[thread] = iter(plan[len(replies)])
                reply = next(replies[thread])
                self.server.count += 1
                n = self.server.count
            if reply[0] == "fail":
                return self.answer(400, "application/json", json.dumps({"error": {"message": "The model is unavailable."}}))
            if reply[0] == "text":
                item = {"type": "message", "id": f"msg_{n}", "role": "assistant", "content": [{"type": "output_text", "text": reply[1]}]}
            elif reply[0] == "js":
                item = {"type": "custom_tool_call", "id": f"ctc_{n}", "call_id": f"call_{n}", "name": "exec", "input": reply[1]}
            else:
                item = {"type": "function_call", "id": f"fc_{n}", "call_id": f"call_{n}", "namespace": reply[1], "name": reply[2],
                        "arguments": json.dumps(reply[3])}
            response = {"id": f"resp_{n}", "usage": {"input_tokens": 1, "input_tokens_details": None, "output_tokens": 1,
                                                     "output_tokens_details": None, "total_tokens": 2}}
            events = [{"type": "response.created", "response": {"id": f"resp_{n}"}},
                      {"type": "response.output_item.done", "item": item},
                      {"type": "response.completed", "response": response}]
            self.answer(200, "text/event-stream", "".join(f"event: {e['type']}\ndata: {json.dumps(e)}\n\n" for e in events))

        def answer(self, status, kind, text):
            self.send_response(status)
            self.send_header("content-type", kind)
            self.send_header("content-length", str(len(text)))
            self.end_headers()
            self.wfile.write(text.encode())

    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    server.count = 0
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return {"model_provider": "scripted", "model_providers.scripted": {
        "name": "scripted", "base_url": f"http://127.0.0.1:{server.server_port}/v1", "wire_api": "responses",
        "request_max_retries": 0, "stream_max_retries": 0}}

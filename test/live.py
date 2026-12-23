"""Opt-in live smoke test. Makes one billable Responses request."""
import json
import os
from pathlib import Path
import re
import secrets
import socket
import subprocess
import sys
import threading
import time
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


def api_key(name="OPENAI_API_KEY"):
    if "UFD_ENV_FILE" not in os.environ:
        return os.environ[name]
    for line in Path(os.environ["UFD_ENV_FILE"]).read_text().splitlines():
        match = re.fullmatch(rf"""\s*(?:export\s+)?{re.escape(name)}\s*=\s*['"]?([A-Za-z0-9_.-]+)['"]?\s*(?:#.*)?""", line)
        if match:
            return match[1]
    raise RuntimeError("Missing API credential")


spans = []
metrics = []


class Receiver(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_POST(self):
        raw = self.rfile.read(int(self.headers["Content-Length"]))
        assert b"fixture-private-history" not in raw and b"sk-" not in raw
        if self.path == "/v1/traces":
            spans.extend(json.loads(raw)["resourceSpans"][0]["scopeSpans"][0]["spans"])
        if self.path == "/v1/metrics":
            metrics.extend(json.loads(raw)["resourceMetrics"][0]["scopeMetrics"][0]["metrics"])
        self.send_response(200)
        self.end_headers()
        self.wfile.write(b"{}")


collector = ThreadingHTTPServer(("127.0.0.1", 0), Receiver)
threading.Thread(target=collector.serve_forever, daemon=True).start()
with socket.socket() as sock:
    sock.bind(("127.0.0.1", 0))
    port = sock.getsockname()[1]

token = secrets.token_hex(16)
env = dict(os.environ)
for k in ("DATABASE_URL", "EVALUATOR_URL", "STORE_LARGE_TOOL_RESULTS",
          "OTEL_EXPORTER_OTLP_TRACES_ENDPOINT", "OTEL_EXPORTER_OTLP_METRICS_ENDPOINT"):
    env.pop(k, None)
env.update(AGENT_TOKEN=token, PORT=str(port),
           UFD_OPENAI_MODEL=env.get("UFD_OPENAI_MODEL", "gpt-4.1-mini"),
           OTEL_EXPORTER_OTLP_ENDPOINT=f"http://127.0.0.1:{collector.server_port}")


def request(path, data=None):
    req = urllib.request.Request(f"http://127.0.0.1:{port}" + path,
        data=json.dumps(data).encode() if data else None,
        headers={"Authorization": "Bearer " + token, "Content-Type": "application/json"})
    return urllib.request.urlopen(req, timeout=60)


def read_stream(payload):
    start = time.monotonic()
    events, deltas, times = [], [], []
    with request("/ag-ui/finance", payload) as response:
        assert response.headers.get_content_type() == "text/event-stream"
        for line in response:
            if line.startswith(b"data: "):
                item = json.loads(line[6:])
                events.append(item["type"])
                if events[-1] == "RUN_STARTED":
                    thread = item["threadId"]
                if events[-1] == "TEXT_MESSAGE_CONTENT":
                    if not times:
                        first_ns = time.time_ns()
                    times.append(time.monotonic() - start)
                    deltas.append(item["delta"])
                if events[-1] == "RUN_FINISHED":
                    finished = time.monotonic() - start
    assert events[0] == "RUN_STARTED" and events[-1] == "RUN_FINISHED", events[-2:]
    assert events.count("RUN_FINISHED") == 1 and "RUN_ERROR" not in events
    return "".join(deltas), times, finished, first_ns, thread


def policy_smoke(cli: str) -> None:
    """One Jev call through a shared judgment, followed by offline CLI runs."""
    import tempfile
    with tempfile.TemporaryDirectory() as folder:
        def invoke(cmd, data, *args, environment=None):
            path = Path(folder) / (cmd + ".json")
            path.write_text(json.dumps(data))
            result = subprocess.check_output([cli, cmd, "examples/policy.json", path, *args],
                env=dict(environment or {"PATH": os.environ["PATH"]}, OTEL_EXPORTER_OTLP_ENDPOINT=env["OTEL_EXPORTER_OTLP_ENDPOINT"]))
            return json.loads(result)

        evidence = "The same payment posted twice. Confirmed duplicate transaction."
        data = dict(has_history=True, age_days=10, quality=95, evidence=evidence)
        saved = invoke("evaluate", data, environment={"PATH":os.environ["PATH"],
                       "JEV_API_KEY":api_key("JEV_API_KEY"), "UFD_DECISION_MODEL":"jev-1.14.0"})
        assert evidence not in json.dumps(saved)
        nodes = {n["id"]:n for n in saved["nodes"]}
        assert saved["outcome"] == "duplicate"
        assert nodes["distribution"]["outcome"] == nodes["selected"]["outcome"]
        assert nodes["classify"]["outcome"]["evaluator_version"] == "jev-1.14.0"
        assert invoke("replay", saved)["outcome"] == saved["outcome"]
        thresholds = Path(folder) / "thresholds.json"
        thresholds.write_text(json.dumps({"other_risk":0.0}))
        diff = invoke("simulate", saved, thresholds)
        assert diff["simulation"]["outcome"] == "human_review"
        assert sum(s["name"]=="model.classify" for s in spans) == 1
        assert sum(s["name"]=="decision.evaluate" for s in spans) == 4
        print("Jev policy", diff["original"], "→", diff["simulation"]["outcome"],
              "offline, changed nodes", [c["id"] for c in diff["changes"]])


if __name__ == "__main__":
    if "--policy" in sys.argv:
        policy_smoke(sys.argv[1])
        sys.exit(0)
    env["OPENAI_API_KEY"] = api_key()
    server = subprocess.Popen([sys.argv[1], "serve", "--finance"], env=env, stderr=subprocess.PIPE)
    try:
        for _ in range(150):
            assert server.poll() is None
            try:
                request("/threads/demo/messages").close()
                break
            except urllib.error.URLError:
                time.sleep(.04)
        payload = {"runId": "r1", "threadId": "demo", "messages": [
            {"id": "q", "role": "user", "content": "Why was my transfer held? What should I check?"}]}
        text, times, end, first_ns, _ = read_stream(payload)
        assert len(times) > 1 and times[0] < times[-1] < end
        result = json.load(request("/runs/r1"))
        history = json.load(request("/threads/demo/messages"))
        assert text == result["answer"] == history[-1]["content"] == read_stream(payload)[0]
        assert len(history) == 4 and result["receipt"]["body"] is None
        answers = [s for s in spans if s["name"] == "model.answer"]
        assert len(answers) == 1 and answers[0]["status"]["code"] == 1
        assert any(s["name"] == "agent.run" and s["spanId"] == answers[0]["parentSpanId"] for s in spans)
        print(f'{result["model"]}: {len(times)} deltas, first {times[0]:.3f}s, last {times[-1]:.3f}s, finished {end:.3f}s')
        lead = (int(answers[0]["endTimeUnixNano"]) - first_ns)/1e6
        print(f"First delta at client preceded model.answer span end by {lead:.2f}ms")
        print(text)
        print("Committed text, replay, omitted receipt and single model.answer span verified")
    finally:
        server.terminate()
        server.wait()
        for line in server.stderr.read().splitlines():
            if re.fullmatch(rb"OpenAI HTTP [0-9]{3}", line):
                print(line.decode())
        collector.shutdown()

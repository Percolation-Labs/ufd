"""Explicit integration check. Requires a disposable, empty PostgreSQL database."""
import json
import os
import subprocess
import sys
import threading
import time
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import atexit
import secrets

url = os.environ.get("UFD_TEST_DATABASE_URL")
if not url:
    password = secrets.token_hex(16)
    container = subprocess.check_output([
        "docker", "run", "--rm", "-d", "-p", "127.0.0.1::5432",
        "-e", "POSTGRES_PASSWORD=" + password, "postgres:17-alpine"
    ], text=True).strip()
    atexit.register(subprocess.run, ["docker","stop",container], stdout=subprocess.DEVNULL)
    port = subprocess.check_output(["docker", "port", container, "5432/tcp"], text=True).strip().split(":")[-1]
    os.environ["PGPASSWORD"] = password
    url = f"postgres://postgres@127.0.0.1:{port}/postgres"
    for _ in range(150):
        if subprocess.run(["psql", "-d", url, "-c", "SELECT 1"], capture_output=True).returncode == 0:
            break
        time.sleep(.1)
os.environ["DATABASE_URL"] = url
os.environ["PGDATABASE"] = url
os.environ.pop("STORE_LARGE_TOOL_RESULTS", None)
os.environ["AGENT_TOKEN"] = "integration-only"
cli = os.path.abspath(sys.argv[1])
def sql(query):
    return subprocess.check_output(["psql", "-d", url, "-XqAt", "-v", "ON_ERROR_STOP=1", "-c", query], text=True).strip()

assert sql("select to_regnamespace('oagent') is null") == "t"
sql("create table unrelated_ufd_fixture(n int)")
for _ in range(2):
    subprocess.run([cli, "install"], check=True)
assert sql("select to_regclass('unrelated_ufd_fixture') is not null") == "t"

def rejected(query):
    result = subprocess.run(["psql","-d",url,"-XqAt","-v","ON_ERROR_STOP=1","-c",query],
                            capture_output=True)
    assert result.returncode != 0

rejected("""BEGIN;
ALTER TABLE oagent.outbox ADD CONSTRAINT reject_all CHECK(false);
INSERT INTO oagent.revisions(kind,entity_id,revision,operation,thread,payload)
VALUES ('test','aborted',1,'create','','{}');
COMMIT;""")
assert sql("select count(*) from oagent.revisions") == "0"

exports = []
calls = []
class Collector(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass
    def do_POST(self):
        payload = json.loads(self.rfile.read(int(self.headers["Content-length"])))
        response = {}
        if self.path == "/judge":
            assert len(payload["evidence"]) == 184320
            calls.append(self.headers["traceparent"])
            response = {"selected":"unrecognized","probabilities":{"unrecognized":0.9,"duplicate":0.1,"other":0}}
        else:
            exports.append((self.path,payload))
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.end_headers()
        self.wfile.write(json.dumps(response).encode())

collector = ThreadingHTTPServer(("127.0.0.1",0), Collector)
threading.Thread(target=collector.serve_forever, daemon=True).start()
base = f"http://127.0.0.1:{collector.server_port}"
os.environ["OTEL_EXPORTER_OTLP_ENDPOINT"] = base
os.environ["EVALUATOR_URL"] = base + "/judge"
os.environ["PORT"] = "19274"
def request(path, data=None):
    req = urllib.request.Request("http://127.0.0.1:19274"+path, data=json.dumps(data).encode() if data else None,
        headers={"Authorization":"Bearer integration-only","Content-Type":"application/json","traceparent":"00-"+"1"*32+"-"+"2"*16+"-01"})
    return urllib.request.urlopen(req, timeout=10).read().decode()

for attempt in range(2):
    server = subprocess.Popen([cli, "serve", "--finance"], stderr=subprocess.PIPE)
    try:
        for _ in range(100):
            assert server.poll() is None
            try:
                request("/threads/demo/messages")
                break
            except urllib.error.URLError:
                time.sleep(.05)
        result = json.loads(request("/agents/finance/runs", {"conversation_id":"demo","idempotency_key":"r1","input":"hold?"}))
        assert result["status"] == "finished", result
        assert result["receipt"]["body"] is None
        assert "fixture-private-history" not in request("/ag-ui/finance", {"threadId":"demo","runId":"r1","messages":[]})
        assert len(json.loads(request("/threads/demo/messages"))) == 4
    finally:
        server.terminate()
        server.wait()
        assert b"fixture-private-history" not in server.stderr.read()
assert len(calls) == 1 and calls[0].startswith("00-"+"1"*32)
assert {p for p,_ in exports} == {"/v1/traces","/v1/metrics"}
assert "fixture-private-history" not in json.dumps(exports)
assert sql("select count(*) from oagent.revisions where payload::text like '%fixture-private-history%'") == "0"
assert sql("select count(*) from oagent.revisions") == sql("select count(*) from oagent.outbox")
assert sql("select count(*) from oagent.revisions where kind='run' and entity_id='r1'") == "3"
rejected("DELETE FROM oagent.revisions")
assert sql("select count(*) from oagent.revisions") != "0"
os.environ["STORE_LARGE_TOOL_RESULTS"] = "true"
demo = subprocess.run([cli, "demo"], check=True, capture_output=True)
assert b"fixture-private-history" not in demo.stdout + demo.stderr
assert sql("select count(*) from oagent.revisions where payload::text like '%fixture-private-history%'") == "1"
assert sql("select length(payload->>'body') from oagent.revisions where kind='tool_result' and payload->>'body' is not null") == "184320"
assert "fixture-private-history" not in json.dumps(exports)
print("PostgreSQL, CDC rollback, retention, restart, Dream, HTTP provider and OTLP passed")

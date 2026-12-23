"""Exercise PostgreSQL and Jaeger. Each live mode makes two model calls."""
import atexit
from contextlib import contextmanager
import hashlib
import json
import os
import secrets
import subprocess
import sys
import time
import urllib.error
import urllib.request

import live

cli = sys.argv[1]
real = "--openai" in sys.argv[2:]
def jaeger_urls():
    if "JAEGER_QUERY_URL" in os.environ:
        return os.environ["JAEGER_QUERY_URL"], os.environ["JAEGER_OTLP_URL"]
    cid = subprocess.check_output([
        "docker", "run", "--rm", "-d", "-p", "127.0.0.1::16686", "-p", "127.0.0.1::4318",
        "cr.jaegertracing.io/jaegertracing/jaeger:2.11.0"
    ], text=True).strip()
    atexit.register(subprocess.run, ["docker", "stop", cid], stdout=subprocess.DEVNULL)
    def url(port):
        address = subprocess.check_output(["docker", "port", cid, str(port)], text=True)
        return "http://" + address.strip()
    query = url(16686)
    for _ in range(100):
        try:
            urllib.request.urlopen(query + "/api/services", timeout=1).close()
            break
        except (urllib.error.URLError, ConnectionError):
            time.sleep(.1)
    return query, url(4318) + "/v1/traces"


jaeger, ingest = jaeger_urls()
env = live.env
env.pop("UF_URL", None)
env.pop("UFD_DECISION_MODEL", None)
env.pop("OPENAI_API_KEY", None)
env.pop("UFD_OPENAI_MODEL", None)
env.pop("OTEL_EXPORTER_OTLP_METRICS_ENDPOINT", None)
env["OTEL_EXPORTER_OTLP_TRACES_ENDPOINT"] = ingest
password = secrets.token_hex(16)
container = subprocess.check_output([
    "docker", "run", "--rm", "-d", "-p", "127.0.0.1::5432",
    "-e", "POSTGRES_PASSWORD=" + password, "postgres:17-alpine"
], text=True).strip()
atexit.register(subprocess.run, ["docker", "stop", container], stdout=subprocess.DEVNULL)
port = subprocess.check_output(["docker", "port", container, "5432/tcp"], text=True).strip().split(":")[-1]
admin = f"postgres://postgres@127.0.0.1:{port}/postgres"
env.update(PGPASSWORD=password, DATABASE_URL=admin)


def sql(query):
    return subprocess.check_output(["psql", "-XqAt", "-d", admin, "-v", "ON_ERROR_STOP=1"],
                                   input=query, env={"PATH": os.environ["PATH"], "PGPASSWORD": password},
                                   text=True).strip()


for _ in range(150):
    if subprocess.run(["psql", "-d", admin, "-c", "SELECT 1"], env=env, capture_output=True).returncode == 0:
        break
    time.sleep(.1)
subprocess.run([cli, "install"], env=env, check=True)
sql(f"""CREATE ROLE runner LOGIN PASSWORD '{password}';
GRANT USAGE ON SCHEMA oagent TO runner;
GRANT EXECUTE ON FUNCTION oagent.apply(jsonb) TO runner;""")
env["DATABASE_URL"] = admin.replace("//postgres@", "//runner@")
if real:
    env.update(OPENAI_API_KEY=live.api_key(), UFD_OPENAI_MODEL="gpt-4.1-mini")


@contextmanager
def serving():
    server = subprocess.Popen([cli, "serve", "--finance"], env=env, stderr=subprocess.PIPE)
    try:
        for _ in range(150):
            assert server.poll() is None
            try:
                live.request("/threads/probe/messages").close()
                break
            except urllib.error.URLError:
                time.sleep(.05)
        yield
    finally:
        server.terminate()
        server.wait()
        logs = server.stderr.read()
        for line in logs.splitlines():
            if line.startswith(b"Jev HTTP ") and line[9:].isdigit():
                print(line.decode())
        assert b"fixture-private-history" not in logs and b"sk-" not in logs
        if b"OTLP export failed" in logs:
            print("OTLP export failed")


def trace_spans(trace_id):
    for _ in range(100):
        try:
            with urllib.request.urlopen(jaeger + "/api/traces/" + trace_id, timeout=3) as response:
                data = json.load(response)["data"]
            if data:
                break
        except urllib.error.HTTPError as ex:
            if ex.code != 404:
                raise
        time.sleep(.1)
    else:
        raise AssertionError("Missing trace " + trace_id)
    assert "fixture-private-history" not in json.dumps(data) and marker not in json.dumps(data)
    spans = data[0]["spans"]
    assert all(s["traceID"] == trace_id for s in spans)
    return spans


def trace(run):
    trace_id = run["trace_id"]
    spans = trace_spans(trace_id)
    names = {s["spanID"]:s["operationName"] for s in spans}
    edges = {(names[r["spanID"]], s["operationName"]) for s in spans for r in s["references"]}
    assert {("http.request","agent.run"),("agent.run","agent.specialist"),
            ("agent.run","tool.history"),("agent.run","db.query"),
            ("decision.node","model.classify")} <= edges, edges
    if real:
        assert ("agent.run","model.answer") in edges
    print(jaeger + "/trace/" + trace_id, len(spans), "spans", sorted(set(names.values())))


def read(path):
    return json.load(live.request(path))


def rows():
    return json.loads(sql("SELECT json_agg(r ORDER BY seq) FROM oagent.revisions r"))


def check_run(records, run):
    rid = run["run_id"]
    states = [r for r in records if r["kind"] == "run" and r["entity_id"] == rid]
    assert [r["revision"] for r in states] == [1,2,3]
    assert [r["payload"]["status"] for r in states] == ["pending","evaluating","finished"]
    assert states[-1]["payload"] == run
    child = read("/runs/" + run["child_id"])
    assert child["parent"] == rid and child["finding"] == run["finding"]
    assert child["trace_id"] == run["trace_id"] and child["release"] == run["release"]
    evaluation = next(r for r in records if r["kind"] == "evaluation" and r["entity_id"] == "run." + rid)
    assert evaluation["payload"] == dict(run["decision"], release=run["release"])
    receipt = run["receipt"]
    prefix = b"fixture-private-history: recipient unknown\n"
    digest = hashlib.sha256(prefix.ljust(184320, b"x")).hexdigest()
    assert receipt["digest"] == "sha256:" + digest and receipt["bytes"] == 184320
    assert receipt["body"] is None and receipt["retention"] == "omitted_size"
    assert [r["payload"] for r in records if r["kind"] == "tool_result" and r["entity_id"] == receipt["call_id"]] == [receipt]
    trace(run)


def evaluate(args, *, mcp=False):
    trace_id = secrets.token_hex(16)
    path = "/mcp" if mcp else "/decisions/route_review/evaluate"
    body = {"jsonrpc":"2.0", "id":1, "method":"tools/call",
            "params":{"name":"route_review", "arguments":args}} if mcp else args
    req = urllib.request.Request(f"http://127.0.0.1:{live.port}"+path,
        data=json.dumps(body).encode(), headers={"Content-Type":"application/json",
        "Authorization":"Bearer "+live.token, "traceparent":f"00-{trace_id}-{secrets.token_hex(8)}-01"})
    with urllib.request.urlopen(req, timeout=60) as response:
        result = json.load(response)
    if mcp:
        result = json.loads(result["result"]["content"][0]["text"])
    spans = trace_spans(trace_id)
    names = [s["operationName"] for s in spans]
    assert names.count("decision.evaluate") == 1 and "db.query" in names
    assert names.count("model.classify") == int(args["has_history"])
    assert "model.answer" not in names
    print("MCP" if mcp else "HTTP", result["outcome"], trace_id, names.count("model.classify"), "classifier calls")
    return result


def classified(evidence, expected, mcp):
    result = evaluate({"has_history":True, "evidence":evidence+"\nCase reference: "+marker}, mcp=mcp)
    nodes = {node["id"]:node for node in result["nodes"]}
    judgment = nodes["n4"]["outcome"]
    assert judgment["evaluator_version"] == env["UFD_DECISION_MODEL"]
    scores = judgment["probabilities"]
    assert set(scores) == {"duplicate","unrecognized","other"}
    assert all(0 <= v <= 1 for v in scores.values()) and abs(sum(scores.values())-1) < 1e-8
    print(judgment["evaluator_version"], judgment["selected"], scores)
    assert judgment["selected"] == expected and scores[expected] == max(scores.values())
    assert result["outcome"] == (expected if scores[expected] >= .85 else "human_review")
    assert nodes["n5"].get("skipped", False) == (scores[expected] >= .85)
    return result


def replay(saved):
    trace_id = secrets.token_hex(16)
    path = "/decisions/route_review/evaluations/" + saved["evaluation_id"] + "/replay"
    req = urllib.request.Request(f"http://127.0.0.1:{live.port}"+path, data=b"",
        headers={"Authorization":"Bearer "+live.token,
                 "traceparent":f"00-{trace_id}-{secrets.token_hex(8)}-01"})
    with urllib.request.urlopen(req, timeout=10) as response:
        result = json.load(response)
    names = [s["operationName"] for s in trace_spans(trace_id)]
    assert "decision.evaluate" in names and "model.classify" not in names
    assert names.count("decision.node") == sum("outcome" in n for n in saved["nodes"])
    def stable(record):
        return [{k:v for k,v in node.items() if k!="elapsed_us"} for node in record["nodes"]]
    assert stable(result) == stable(saved) and result["outcome"] == saved["outcome"]
    assert result["release"] == saved["release"]
    print("Replayed", result["outcome"], "with no model calls", trace_id)


def typed_decisions():
    env.update(JEV_API_KEY=live.api_key("JEV_API_KEY"), UFD_DECISION_MODEL="jev-1.14.0")
    with serving():
        catalog = json.load(live.request("/mcp", {"jsonrpc":"2.0","id":1,"method":"tools/list"}))
        schema = next(t["inputSchema"] for t in catalog["result"]["tools"] if t["name"]=="route_review")
        assert schema["properties"] == {"has_history":{"type":"boolean"},"evidence":{"type":"string"}}
        for bad in [{"has_history":"true"}, {"has_history":True}, {"has_history":True,"evidence":42}]:
            try:
                live.request("/decisions/route_review/evaluate", bad).close()
            except urllib.error.HTTPError as ex:
                assert ex.code == 400
            else:
                raise AssertionError("invalid decision input accepted")
        guard = evaluate({"has_history":False})
        assert guard["outcome"] == "human_review"
        assert next(n for n in guard["nodes"] if n["id"]=="n4")["skipped"]
        duplicate = classified("The same card payment posted twice. Confirmed duplicate charge.", "duplicate", False)
        unknown = classified("I did not make this payment. The merchant and transaction are unrecognized.", "unrecognized", True)
    env.pop("JEV_API_KEY")
    env.pop("UFD_DECISION_MODEL")
    with serving():
        records = rows()
        saved = [r["payload"] for r in records if r["kind"]=="evaluation"]
        assert saved == [guard, duplicate, unknown]
        assert len({r["release"] for r in saved}) == 1
        assert marker not in json.dumps(records)
        for evaluation in saved:
            replay(evaluation)
        assert rows() == records
        print("PostgreSQL judgments, release, privacy and restart verified")


marker = "Cedar" + secrets.token_hex(3)
if "--decision" in sys.argv:
    typed_decisions()
    sys.exit(0)

first = {"runId":"one","messages":[{"id":"m1","role":"user",
    "content":f"My chat nickname is {marker}. Why was the transfer held?"}]}
with serving():
    text, _, _, _, chat = live.read_stream(first)
    initial = read("/runs/one")
    assert initial["chat_id"] == initial["thread_id"] == chat
    assert text == initial["answer"]
    snapshot = rows()

with serving():
    assert read("/runs/one") == initial
    assert live.read_stream(first)[0] == text
    assert rows() == snapshot
    check_run(snapshot, initial)
    second = {"chat_id":chat,"idempotency_key":"two",
              "input":"Start with my exact chat nickname from the previous turn. What should I verify?"}
    resumed = json.load(live.request("/agents/finance/runs", second))
    assert resumed["chat_id"] == chat and resumed["status"] == "finished"
    if real:
        assert marker.lower() in resumed["answer"].lower(), "Nickname missing in follow-up"
    history = read("/threads/" + chat + "/messages")
    records = rows()
    check_run(records, resumed)
    assert [m["role"] for m in history] == ["user","tool_call","tool_result","assistant"] * 2
    assert history == [dict(r["payload"],seq=r["seq"]) for r in records if r["kind"]=="message" and r["thread"]==chat]
    assert history[3]["content"] == text and history[7]["content"] == resumed["answer"]
    assert "fixture-private-history" not in json.dumps(records)
    assert sql("""SELECT count(*) FROM oagent.revisions r FULL JOIN oagent.outbox o
          ON (r.seq,r.tenant_id,r.kind,r.entity_id,r.revision,r.operation,r.change_set_id)
          = (o.event_id,o.tenant_id,o.kind,o.entity_id,o.revision,o.operation,o.change_set_id)
          WHERE r.seq IS NULL OR o.event_id IS NULL""") == "0"
    assert any(m["name"]=="ufd.request.omitted" and m["gauge"]["dataPoints"][0]["asDouble"]==184320 for m in live.metrics)
    print(chat, len(records), "revisions with matching outbox events", len(history), "parent messages")
    print("Restart, replay, child, evaluation, receipt, history and metrics passed")
    if real:
        print("Live recall passed:", resumed["model"])
    else:
        other = json.load(live.request("/agents/finance/runs", {"idempotency_key":"three","input":"hello"}))
        assert other["chat_id"] != chat
        separate = read("/threads/" + other["chat_id"] + "/messages")
        assert len(separate) == 4 and marker not in json.dumps(separate)
        continued = json.load(live.request("/agents/finance/runs", {
            "session_id": chat, "idempotency_key": "four", "input": "next question"}))
        assert continued["chat_id"] == chat and len(read("/threads/" + chat + "/messages")) == 12
        print("New chat isolation and supplied session_id passed")

"""Opt-in real UF, model, storage and trace test. Uses disposable credentials."""
from contextlib import contextmanager, ExitStack
import json
import os
from pathlib import Path
import secrets
import socket
import subprocess as sp
import sys
import tempfile
import time
import urllib.error
import urllib.request

import live

cli = str(Path(sys.argv[1]).resolve())
env = live.env
admin, approval = secrets.token_hex(16), secrets.token_hex(16)


def docker(*args):
    return sp.check_output(["docker", *args], text=True).strip()


def container(stack, image, ports, *args):
    flags = [part for port in ports for part in ("-p", f"127.0.0.1::{port}")]
    cid = docker("run", "--rm", "-d", *flags, *args, image)
    stack.callback(docker, "stop", cid)
    return [docker("port", cid, str(p)) for p in ports]


@contextmanager
def serve(args, port, **kwargs):
    process = sp.Popen(args, stdout=sp.DEVNULL, **kwargs)
    try:
        for _ in range(200):
            assert process.poll() is None, "server exited"
            try:
                with socket.create_connection(("127.0.0.1", port), 1):
                    break
            except OSError:
                time.sleep(.05)
        else:
            raise RuntimeError("server did not start")
        yield
    finally:
        process.terminate()
        process.wait(timeout=10)


def setup_uf(stack):
    uf = os.environ.get("UF_BIN", "uf")
    folder = Path(stack.enter_context(tempfile.TemporaryDirectory())) / "fixture"
    clean = {k: v for k, v in os.environ.items()
             if not k.startswith(("DUNE", "UF_", "OPENAI_", "UFD_"))}
    clean["PYTHONDONTWRITEBYTECODE"] = "1"
    sp.run([uf, "init", folder], env=clean, check=True, stdout=sp.DEVNULL)
    sp.run([uf, "build"], env=clean, cwd=folder, check=True, stdout=sp.DEVNULL)
    token = sp.check_output([uf, "token", "sam"], cwd=folder, env=clean, text=True).strip()
    with socket.socket() as sock:
        try:
            sock.bind(("127.0.0.1", 8787))
        except OSError:
            sock.bind(("127.0.0.1", 0))
        port = sock.getsockname()[1]
    stack.enter_context(serve([uf, "serve", "--port", str(port)], port, cwd=folder, env=clean))
    env.pop("UF_URL", None)
    if port != 8787:
        env["UF_URL"] = f"http://127.0.0.1:{port}"
    print("UF discovery on default port" if port == 8787 else "UF discovery using UF_URL")
    env.update(UF_TOKEN=token, UF_AUTO_TOOLS="",
               AGENT_ADMIN_TOKEN=admin, APPROVAL_TOKEN=approval)
    return folder


def database(stack):
    password = secrets.token_hex(16)
    address, = container(stack, "postgres:17-alpine", [5432], "-e", "POSTGRES_PASSWORD="+password)
    url = f"postgres://postgres@{address}/postgres"
    env.update(DATABASE_URL=url, PGPASSWORD=password)
    command = ["psql", "-XqAt", "-d", url, "-v", "ON_ERROR_STOP=1"]
    for _ in range(150):
        if sp.run(command+["-c", "select 1"], env=env, capture_output=True).returncode == 0:
            break
        time.sleep(.1)
    for _ in range(2):
        sp.run([cli, "install"], env=env, check=True)

    def sql(statement):
        return sp.check_output(command, env=env, text=True, input=statement).strip()

    sql(f"""CREATE ROLE runner LOGIN PASSWORD '{password}';
        GRANT USAGE ON SCHEMA oagent TO runner;
        GRANT EXECUTE ON FUNCTION oagent.apply(jsonb),oagent.page(jsonb) TO runner;""")
    env["DATABASE_URL"] = url.replace("//postgres@", "//runner@")
    return sql


def request(path, payload=None, method=None, headers=None):
    req = urllib.request.Request(f"http://127.0.0.1:{live.port}"+path,
        headers={"Authorization":"Bearer "+live.token, "Content-Type":"application/json", **(headers or {})},
        data=json.dumps(payload).encode() if payload is not None else None, method=method)
    with urllib.request.urlopen(req, timeout=90) as response:
        if response.headers.get_content_type() == "text/event-stream":
            return [json.loads(line[6:]) for line in response if line.startswith(b"data: ")]
        return json.load(response)


def start():
    operator = {"X-Agent-Admin": admin}
    assert "split" in [t["name"] for t in request("/tools", headers=operator)]
    starter = request("/agents/assistant", headers=operator)
    assert "split" in starter["tools"] and starter["version"] == 1
    agent = request("/agents", {"name":"math","instructions":
        "Always use split exactly once for a split request. Return each and remainder as digits. "
        "For recall questions repeat the user's nickname exactly without calling tools.",
        "model":"gpt-4.1-mini","tools":["split"],"custom_event":"credits.split"}, headers=operator)
    assert agent["version"] == 1
    assert [a["name"] for a in request("/agents", headers=operator)["items"]] == ["assistant", "math"]
    events = request("/ag-ui/math", {"runId":"one","messages":[{"id":"q","role":"user",
        "content":"My nickname is Pine743. Use split to split 100 credits between 3 people."}]})
    assert events[-1]["type"] == "RUN_FINISHED", [e["type"] for e in events]
    pending = events[-1]["outcome"]["interrupts"][0]
    assert "TOOL_CALL_RESULT" not in [e["type"] for e in events]
    return {"threadId":events[0]["threadId"], "runId":"two","messages":[],
            "resume":[{"interruptId":pending["id"],"status":"resolved","payload":{"approved":True}}]}


def finish(payload, sql):
    path = "/ag-ui/math"
    assert request(path, payload)[-1]["message"] == "forbidden"
    events = request(path, payload, headers={"X-Approval-Token":approval})
    kinds = [e["type"] for e in events]
    assert kinds[-1] == "RUN_FINISHED" and "CUSTOM" in kinds and "STATE_SNAPSHOT" in kinds, kinds
    assert kinds.count("TEXT_MESSAGE_CONTENT") > 1
    run = request("/runs/two")
    assert "33" in run["answer"] and run["status"] == "completed"
    thread = payload["threadId"]
    history = f"/threads/{thread}/messages"
    page = request(history+"?limit=2")
    messages = page["items"] + request(history+"?after="+str(page["next_after"]))["items"]
    assert messages[-1]["content"] == run["answer"]
    before = sql("SELECT count(*) FROM oagent.revisions")
    assert request(path, payload)[-1] == events[-1]
    assert sql("SELECT count(*) FROM oagent.revisions") == before
    result = sql("SELECT payload->>'body' FROM oagent.revisions WHERE kind='tool_result'")
    assert json.loads(result) == {"each":33, "remainder":1}
    follow = request("/agents/math/runs", {"session_id":thread, "idempotency_key":"three",
                     "input":"Recall my nickname exactly."})
    assert "Pine743" in follow["answer"] and follow["chat_id"] == thread
    meta = request("/threads")["items"][0]
    updated = request("/threads/"+thread, {"title":"Credits","archived":True,
                      "version":meta["version"]}, "PATCH")
    assert updated["archived"] and updated["title"] == "Credits"
    print(kinds.count("TEXT_MESSAGE_CONTENT"), "deltas, UF receipt, approval after restart, replay, recall and archive passed")
    return run["trace_id"]


def verify_trace(query, trace):
    for _ in range(100):
        try:
            with urllib.request.urlopen(f"http://{query}/api/traces/{trace}") as response:
                data = json.load(response)["data"]
                if data:
                    names = {s["operationName"] for s in data[0]["spans"]}
                    assert {"uf.tools.call","uf.tools.list","model.answer","db.query","agent.run"} <= names, names
                    assert "Pine743" not in json.dumps(data)
                    print("Jaeger", trace, sorted(names))
                    return
        except urllib.error.HTTPError as e:
            if e.code != 404:
                raise
        time.sleep(.1)
    raise AssertionError("Jaeger trace missing")


def discover(folder):
    local = dict(env, OPENAI_API_KEY="unused")
    local.pop("UF_TOKEN")
    with serve([cli, "serve"], live.port, env=local, cwd=folder):
        assert request("/")["runtime"] == "uf"
        available = request("/tools", headers={"X-Agent-Admin":admin})
        assert "split" in [t["name"] for t in available]
    local["UF_TOKEN"] = "invalid"
    rejected = sp.run([cli, "serve"], env=local, cwd=folder,
                      capture_output=True, timeout=5)
    assert rejected.returncode != 0, "invalid UF token must fail startup"
    print("UF project token, MCP discovery and explicit bearer precedence passed")


with ExitStack() as stack:
    project = setup_uf(stack)
    if "--discover" in sys.argv:
        discover(project)
        sys.exit(0)
    env["OPENAI_API_KEY"] = live.api_key()
    query, ingest = container(stack,"cr.jaegertracing.io/jaegertracing/jaeger:2.11.0",[16686,4318])
    env["OTEL_EXPORTER_OTLP_TRACES_ENDPOINT"] = f"http://{ingest}/v1/traces"
    sql = database(stack)
    with serve([cli,"serve"], live.port, env=env):
        payload = start()
        assert sql("SELECT count(*) FROM oagent.revisions WHERE kind='tool_result'") == "0"
    with serve([cli,"serve"], live.port, env=env):
        verify_trace(query, finish(payload, sql))

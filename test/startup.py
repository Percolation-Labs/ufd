"""Boot the installed-style executable with no checkout or inherited credentials."""
from contextlib import contextmanager
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
import threading
import time
import urllib.error
import urllib.request

cli = str(Path(sys.argv[1]).resolve())
clean = {"PATH": os.environ["PATH"]}


def request(base, path, payload=None, status=200, **headers):
    data = None if payload is None else json.dumps(payload).encode()
    req = urllib.request.Request(base+path, data, {"Content-Type":"application/json", **headers})
    try:
        with urllib.request.urlopen(req, timeout=5) as response:
            assert response.status == status
            return json.load(response)
    except urllib.error.HTTPError as e:
        if e.code != status:
            raise


@contextmanager
def server(folder, *args, **options):
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        port = sock.getsockname()[1]
    base = f"http://127.0.0.1:{port}"
    env = dict(clean, TMPDIR=folder, PORT=str(port), **options)
    proc = subprocess.Popen([cli, "serve", *args], cwd=folder, env=env,
                            stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
    try:
        for _ in range(120):
            assert proc.poll() is None, "server exited early"
            try:
                info = request(base, "/")
                break
            except urllib.error.URLError:
                time.sleep(.05)
        else:
            raise AssertionError("server startup timed out")
        yield base, info["runtime"]
    finally:
        proc.terminate()
        proc.wait(timeout=5)
        logs = proc.stderr.read()
        assert b"fake-private" not in logs
        if not options and b"Local UF detected." in logs:
            print("Detected local UF without credentials, served the offline finance example")


class Fixture(BaseHTTPRequestHandler):
    calls = []
    tools = [{"name":"split", "inputSchema":{"type":"object","properties":{}}}]

    def log_message(self, *args):
        pass

    identified = False

    def do_POST(self):
        data = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        assert self.path == "/mcp"
        if not self.headers.get("Authorization"):
            assert data["method"] == "initialize"
            self.send_response(401 if self.identified else 404)
            self.end_headers()
            self.wfile.write(b'{"error":"Unauthorized"}')
            return
        assert self.headers["Authorization"] == "Bearer fake-private-uf"
        self.calls.append(data["method"])
        if data["method"] == "initialize":
            assert data["params"]["clientInfo"]["name"] == "ufd"
            value = {"serverInfo":{"name":"uf","version":"test"}}
        else:
            value = {"tools":self.tools}
        result = {"jsonrpc":"2.0","id":data["id"],"result":value}
        self.send_response(200)
        self.end_headers()
        self.wfile.write(json.dumps(result).encode())


def refused(folder, **options):
    result = subprocess.run([cli, "serve"], cwd=folder,
                            env=dict(clean, PORT="0", **options),
                            capture_output=True, timeout=5)
    assert result.returncode != 0, "UF failure silently started another runtime"
    assert b"fake-private" not in result.stderr


def offline(folder):
    demo = subprocess.check_output([cli, "demo"], cwd=folder, env=clean)
    assert json.loads(demo)["decision"]["outcome"] == "unrecognized"
    path = "/agents/finance/runs"
    body = {"idempotency_key":"demo","input":"Why was my transfer held?"}
    with server(folder, "--finance") as (base, mode):
        assert mode == "finance"
        run = request(base, path, body)
        assert run["status"] == "finished" and run["answer"]
        assert request(base, "/runs/demo") == run
        request(base, path, body, 403, Origin="https://untrusted.invalid")
        request(base, path, body, 403, Host="untrusted.invalid")
    with server(folder, "--finance", AGENT_TOKEN="fake-private-user") as (base, mode):
        request(base, path, body, 401)
        assert request(base, path, body, Authorization="Bearer fake-private-user")["answer"]


def detection(folder, port, default):
    opts = dict(UF_TOKEN="fake-private-uf", OPENAI_API_KEY="fake-private-model")
    url = f"http://127.0.0.1:{port}"
    if not default:
        opts["UF_URL"] = url
    with server(folder, "--finance", **opts) as (_, mode):
        assert mode == "finance" and not Fixture.calls
    if default:
        refused(folder, **opts)
        assert not Fixture.calls
    Fixture.identified = True
    with server(folder, **opts) as (base, mode):
        assert mode == "uf" and Fixture.calls == ["initialize","tools/list"]
        request(base, "/agents", status=401)
        keys, = Path(folder).glob("ufd-*.env")
        assert keys.stat().st_mode & 0o077 == 0
        values = dict(line.removeprefix("export ").split("=") for line in keys.read_text().splitlines())
        assert len(set(values.values())) == 3
        headers = {"Authorization":"Bearer "+values["AGENT_TOKEN"]}
        request(base, "/agents", status=403, **headers)
        headers["X-Agent-Admin"] = values["AGENT_ADMIN_TOKEN"]
        agent = request(base, "/agents/assistant", **headers)
        assert agent["tools"] == ["split"]
    Fixture.tools = []
    opts["UF_URL"] = url+"/mcp/"
    refused(folder, **opts)
    opts.pop("OPENAI_API_KEY")
    refused(folder, **opts)
    assert Fixture.calls == ["initialize","tools/list"] * 2


with tempfile.TemporaryDirectory() as folder:
    offline(folder)
    refused(folder)
    try:
        fixture = ThreadingHTTPServer(("127.0.0.1",8787), Fixture)
    except OSError:
        fixture = ThreadingHTTPServer(("127.0.0.1",0), Fixture)
    with fixture:
        port = fixture.server_port
        threading.Thread(target=fixture.serve_forever, daemon=True).start()
        detection(folder, port, port == 8787)
        fixture.shutdown()
    refused(folder, UF_URL=f"http://127.0.0.1:{port}", UF_TOKEN="fake-private-uf",
            OPENAI_API_KEY="fake-private-model")
    print("Standalone demo, no-key chat, explicit auth, UF discovery, generated credentials and fail-closed startup passed")

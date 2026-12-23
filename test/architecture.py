"""Verify the approved Dune graph and compile isolated negative consumers."""
from pathlib import Path
import json
import re
import shutil
import subprocess
import sys
import tempfile

graph = json.loads(Path("surfaces.json").read_text())["libraries"]
paths = [p for base in ("lib", "examples", "bin", "test")
         for p in Path(base).rglob("*") if p.suffix in (".ml", ".mli")]
for path in paths:
    if len(path.read_text().splitlines()) > 300:
        raise AssertionError(f"{path} exceeds the 300-line file limit")
subprocess.run([sys.argv[1], *(p for p in paths if p.suffix == ".ml")], check=True)


def dune(root: Path, *args: str, error: str | None = None) -> str:
    command = ["dune", *args, "--root", str(root)]
    result = subprocess.run(command, capture_output=True, text=True)
    if error is None and result.returncode:
        raise AssertionError(result.stderr)
    # GitHub Actions forces ANSI styles even for captured compiler errors.
    diagnostic = re.sub(r"\x1b\[[0-9;]*m", "", result.stderr)
    if error and (not result.returncode or error not in diagnostic):
        raise AssertionError(f"Expected {error}, got {result.stderr}")
    return result.stdout


def fixture(root: Path) -> None:
    for file in ["dune-project", "ufd.opam"]:
        shutil.copyfile(file, root/file)
    (root/"examples").mkdir(exist_ok=True)
    shutil.copyfile("examples/finance.json", root/"examples/finance.json")
    folders = {str(p.parent) for base in ("lib", "examples") for p in Path(base).rglob("dune")}
    assert folders == set(graph), folders.symmetric_difference(graph)
    for folder in folders:
        dest = root/folder
        dest.mkdir(parents=True, exist_ok=True)
        for path in Path(folder).iterdir():
            # Rebuild the embedded finance fixture from its JSON source.
            if path.stem == "finance_seed" and folder == "examples/finance":
                continue
            if path.name == "dune" or path.suffix in (".ml", ".mli"):
                shutil.copyfile(path, dest/path.name)


def verify_graph(root: Path) -> None:
    info = dune(root, "describe", "workspace", "--with-deps", "--format=sexp", "--lang=0.1")
    # Only the fixed header of each Dune 0.1 library record is needed.
    headers = re.findall(
        r"\(library\s+\(\(name ([^()]+)\)\s+\(uid (\w+)\)\s+"
        r"\(local (true|false)\)\s+\(requires\s+\(([^()]*)\)\)\s+\(source_dir ([^()]+)\)",
        info)
    names = {uid: graph[src.removeprefix("_build/default/")]["name"]
             if local == "true" else name for name, uid, local, _, src in headers}
    observed = {names[uid]: sorted(names[r] for r in deps.split())
                for _, uid, local, deps, _ in headers if local == "true"}
    expected = {lib["name"]: sorted(lib["requires"] + lib.get("reexported_by_cohttp", [])) for lib in graph.values()}
    if observed != expected:
        raise AssertionError({k: (observed.get(k), expected.get(k))
                              for k in observed.keys() | expected.keys()
                              if observed.get(k) != expected.get(k)})
    for folder, spec in graph.items():
        actual = sorted(str(p.relative_to(root)) for p in (root/folder).glob("*.mli"))
        assert actual == sorted(spec["interfaces"]), folder
        stanza = (root/folder/"dune").read_text()
        assert "-w +70 -warn-error +70" in stanza, folder
        assert "(wrapped false)" not in stanza, folder
        exports = re.findall(r"\(re_export\s+([^()]+)\)", stanza)
        assert sorted(exports) == sorted(spec.get("reexports", [])), folder
        private = re.search(r"\(private_modules\s+([^()]+)\)", stanza)
        assert sorted(private[1].split() if private else []) == sorted(spec["private"]), folder


def consumer(root: Path, libs: str, source: str, error: str | None = None,
             forbidden: str = "") -> None:
    (root/"dune").write_text(f"(executable (name probe) (libraries {libs}) {forbidden})\n")
    (root/"probe.ml").write_text(source + "\n")
    dune(root, "build", "probe.exe", error=error)


def verify_guards(root: Path) -> None:
    consumer(root, "decision", "let _ = Decision.compile")
    consumer(root, "decision", "let _ = Decision.Ast.compile", "Unbound module Decision.Ast")
    consumer(root, "journal_store", "let _ = Journal_store.memory")
    consumer(root, "journal_store", "let _ = Journal_store.Postgres.create", "Unbound module Journal_store.Postgres")
    consumer(root, "agent", "let _ = Agent.run")
    consumer(root, "agent", "let _ = Agent.Journal.commit", "Unbound module Agent.Journal")
    consumer(root, "agent", "let _ = Journal_store.memory", "Unbound module Journal_store")
    consumer(root, "agent", "let _ = Agent.run", "forbidden", "(forbidden_libraries journal_store)")
    signature = root/"lib/core/id.mli"
    original = signature.read_text()
    signature.unlink()
    consumer(root, "ufd_core", "let _ = Ufd_core.Id.validate", "missing-mli")
    signature.write_text(original)
    consumer(root, "ufd_core", "let _ = Ufd_core.Id.validate")


with tempfile.TemporaryDirectory() as temp:
    root = Path(temp)
    fixture(root)
    verify_graph(root)
    verify_guards(root)
    print(f"Verified {len(graph)} library boundaries, private APIs, compiler guards and size limits")

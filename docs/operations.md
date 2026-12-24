# Operations and testing

[Overview](../readme.md) · [Agents](agents.md) · [Typed decisions](decisions.md)

The current agent server assumes one trusted user. Keep it on loopback. The explicit `serve --finance`
in-memory demo permits local access without authentication. Set `AGENT_TOKEN`
to require it. Real tools, external models and PostgreSQL require bearer
authentication. See [generated credentials](agents.md#send-a-request). There
is no tenant isolation, recovery worker, outbox delivery or mid-stream
reattachment. Use separate databases for finance and UF.

## Existing turn journal (PostgreSQL)

Without `DATABASE_URL`, storage is in memory and resets on restart.
For durable storage, install `psql` 16+, set `DATABASE_URL` to an existing
PostgreSQL database and run this command from the repository root as a
migration user.

```sh
dune exec ufd -- install
```

For a fresh journal, start with a database without an `oagent` schema. The
legacy schema name and migration bytes are retained to preserve existing data.
This is UFD’s turn journal, not the planned UF enterprise storage tier.
Rerun the installer on
upgrade. It locks and checksums [001.sql](../db/001.sql) and [002.sql](../db/002.sql),
applying each in its own transaction. For a separate runtime role, grant the
following privileges, then switch `DATABASE_URL` to that role.

```sql
GRANT USAGE ON SCHEMA oagent TO ufd_runtime;
GRANT EXECUTE ON FUNCTION oagent.apply(jsonb) TO ufd_runtime;
GRANT EXECUTE ON FUNCTION oagent.page(jsonb) TO ufd_runtime;
```

The finance server seeds the decision if absent and pins its content hash
with the workflow version. Restart to load a new revision. Each transaction
uses bound parameters through `psql`. A trigger appends outbox metadata in
the same transaction as the revision. Global sequence numbers can have gaps
within a thread.

### Tool result retention

Results up to 65,536 bytes are stored once. Larger results leave a SHA-256
receipt unless `STORE_LARGE_TOOL_RESULTS=true` is set before startup. The hard
limit is 1 MiB. Finance withholds the history body. UF exposes retained JSON
to the client. The model can see an omitted result during the active turn,
but replay returns only the receipt.

## OpenTelemetry

The server sends OTLP/HTTP JSON to `http://127.0.0.1:4318` by default.
Set `OTEL_EXPORTER_OTLP_ENDPOINT` to change the base URL or enable CLI export.
Use `OTEL_EXPORTER_OTLP_TRACES_ENDPOINT` and `OTEL_EXPORTER_OTLP_METRICS_ENDPOINT`
for full URLs ending in `/v1/traces` and `/v1/metrics` respectively.

Find service `ufd` in Jaeger or open `/trace/{trace_id}` using a saved run’s
`trace_id`. Follow `agent.run` into `uf.tools.call` or `decision.evaluate`.
A visited choice produces `model.classify`. Live replies produce `model.answer`.
The runtime propagates W3C `traceparent` and reports duration, omitted bytes,
failed spans and model calls. Export times out after two seconds and logs a
warning without queuing failed exports. If the default local collector is
unavailable the server waits 30 seconds before trying a new export.

## Run checks

The development setup uses OCaml 5.4.1, Dune 3.25.0, ocamlformat 0.30.0,
Cohttp 6.3.0 and Python 3.10+. Run these checks from the repository root.

```sh
dune build @all @fmt @architecture @runtest
dune build @integration @stack --force
```

The first command needs no API key. It checks behavior, formatting,
[dependency boundaries](../surfaces.json), private interfaces and OCaml size
limits. The second requires Docker and `psql` 16+. It exercises HTTP, PostgreSQL
17, restart, session resumption, replay and Jaeger with disposable services.

- `@integration` uses port 19274. Set `UFD_TEST_DATABASE_URL` only for an
  **empty disposable database**. The test leaves its schema and fixture table there.
- `@stack` and `@stack-live` can use an existing Jaeger instance. Set both
  `JAEGER_QUERY_URL` and `JAEGER_OTLP_URL` to the query base and full trace ingestion URL.
- **Surface permutation matrices (SE-19 / TEST-10):** Wherever a CLI or HTTP surface has a finite parameter space (flags, routes, methods, query parameters, malformed bodies, auth surfaces, and documented flags/endpoints), add an up-front permutation gauge so invalid combinations and doc drift fail `@runtest` before reaching users.

### Check local UF discovery

With UF on PATH or `UF_BIN` set to its absolute path, run
`dune build @uf-discovery --force`. It builds a disposable UF project,
checks MCP discovery with the local CLI token and verifies that an invalid
explicit token takes precedence. It needs no model account.

### Billable live tests

Export the relevant key or set `UFD_ENV_FILE` to a dotenv file. The tests
read the literal key without sourcing the file. Use `--force` to bypass cached results.

| Dune target | Requirements | What it verifies |
| --- | --- | --- |
| `@live` | OpenAI | Stream timing, committed answer, replay and a model span |
| `@stack-live` | OpenAI, Docker, psql | Recall across restart, SQL readback and Jaeger |
| `@uf-live` | OpenAI, Docker, psql, UF on PATH or absolute `UF_BIN` | Temporary UF project, approval across restart and tool traces |
| `@decision-live` | Jev, Docker, psql | HTTP and MCP judgments, skipped classification and offline replay |
| `@policy-live` | Jev | Shared judgment, threshold simulation and local telemetry |

```sh
UFD_ENV_FILE="$HOME/path/to/.env" dune build @policy-live --force
```

OpenAI tests use `OPENAI_API_KEY`. Jev tests use `JEV_API_KEY`.

## Embed the runtime

The `ufd` library re-exports core types, decisions, the turn journal, the runner and
telemetry. The [inventory test](../test/workflow.ml) supplies an `Agent.workflow`
without linking Dream, providers or finance. The [finance workflow](../examples/finance/finance.ml)
and [CLI](../bin/ufd.ml) show how to add HTTP and model adapters.

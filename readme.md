# UFD — decisions over Universal Functions

UFD is the decision and agentic layer above [Universal Functions](../uf/readme.md).
UF supplies typed capabilities, protocol exposure, durable jobs, workflows,
topics and tracing. UFD supplies typed decision policies, model judgments,
agent tool selection, approvals, recorded outcomes and replay.

The direction is enterprise memory: deciding what evidence to retain, how to
reconcile it, what to retrieve and when to act or ask a person. UF’s storage tier
is still to come. UFD does not yet provide an enterprise-memory database,
retrieval index or tenant-isolation boundary.

## Start with a decision

With OCaml 5.2+ and opam, from this directory:

```sh
opam install . --deps-only
opam exec -- dune exec ufd -- validate examples/memory/admission.json
opam exec -- dune exec ufd -- evaluate examples/memory/admission.json examples/memory/input.json
```

This deterministic policy proposes `retain_candidate` for sourced, recent,
high-quality evidence; personal data or uncertain quality goes to review.
It makes no model call and writes no memory. [Work through the example](examples/memory/readme.md).

The reusable library is `ufd`; the OCaml entry point is `Ufd`.
Link `ufd.decision` for the policy engine alone, `ufd.chat` for agent turns,
`ufd.uf` for the UF MCP adapter, and `ufd.journal` for existing turn persistence.

## Run an agent over UF

Start a built UF project, then provide its URL, a scoped token and a model key.
From the UFD directory:

```sh
export UF_URL=http://127.0.0.1:8787/mcp
# Set UF_TOKEN to a scoped token issued by your UF project.
# Set OPENAI_API_KEY for the current model adapter.
opam exec -- dune exec ufd -- serve
```

UFD discovers only the tools visible to that UF credential. Agent allowlists
and approval rules further constrain their use. Missing credentials, failed
discovery or an empty catalog fail startup. [Agent setup](docs/agents.md)
explains local project credentials, client authentication and approvals.

For the explicit offline finance demo:

```sh
opam exec -- dune exec ufd -- demo
opam exec -- dune exec ufd -- serve --finance
```

## Boundaries and status

[Architecture and enterprise-memory direction](docs/architecture.md) ·
[Migration from oagent](docs/migration.md) ·
[Typed decisions and replay](docs/decisions.md) ·
[Journal, tracing and tests](docs/operations.md)

Implemented: typed policy evaluation, bounded judgments, replay/simulation,
agent and conversation execution, UF MCP tool access, approval, journal
persistence and telemetry. The current server is for a trusted single-user
setup. Multi-tenant memory, retrieval, retention enforcement and native durable
UF decision orchestration remain future work; see the architecture boundary.

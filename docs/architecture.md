# The decision tier

UFD owns how to decide and explain. UF owns how work is exposed, scheduled,
executed durably and delivered. An agent is one decision-making strategy; a
policy can also be entirely deterministic and require no model.

| Owner | Responsibility |
| --- | --- |
| UF | Function schemas, protocols (HTTP, SSE, MCP, gRPC), access enforcement, durable request identity, job leases, workflow topology, topic delivery, embedded UFS lifecycle and execution traces |
| UFS (Recollect) | Immutable bitemporal storage, atomic CAS batches, pinned graph references (`/v1/graph`), replay (`/v1/replay`) and optional downstream projections (PostgreSQL `recollect.*` schema, KuzuDB) |
| UFD | Typed decision policies, ontology-driven agent & skill resolution, bounded model judgments, tool selection, approvals, AG-UI event streaming, recorded reasons, replay and simulation |
| Enterprise application | Tenant identity, source authority, domain policy, retention obligations and human review ownership |

UFD must not add another job queue, workflow scheduler or pub/sub broker.
A decision graph describes policy evaluation; a UF workflow describes durable
execution. UFD’s in-process `Agent.workflow` remains the existing turn recipe,
not a distributed workflow coordinator.

## Culture: small, self-contained, sealable libraries

Maintaining many small libraries with strict boundaries can feel heavier up front
than growing a monolith. Under surface engineering—and specifically to handle
software aging—that boundary discipline is deliberate:

- Keep each library small, self-contained, and narrowly scoped with an explicit
  public surface (`surfaces.json`, `.mli` interfaces, and private modules).
- Compose across boundaries rather than leaking domain concepts downward (UF
  stays domain-agnostic; UFS stays schema-agnostic; UFD composes over both as a
  library or single-process UF app).
- Aim to **seal** mature libraries once their contracts stabilize so they change
  slowly. Stable, low-churn, well-bounded libraries give both humans and coding
  agents reliable building blocks they can compose without hidden coupling.

## Current code

- `lib/decision`: typed expressions, compilation, interpretation and offline replay.
- `lib/agent` and `lib/chat`: decision-driven turns, tool selection and approvals.
- `lib/uf`: the current scoped MCP adapter to UF. It propagates trace context.
- `lib/journal`: existing atomic turn records and revision checks, with memory
  and PostgreSQL adapters. This is not a general enterprise-memory store.
- `lib/providers`: model/evaluator adapters behind injected interfaces.
- `lib/http`, `lib/mcp`, `lib/ag_ui`: existing client-facing adapters.
- `lib/telemetry`: instrumentation for decisions and turns, joined to UF traces.

The core decision package does not depend on an HTTP server, model provider or
running UF instance. The deployed agent tier connects through UF’s public MCP
surface. UF currently builds application runtimes rather than publishing an
OCaml infrastructure library that UFD can simply link; there is no fictitious
opam dependency on such a library.

## Enterprise memory, incrementally

The intended flow is:

1. A UF function or topic receives a source update under authenticated scope.
2. UF retrieves authorized evidence and normalizes source identity, version,
   provenance, observation time and access scope.
3. UFD evaluates an admission or reconciliation policy. Record the policy
   revision, observed evidence versions, judgment and proposed outcome.
4. A UF workflow performs approved effects. A review outcome pauses for a
   person; a rejection explains why no write should occur.
5. UF storage persists the accepted memory under its future contract. Later
   retrieval filters by current access and validity before UFD reasons over it.

A memory should be evidence with provenance and lifecycle, not just a chat
summary. Candidate facts may conflict, become stale or be superseded. Retrieval
must preserve source references and current permissions; a recorded decision
must not grant access to evidence the caller can no longer read.

These are design requirements, not implemented enterprise guarantees. The
current journal is single-user, has no retrieval index, and does not enforce
enterprise retention, deletion propagation or tenant separation. No raw
business evidence belongs in trace attributes. A receipt for omitted content
cannot substitute for that content during a new decision.

## Next integration boundaries

The existing adapter lists and calls UF tools. It does not yet turn every UFD
policy into a native UF function, persist a pending UF continuation as a decision
workflow, or consume topics itself. Durable results must remain pending until
UF reports a terminal outcome; restarting or retrying a UFD turn must not invent
a second submission. Implement this against UF’s durable request contract,
using UF jobs and workers, before claiming durable decision orchestration.

Define the UF storage contract before adding a UFD storage adapter. Reuse the
current typed decision engine and evidence records first. Add retrieval,
reconciliation and retention behavior as separately testable policies over that
contract, rather than extending the turn journal into another storage platform.

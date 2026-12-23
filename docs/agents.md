# Agents and UF

[Overview](../readme.md) · [Typed decisions](decisions.md) · [Operations](operations.md)

Run `dune exec ufd -- serve` from the repository root. The server
listens on `127.0.0.1` at `PORT` (default 8080). Check `GET /` or the startup
message for the active runtime. Restart to repeat discovery.

## Start the finance example

The explicit demo provides the `finance` agent and the
`route_review` decision without UF. Run
`dune exec ufd -- serve --finance`.

The local fixture accepts requests without a token when it uses memory and
no external model or evaluator. Set `AGENT_TOKEN` to require a bearer token.
[PostgreSQL](operations.md#postgresql) and external providers enable
authentication automatically.

For live, billable replies, set `UFD_OPENAI_MODEL=gpt-4.1-mini` and
`OPENAI_API_KEY` before startup. OpenAI receives the question, recent
conversation and a short finding with `store=false`.
[Configure Jev](decisions.md#choose-an-evaluator) separately for classification.

## Connect a UF project

Start `uf serve` in your built UF project. In a second terminal, set
`OPENAI_API_KEY` for model calls. From the same UF directory, run
`ufd serve` with the installed CLI or use the absolute path to
`_build/default/bin/ufd.exe serve` from the ufd build. Model calls
are billable. Startup discovery makes no model calls.

The default MCP endpoint is `http://127.0.0.1:8787/mcp`. Set `UF_URL` to a
trusted base URL or full MCP URL to override it. Remote endpoints require
HTTPS. On the default port, ufd first checks for UF’s unauthenticated
MCP challenge. It then verifies the server name with `initialize` and lists
visible tools with `tools/list`. Only use local discovery on a trusted machine.

### How UF credentials are chosen

1. **Explicit token.** Set `UF_TOKEN` to a bearer JWT. For example, in the UF
   starter project run `export UF_TOKEN="$(uf token sam --scopes 'quote:read')"`.
   You can then run ufd from any directory. An invalid explicit token
   never triggers a second attempt with project credentials.
2. **Local project.** With no `UF_TOKEN`, ufd can run `uf token` on loopback
   from a built, locally authenticated project. It checks the current directory
   for `.uf/functions.json`, `.uf/auth.json` and `.env`. UF handles signing.
   Its default identity is `sam` with all catalog scopes. Ufd caches the
   one-hour token for 55 minutes and renews it on demand. Set `UF_BIN` if the
   executable is outside PATH.
3. **Fail closed.** Missing model credentials, a failed or empty UF listing, or
   a two-second startup timeout fail startup. Select `serve --finance` explicitly
   to run the synthetic demo. No failure silently switches to finance.

Remote and OIDC projects require an explicit `UF_TOKEN`. Discovery and
execution use the same credential source. Refresh an explicit token in the
environment and restart ufd when it expires. Keep signing keys in UF.

An empty registry gets an `assistant` agent using `gpt-4.1-mini` and up to
the first 64 visible tools. Existing registrations are left alone. Limit the
UF token to tools whose schemas and results you can share with the model
and client. Approval is required by default.

## Send a request

In a client terminal, run the command printed at startup to load any
generated tokens from the private temporary file. The local demo skips
this step. For stable credentials across restarts, set `AGENT_TOKEN` and,
for UF, distinct `AGENT_ADMIN_TOKEN` and `APPROVAL_TOKEN` before startup.
Keep UF, admin and approval credentials server-side.

```sh
base="http://127.0.0.1:${PORT:-8080}"
agent_api() {
  if [ -n "${AGENT_TOKEN:-}" ]; then
    set -- -H "Authorization: Bearer $AGENT_TOKEN" "$@"
  fi
  curl -sS -N -H 'Content-Type: application/json' "$@"
}
```

For finance, try a JSON turn.

```sh
agent_api "$base/agents/finance/runs" -d '{
  "idempotency_key":"turn-1","input":"Why was my transfer held?"
}'
```

For the UF starter agent, stream a turn over AG-UI.

```sh
agent_api "$base/ag-ui/assistant" -d '{
  "runId":"starter","messages":[{"id":"q1","role":"user","content":"What can you help with?"}]
}'
```

### Register a UF agent and stream a turn

Confirm that `split` appears in the first response before registering the agent.

```sh
agent_api -H "X-Agent-Admin: $AGENT_ADMIN_TOKEN" "$base/tools"
agent_api -H "X-Agent-Admin: $AGENT_ADMIN_TOKEN" "$base/agents" -d '{
  "name":"math","instructions":"Use split for credit allocation. Report each share and the remainder.",
  "model":"gpt-4.1-mini","tools":["split"],"max_steps":2,"custom_event":"credits.split"
}'
agent_api "$base/ag-ui/math" -d '{
  "runId":"one","messages":[{"id":"m1","role":"user","content":"Split 100 credits among 3 people."}]
}'
```

The SSE stream starts with `RUN_STARTED`. Save its `threadId`. The server
uses stored history and reads the final user message as new input. It rejects
client-supplied tools. UF mode emits text and tool events, message and state
snapshots, and a named `CUSTOM` event per result if configured.

### Approve or deny a UF call

By default, the agent pauses before each call. Inspect the proposed name and
arguments in `RUN_FINISHED.outcome.interrupts[0].metadata.call`. A trusted
approver can replace both placeholders below with the thread and interrupt IDs.

```sh
agent_api -H "X-Approval-Token: $APPROVAL_TOKEN" "$base/ag-ui/math" -d '{
  "threadId":"REPLACE_THREAD","runId":"two","messages":[],
  "resume":[{"interruptId":"REPLACE_INTERRUPT","status":"resolved","payload":{"approved":true}}]
}'
```

Approval expires after 15 minutes. Send `approved:false` to deny or clear a
stale request. For automatic execution, list audited names in `UF_AUTO_TOOLS`,
separated by commas. An agent can still require approval via `approval_tools`.

UF enforces grants. The agent checks the registered version and tool contract
again before dispatch. For deferred jobs it supplies the idempotency key
and returns UF’s receipt. UF manages execution and further approvals.
If the process dies during dispatch, inspect UF before intervening. The run
stays reserved to avoid repeating an action with an unknown outcome.

## Resume a conversation

| Action | JSON | AG-UI |
| --- | --- | --- |
| Start | Omit `chat_id`. Save the returned ID. | Omit `threadId`. Save it from `RUN_STARTED`. |
| Continue | Send the same `chat_id` and a new `idempotency_key`. | Send the same `threadId`, a new `runId` and a new user message. |
| Replay | Repeat the original request and key. | Reuse the run and thread IDs with `messages:[]`. |

An unknown ID starts a chat. `session_id`, `conversation_id` and `thread_id`
are aliases for `chat_id`. A reused key with different input conflicts.
Send turns sequentially. UF allows one active run or pending approval per thread.
The model sees the active turn and up to eight previous completed exchanges.

## API reference

| Endpoint | Purpose |
| --- | --- |
| `POST /agents/:name/runs` | Send `idempotency_key` and `input`. UF also accepts `resume`. |
| `POST /ag-ui/:name` | Stream a turn or replay committed events. |
| `GET /runs/:id` | Read status, answer and trace ID. |
| `GET /threads/:id/messages` | Read history. Finance returns an array. UF returns a page. |
| `POST /mcp` | JSON-RPC discovery and invocation. UF exposes enabled agents. Finance exposes the agent and decision. |
| [Decision endpoints](decisions.md#finance-http-api) | Evaluate, replay and simulate in finance mode. |

### UF-only endpoints

| Endpoint | Purpose |
| --- | --- |
| `GET /tools`, `GET /agents`, `GET /agents/:name` | Admin. Discover tools or read registered agents. |
| `POST /agents`, `PUT /agents/:name` | Admin. Create or replace a definition. Include the current version on replacement. |
| `GET /threads`, `GET /threads/:id` | List chats or read one chat. |
| `PATCH /threads/:id` | Send the current `version` with `title` or `archived`. Set `archived:false` to reopen. |

Admin requests also require `X-Agent-Admin`. Set `enabled:false` to disable
an agent. `max_steps` limits serial calls to 1–8 (default 4). Agent, thread
and message pages return `items` and `next_after`. Use `?limit=50&after=0`
to start, then pass the cursor as `after`. The maximum page size is 100.

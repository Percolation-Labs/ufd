# Single-process UF + UFD + UFS Agent Example

This example runs **domain functions, UFD ontology/decisions, AG-UI SSE streaming, and embedded Recollect (UFS)** inside **one single UF process** — no second HTTP server and no Postgres required.

## Run

1. Install `ufd` into your opam switch once from the repo root:
   ```sh
   opam exec -- dune install
   ```
2. Build and start this UF project (with `OPENAI_API_KEY` set for live OpenAI calls, or omit it for local synthetic replies):
   ```sh
   cd examples/uf_agent
   uf build
   UF_STREAM_DEADLINE=120 uf serve
   ```
3. Register an agent and stream an AG-UI turn over native SSE (`Accept: text/event-stream`):
   ```sh
   TOKEN=$(uf token alice --scopes 'agents:admin agents:run rooms:read rooms:write')
   curl -sS -X POST http://127.0.0.1:8787/save_agent \
     -H "Authorization: Bearer $TOKEN" \
     -H "Content-Type: application/json" \
     -d '{"name":"ops_coordinator","model":"gpt-4.1-mini","instructions":"Help coordinate room messages and notes.","tools":["post_message","save_note","get_note"],"approval_tools":["save_note"],"enabled":true,"max_steps":4}'
   curl -sS -N -X POST http://127.0.0.1:8787/stream_agent \
     -H "Authorization: Bearer $TOKEN" \
     -H "Content-Type: application/json" \
     -H "Accept: text/event-stream" \
     -d '{"agent":"ops_coordinator","runId":"r1","threadId":"t1","messages":[{"id":"m1","role":"user","content":"Post hello to room launch"}]}'
   ```

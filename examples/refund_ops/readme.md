# Decision-Gated Refund Agent (UF + UFD + Embedded UFS)

This example builds a production-style **refund operations agent** inside a single UF binary. Every call to `issue_refund` is automatically evaluated by the compiled `refund_gate` format-2 decision policy (`../decisions/refund_gate.json`), producing one of three outcomes:

- **`allow`** — small refund for a high-trust customer: executes immediately.
- **`require_approval`** — large refund ($450): pauses the AG-UI stream with an interrupt until a human approves and resumes the thread.
- **`deny`** — low-trust customer or missing receipt: blocked cleanly without touching the ledger.

Works with live `OPENAI_API_KEY` **or** with zero API keys (the built-in synthetic model inspects the order in Recollect and proposes `issue_refund` directly so you can exercise all three gate paths locally).

## Run

```sh
cd examples/refund_ops
uf key && uf build
UF_STREAM_DEADLINE=120 uf serve &

export TOKEN="$(uf token alice --scopes 'agents:admin agents:run orders:read orders:write refunds:write')"

# 1. Seed three orders (allow / require_approval / deny)
curl -sS -X POST http://127.0.0.1:8787/create_order -H "Authorization: Bearer $TOKEN" -H "Content-Type: application/json" \
  -d '{"order_id":"ord-allow","amount_cents":4500,"account_age_days":120,"trust_score":88,"has_receipt":true,"is_vip":false}'
curl -sS -X POST http://127.0.0.1:8787/create_order -H "Authorization: Bearer $TOKEN" -H "Content-Type: application/json" \
  -d '{"order_id":"ord-big","amount_cents":45000,"account_age_days":120,"trust_score":88,"has_receipt":true,"is_vip":true}'
curl -sS -X POST http://127.0.0.1:8787/create_order -H "Authorization: Bearer $TOKEN" -H "Content-Type: application/json" \
  -d '{"order_id":"ord-risky","amount_cents":4500,"account_age_days":5,"trust_score":15,"has_receipt":true,"is_vip":false}'

# 2. Register the refund_gate decision model, refund_skill, and refund_executor agent
curl -sS -X POST http://127.0.0.1:8787/save_decision_model -H "Authorization: Bearer $TOKEN" -H "Content-Type: application/json" \
  --data-binary @../decisions/refund_gate.json
curl -sS -X POST http://127.0.0.1:8787/save_skill -H "Authorization: Bearer $TOKEN" -H "Content-Type: application/json" \
  -d '{"name":"refund_policy_skill","instructions":"Execute refunds strictly through issue_refund using verified order metadata.","tools":["issue_refund"]}'
curl -sS -X POST http://127.0.0.1:8787/save_agent -H "Authorization: Bearer $TOKEN" -H "Content-Type: application/json" \
  -d '{"name":"refund_executor","model":"gpt-4.1-mini","instructions":"Process verified customer refund requests.","skills":["refund_policy_skill"],"tools":["issue_refund"],"decision_models":["refund_gate"],"enabled":true,"max_steps":4}'

# 3. Auto-allowed refund (completes immediately)
curl -sS -N -X POST http://127.0.0.1:8787/stream_agent -H "Authorization: Bearer $TOKEN" -H "Content-Type: application/json" -H "Accept: text/event-stream" \
  -d '{"agent":"refund_executor","runId":"r-allow","threadId":"t-allow","messages":[{"id":"m1","role":"user","content":"Process refund for ord-allow"}]}'

# 4. High-value refund (emits RUN_FINISHED with outcome.type = "interrupt")
curl -sS -N -X POST http://127.0.0.1:8787/stream_agent -H "Authorization: Bearer $TOKEN" -H "Content-Type: application/json" -H "Accept: text/event-stream" \
  -d '{"agent":"refund_executor","runId":"r-big","threadId":"t-big","messages":[{"id":"m1","role":"user","content":"Process refund for ord-big"}]}'

# 5. Resume the interrupted thread after human approval (paste the interrupt id from step 4)
curl -sS -N -X POST http://127.0.0.1:8787/stream_agent -H "Authorization: Bearer $TOKEN" -H "Content-Type: application/json" -H "Accept: text/event-stream" \
  -d '{"agent":"refund_executor","runId":"r-big-resume","threadId":"t-big","approved":true,"messages":[],"resume":[{"interruptId":"<INTERRUPT_ID>","status":"resolved","payload":{"approved":true}}]}'

# 6. Low-trust refund (denied cleanly without executing issue_refund)
curl -sS -N -X POST http://127.0.0.1:8787/stream_agent -H "Authorization: Bearer $TOKEN" -H "Content-Type: application/json" -H "Accept: text/event-stream" \
  -d '{"agent":"refund_executor","runId":"r-deny","threadId":"t-deny","messages":[{"id":"m1","role":"user","content":"Process refund for ord-risky"}]}'
```

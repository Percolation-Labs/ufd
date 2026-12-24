# Multi-Skill & Multi-Agent Incident Commander (UF + UFD + Embedded UFS)

This example demonstrates two real-world agentic system patterns in one UF binary:

1. **Skill Composition** — Register reusable `triage_skill` and `remediation_skill` entities in Recollect, then attach both to `incident_commander`. UFD merges their `instructions` and `tools` and pins exact tool revisions.
2. **In-Process Multi-Agent Delegation** — Expose a `consult_security_reviewer` tool that invokes a narrower read-only UFD specialist agent (`security_reviewer`) via `Chat.run` in the same process and UFS store, returning its audited finding to the coordinator.
3. **Human-Approved Remediation** — `trigger_rollback` is omitted from `auto` and listed in `approval_tools`, so the coordinator must pause for operator sign-off before rolling back production.

## Run

```sh
cd examples/incident_commander
uf key && uf build
UF_STREAM_DEADLINE=120 uf serve &

export TOKEN="$(uf token alice --scopes 'agents:admin agents:run ops:read ops:write ops:rollback')"

# 1. Seed an incident
curl -sS -X POST http://127.0.0.1:8787/report_incident -H "Authorization: Bearer $TOKEN" -H "Content-Type: application/json" \
  -d '{"incident_id":"inc-42","service":"checkout-api","severity":"sev1","summary":"Elevated 503s after v2.14 deploy"}'

# 2. Register specialist sub-agent (read-only tools only)
curl -sS -X POST http://127.0.0.1:8787/save_agent -H "Authorization: Bearer $TOKEN" -H "Content-Type: application/json" \
  -d '{"name":"security_reviewer","model":"gpt-4.1-mini","instructions":"Assess auth, session, and data integrity risks before rollbacks.","tools":["check_service_health"],"enabled":true,"max_steps":3}'

# 3. Register two composable skills
curl -sS -X POST http://127.0.0.1:8787/save_skill -H "Authorization: Bearer $TOKEN" -H "Content-Type: application/json" \
  -d '{"name":"triage_skill","instructions":"Always inspect service health and consult security_reviewer before recommending a rollback.","tools":["check_service_health","consult_security_reviewer"]}'
curl -sS -X POST http://127.0.0.1:8787/save_skill -H "Authorization: Bearer $TOKEN" -H "Content-Type: application/json" \
  -d '{"name":"remediation_skill","instructions":"Use trigger_rollback only after confirming rollback safety.","tools":["trigger_rollback"]}'

# 4. Register coordinator agent composing both skills
curl -sS -X POST http://127.0.0.1:8787/save_agent -H "Authorization: Bearer $TOKEN" -H "Content-Type: application/json" \
  -d '{"name":"incident_commander","model":"gpt-4.1-mini","instructions":"Coordinate production incident triage and safe rollbacks.","skills":["triage_skill","remediation_skill"],"approval_tools":["trigger_rollback"],"enabled":true,"max_steps":6}'

# 5. Inspect resolved effective_instructions and pinned tools
curl -sS -X POST http://127.0.0.1:8787/resolve_agent -H "Authorization: Bearer $TOKEN" -H "Content-Type: application/json" \
  -d '{"name":"incident_commander"}'

# 6. Stream a turn (delegates to security_reviewer in-process)
curl -sS -N -X POST http://127.0.0.1:8787/stream_agent -H "Authorization: Bearer $TOKEN" -H "Content-Type: application/json" -H "Accept: text/event-stream" \
  -d '{"agent":"incident_commander","runId":"r1","threadId":"t1","messages":[{"id":"m1","role":"user","content":"Investigate inc-42 and advise on rolling back checkout-api to v2.13"}]}'
```

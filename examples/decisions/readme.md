# UFD Decision Model Cookbook

Four runnable format-2 decision policies covering deterministic tool gates, release gates, compliance checks, and shared probabilistic model judgments.

| Policy | Pattern | Model Required? |
| --- | --- | --- |
| `refund_gate.json` | Refund & fraud-risk gate (`allow` / `require_approval` / `deny`) — attaches directly to an agent's `issue_refund` tool | No |
| `deploy_release.json` | Production deployment release gate (CI, rollback, freeze window, canary error bps, test coverage score) | No |
| `data_export_gate.json` | PII & bulk data export compliance policy | No |
| `support_triage.json` | Multi-class support triage with ONE shared `choose` judgment (`jev` or `EVALUATOR_URL`), security/outage risk floors, and threshold simulation | Only if not short-circuited by critical severity |

## Quick Commands

```sh
# Validate every policy
for f in examples/decisions/*_gate.json examples/decisions/deploy_release.json examples/decisions/support_triage.json; do
  opam exec -- dune exec ufd -- validate "$f"
done

# Deterministic refund gate (allow / require_approval / deny)
opam exec -- dune exec ufd -- evaluate examples/decisions/refund_gate.json examples/decisions/refund_allow.json
opam exec -- dune exec ufd -- evaluate examples/decisions/refund_gate.json examples/decisions/refund_approve.json
opam exec -- dune exec ufd -- evaluate examples/decisions/refund_gate.json examples/decisions/refund_deny.json

# Deployment & data export gates
opam exec -- dune exec ufd -- evaluate examples/decisions/deploy_release.json examples/decisions/deploy_input.json
opam exec -- dune exec ufd -- evaluate examples/decisions/data_export_gate.json examples/decisions/export_input.json

# Probabilistic support triage + zero-cost replay & threshold simulation
work=$(mktemp -d)
UFD_DECISION_MODEL=jev-1.14.0 opam exec -- dune exec ufd -- evaluate \
  examples/decisions/support_triage.json examples/decisions/support_input.json > "$work/trace.json"
opam exec -- dune exec ufd -- replay examples/decisions/support_triage.json "$work/trace.json"
opam exec -- dune exec ufd -- simulate examples/decisions/support_triage.json "$work/trace.json" \
  examples/decisions/support_thresholds.json
```

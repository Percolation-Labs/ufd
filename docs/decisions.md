# Typed decisions

[Overview](../readme.md) · [Agents](agents.md) · [Operations](operations.md)

OCaml compiles a JSON definition into a typed expression tree. Only a visited
`choose` node asks an evaluator for a judgment. OCaml checks the label and
probability distribution, then applies the policy. A low probability follows
the fallback. An invalid judgment fails the evaluation.

## Try a decision without a model

Run from the repository root. With no history, the first guard sends the
case to `human_review` and skips classification.

```sh
work=$(mktemp -d)
echo '{"has_history":false}' > "$work/input.json"
dune exec ufd -- validate examples/finance.json
dune exec ufd -- evaluate examples/finance.json "$work/input.json"
```

## Choose an evaluator

| Provider | Configuration |
| --- | --- |
| Jev System One | Export `JEV_API_KEY` and set `UFD_DECISION_MODEL=jev-1.14.0`. |
| Trusted HTTP classifier | Set `EVALUATOR_URL` instead. Keep credentials out of the URL. |
| Finance fixture | Leave both settings unset. The demo and finance server select `unrecognized` at 0.85. |

The CLI’s `evaluate` command requires a configured provider when it reaches
`choose`. The provider receives the question, allowed labels and full transient
evidence. Check its retention policy. A custom HTTP classifier should return
a result like this one.

```json
{"selected":"unrecognized","probabilities":{"duplicate":0.1,"unrecognized":0.9,"other":0}}
```

## Compose and test a decision policy

The [finance tree](../examples/finance.json) uses format 1. The
[payment policy](../examples/policy.json) uses format 2 to share one judgment
between two rules.

1. Check for history at most 30 days old with at least 70 quality points out of 100.
   If any check fails, stop before calling Jev.
2. Ask Jev for the distribution. If `other` reaches 0.10, request human review.
3. Otherwise accept the selected label at 0.85 or higher, or request review.

Each named expression runs at most once per evaluation. All definitions
belong to one revision. Each `ref` has its own node ID and names a definition.
The compiler checks every branch and rejects duplicate IDs, dangling references,
cycles, unused definitions and type mismatches. The limit is 1,024 nodes.

| Type | Expressions |
| --- | --- |
| Boolean | `field`, `bool`, `and`, `or`, `not`, `greater`, `score_at_least`, `at_least` |
| Integer | `field`, `int` |
| Score | `score` with an integer field, unit and inclusive bounds |
| Judgment | `choose` over a subset of the output labels |
| Probability | `probability` of a label from a judgment, between 0 and 1 |
| Decision | `literal`, `if`, `accept` |

All types support `ref`. Boolean terms short-circuit from left to right.
Score comparisons require the declared unit and an in-range threshold.

## Replay and simulate

With `JEV_API_KEY` exported and `EVALUATOR_URL` unset, run the example below.
Only `evaluate` makes a billable call. Setting the review threshold to zero
deliberately triggers review even when the probability of `other` is zero.

```sh
work=$(mktemp -d)
policy=examples/policy.json
echo '{"has_history":true,"age_days":10,"quality":95,"evidence":"The same card payment posted twice."}' > "$work/input.json"
UFD_DECISION_MODEL=jev-1.14.0 dune exec ufd -- evaluate "$policy" "$work/input.json" > "$work/trace.json"
dune exec ufd -- replay "$policy" "$work/trace.json"
echo '{"other_risk":0.0}' > "$work/thresholds.json"
dune exec ufd -- simulate "$policy" "$work/trace.json" "$work/thresholds.json"
```

**Replay** checks the recorded path and outcome using saved fields and judgments.
**Simulation** checks that baseline, then overrides probability thresholds by
`accept` or `at_least` node ID. It returns the original outcome, simulated
trace and changed values. A null side means the node was skipped. If a new
path needs an unobserved field or judgment, simulation returns `unobserved_leaf`.

Neither operation runs tools, calls a model or writes to the journal. Protect
trace files. They contain flags, scores and judgments. The format 2 digest
checks the definition revision. It does not authenticate a supplied trace.

## Finance HTTP API

Start the [finance server](agents.md#start-the-finance-example) and use its bearer
token. Save the `evaluation_id` from the first response as `:id`. Replay and
simulation require the same release.

| POST path | Request body |
| --- | --- |
| `/decisions/route_review/evaluate` | `{"has_history":true,"evidence":"synthetic case"}` |
| `/decisions/route_review/evaluations/:id/replay` | Empty |
| `/decisions/route_review/evaluations/:id/simulate` | `{"n3":0.95}` |

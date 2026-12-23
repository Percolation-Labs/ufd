# Memory admission policy

This example is a policy over evidence metadata, not a storage implementation.
Run these commands from the UFD root:

```sh
opam exec -- dune exec ufd -- validate examples/memory/admission.json
opam exec -- dune exec ufd -- evaluate examples/memory/admission.json examples/memory/input.json > /tmp/ufd-admission.json
opam exec -- dune exec ufd -- replay examples/memory/admission.json /tmp/ufd-admission.json
```

The supplied input produces `retain_candidate`. Missing provenance produces
`reject`. Personal data, age outside 0–30 days, or quality below 80/100 produces
`human_review`. The quality score has an explicit scale; invalid scores fail
validation. No model or storage operation runs.

A trusted UF ingestion function would derive these fields from validated source
evidence and invoke the policy. Treating caller-supplied flags as permission
would be unsafe: UF authorization, tenant isolation and real retention rules
remain independent requirements. `retain_candidate` is a proposal for a later
approved UF workflow step, not confirmation that a memory was stored.

The future integration is source event -> authorized evidence -> this decision
-> review or approved UF storage operation. The current example exercises only
the decision and replay steps.

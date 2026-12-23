# Migrating oagent to UFD

The local project is now `/Users/sirsh/code/ufd`. The original source snapshot
was preserved during the move; `.local` data moved with the directory.

| Old name | New name |
| --- | --- |
| opam package / root library `oagent` | `ufd` |
| OCaml module `Oagent` | `Ufd` |
| `oagent.core`, `Oagent_core` | `ufd.core`, `Ufd_core` |
| `oagent.http`, `Oagent_http` | `ufd.http`, `Ufd_http` |
| `oagent.store`, `Store` | `ufd.journal`, `Journal_store` (or `Ufd.Journal`) |
| Other `oagent.*` libraries | Corresponding `ufd.*` libraries |
| `agentctl` | `ufd` |
| `OAGENT_*` environment variables | Corresponding `UFD_*` variables |
| OTel service and metric prefix `oagent` | `ufd` |

Update Dune dependencies, imports, scripts, model/test environment names and
trace dashboards. Old package/module/CLI names are not aliases. `UF_*`,
`OPENAI_API_KEY`, `JEV_API_KEY`, `AGENT_TOKEN`, `AGENT_ADMIN_TOKEN`,
`APPROVAL_TOKEN` and `DATABASE_URL` retain their meanings.

`ufd serve` now requires a usable UF catalog and the current model adapter’s
credentials. It fails closed instead of silently starting finance. Use
`ufd demo` or `ufd serve --finance` for synthetic offline examples.

## Existing data

Do not rename or recreate an existing journal database. The `oagent` SQL schema,
advisory-lock identity and checksummed `db/001.sql` and `db/002.sql` remain
unchanged. `ufd install` uses those same migrations. This avoids invalidating
migration digests or making stored turns appear to have disappeared.

The journal is separate from the planned UF storage tier. No automatic export
of business data, tenant migration or storage conversion is performed.

Rebuild from the new directory:

```sh
opam install . --deps-only
opam exec -- dune build @all @fmt @architecture @runtest
```

This source directory has no Git metadata or configured remote. Moving it did
not rename or publish a hosted repository.

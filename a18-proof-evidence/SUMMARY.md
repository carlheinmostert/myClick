# A18 sacrificial-stack live proof

## Table of contents

1. [Verdict](#verdict)
2. [Stack](#stack)
3. [Behaviours](#behaviours)
4. [Bug found](#bug-found)
5. [Evidence files](#evidence-files)

## Verdict

All seven behaviours **PASS** on sacrificial project `a18rigproof` (ports 55421–55427).
`myclick` stack on 54322 was left untouched. Stack torn down via `scripts/sql-test-rig.sh down`
at the end of the run.

Rig may become the default agent path **only after** the heal boolean fix in this branch is
merged (see Bug found). Until then, from-zero `supabase-sql-tests.yml` remains trusted for CI;
locally, prefer this branch's rig over an unfixed tip.

## Stack

- Worktree: `/Users/chm/dev/myclick-a18-rig-proof`
- Branch: `chore/a18-sacrificial-rig-proof` (from `origin/chore/fast-sql-test-harness` @ 8e3010a5)
- Sibling B (claim=1): `/Users/chm/dev/myclick-a18-rig-proof-b` (detached; removed after proof)
- project_id: `a18rigproof` (local config only; not committed)

## Behaviours

| # | Behaviour | Result | Evidence |
|---|---|---|---|
| 1 | `down` volume/stamp targets proven stack only | PASS | `01-down.log`, `01-myclick-after-down.txt`, `01-volumes-after-down.txt` |
| 2 | stamp+fingerprint do NOT propagate through `CREATE DATABASE … TEMPLATE` | PASS | `02-stamp-fingerprint.txt` |
| 3 | `datallowconn` healing + `pg_terminate_backend` during live snapshot | PASS (found bug) | `03-heal-datallowconn.txt`, `03-door-forms.txt`, `03-snapshot-terminate.txt` |
| 4 | canary ACL/settings on real stack | PASS | `01-up.log`, `04-canary-live.txt` |
| 5 | docker label/publish-filter with two stacks up | PASS | `05-docker-labels.txt`, `05-status.txt` |
| 6 | kill-mid-swap recovery via staged `rig_*_newpg_*` | PASS | `06-heal-mid-swap.txt`, `06-rebuild-after-heal.log` |
| 7 | incident A mid-rebuild + B run/rebuild claim=1; docker-off-PATH live+stopped | PASS | `07-b-run.log`, `07-b-rebuild.log`, `07-a-rebuild.log`, `07-docker-off-*.txt` |

Full assertion list: `RESULTS.txt`. Full console: `PROVE-LIVE-FULL.log`.

## Bug found

`heal_stack` / `cmd_run` compared `datallowconn::text` to `'f'`. Live Postgres returns
`'false'`/`'true'` for `::text`; shim fixtures return `'f'`/`'t'`. Heal was dead on a real
stack. Fixed via `_pg_datallowconn_tf` (CASE WHEN → `t`/`f`) + static lock in
`test-sql-test-rig.sh` + README note.

## Evidence files

See directory listing. Proof runner: `prove-live.sh`.

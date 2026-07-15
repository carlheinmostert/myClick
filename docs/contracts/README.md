# Help contracts (source)

Source `help-contract.yaml` files are the implementation-side evidence bridge defined by
[ADR-0037](../adr/0037-structured-help-contracts-and-evidence-projection.md). Each one records the
current observable behavior of a module beside its code, so the human-authored Help corpus in
`myclick-help` can be checked for drift without ever reading private implementation.

A contract is **implementation evidence for Help authors — it is not the Help corpus.**

## Where contracts live

Beside the code they describe: `<module>/help-contract.yaml` (for example
`ios/MyClick/Clicks/help-contract.yaml`). The canonical shape is
[`help-contract.schema.json`](./help-contract.schema.json) — versioned JSON Schema
(`schema_version: 1`).

## The three hard rules

1. **Contracts live beside code.** A contract sits next to the implementation it owns, so a
   behavior change and its contract update travel in the same diff.
2. **`owns` globs must not overlap.** Every user-visible file is owned by exactly one contract (or
   explicitly excluded with a specific reason). Overlaps and gaps are validation failures — that is
   what makes coverage claims auditable.
3. **Every load-bearing fact REQUIRES ≥1 `evidence.tests` entry.** Ordinary visible-UI facts may
   cite implementation code alone. Any privacy, security, recognition, permission, retention or
   destination claim is `load_bearing: true` and must cite at least one real automated test. A
   load-bearing claim is a test obligation, not a comment.

Every fact — load-bearing or not — must also cite at least one real `evidence.code` path.

### The one honest exception to rule 3

The schema lets `evidence.tests` be empty so a load-bearing fact can be **recorded before its test
is written** — but only honestly. When tests is empty on a load-bearing fact you MUST note the gap
in `honest_limits` (and, where relevant, `failures`). Per ADR-0037 this is a *fail-loud activation
barrier*: the missing test keeps contract enforcement disabled rather than silently passing. An
empty `evidence.tests` must never be read as "no test needed." Close the gap by writing the test,
then cite it.

## Source superset vs Help-safe projection

The source contract is the **private superset**. A deterministic, allowlisted projection is what
crosses into `myclick-help` as a reviewable pull request. The projection:

- **strips** `owns`, all `evidence` (code and test paths) and `planned`;
- **keeps** `id`, `title`, `wave`, `purpose`, `mental_model`, `why_it_works_this_way`,
  `honest_limits`, `failures`, the `help` mappings, and per fact `{id, statement, load_bearing,
  roles, screens}` plus a deterministic fact hash;
- maps `implemented.since_build` to the projected `build`.

Code paths, test paths, planned behavior and internal engineering notes never cross the boundary;
a leakage check fails the build if they do. `myclick-help` records, per fact, the exact hash and
atoms a human reviewed, so when a source fact changes the old acknowledgement no longer matches and
Help validation reports drift for author review.

## Fields at a glance

| Field | Meaning |
| --- | --- |
| `schema_version` | Contract schema version (`1`). |
| `id`, `title`, `wave` | Stable id, human title, backfill/review wave (1-5). |
| `owns` | Non-overlapping glob(s) of user-visible files this contract owns. |
| `implemented.since_build` | Build since which the behavior ships (projected as `build`). |
| `purpose`, `mental_model`, `why_it_works_this_way` | Factual narrative seeds. |
| `honest_limits`, `failures` | Honest limits and user-safe failure behavior. |
| `facts[]` | Stable facts: `{id, statement, load_bearing, roles, screens, evidence{code, tests}}`. |
| `help` | `atoms`, `concepts`, `icons` this contract informs. |
| `planned` | Separate, never-projected record of not-yet-shipped work. |

# myClick Help contracts

## Table of contents

1. [Purpose](#purpose)
2. [Layout](#layout)
3. [Feature workflow](#feature-workflow)
4. [Validation](#validation)
5. [Enforcement activation](#enforcement-activation)
6. [Cross-repo setup](#cross-repo-setup)

## Purpose

Small `help-contract.yaml` files record implemented, user-visible behavior as evidence for the human-authored Help corpus. They sit beside the app modules they describe; the web contracts are held under `help-contracts/web/` instead, for the reason given in [Layout](#layout). They are not finished Help copy and they do not make internal engineering documents available to Help or the Assistant.

`implemented` is current implementation truth. `planned` is separately recorded and is never projected into live Help evidence.

## Layout

- `schema/v1.json` — versioned contract schema.
- `inventory.yaml` — behavior-bearing file inventory and justified exclusions.
- `discrepancies/*.yaml` — machine-readable conflicts that require an explicit human decision.
- `generated/app-contracts.json` — deterministic help-safe projection.
- module-local `help-contract.yaml` files — contracts and `owns` mappings.
- `web/help/`, `web/join/`, `web/console/` — the contracts for the web modules, held here rather
  than beside the code. `web/` is the Vercel deploy root, so every file under it is uploaded and
  served: the `help` and `join` contracts answered 200 on `myclick.camera` until 2026-08-18,
  handing out the internal source and test paths in their `evidence` blocks. The `console` contract
  joined them from a branch cut before that move and merged after it, so the assembled branch
  reinstated the leak at a new path without a conflict; it was moved here before any deploy carried
  it, so it never answered 200. The directory names mirror the paths each contract `owns`.
  Nothing else changes by holding them here — `contract_paths()` finds contracts anywhere in the
  repo, and `owns` globs and `evidence` paths resolve from the repo root, never from the contract's
  own directory.

  Placement is the one property no other check sees — `validate` reports zero gaps wherever a
  contract sits, and the projection is byte-identical either way. So it is asserted by a test
  instead: `tests/console/help-contract-not-in-web.test.mjs`, which runs on every PR and fails if
  any `help-contract.yaml` appears under `web/`.
- `scripts/help_contracts.py` — schema, semantic, evidence, inventory, impact and projection validator.

Only allowlisted narrative, fact, role, screen, concept, icon, atom, build and hash fields cross into `myclick-help`. Code paths, test paths, planned behavior, internal notes and discrepancy evidence do not.

## Feature workflow

1. Change the implementation and the `help-contract.yaml` that `owns` it in the same app PR — the one beside the code, or the matching one under `help-contracts/web/` for a web module.
2. Give every new fact a stable id and real code evidence.
3. Mark privacy, security, retention, permission, recognition and destination claims `load_bearing: true` and cite at least one automated test.
4. Regenerate the projection:

   ```bash
   python3 scripts/help_contracts.py build
   ```

5. If user-visible behavior genuinely did not change, put a specific line in the PR body:

   ```text
   help-impact: none - Refactored internal caching only; rendered behavior and failure copy are unchanged.
   ```

6. When a load-bearing fact changes, link the reviewable Help evidence/content PR:

   ```text
   help-pr: https://github.com/carlheinmostert/myclick-help/pull/123
   ```

Do not resolve a contract, code, protocol, ADR, brief, UX or Help conflict by choosing a winner silently. Add or update a discrepancy record and obtain a human decision with a linked commit.

## Validation

Create a virtual environment and install the pinned dependencies:

```bash
python3 -m venv .venv-help-contracts
.venv-help-contracts/bin/pip install -r help-contracts/requirements.txt
.venv-help-contracts/bin/python scripts/help_contracts.py validate
.venv-help-contracts/bin/python scripts/help_contracts.py build
.venv-help-contracts/bin/python scripts/help_contracts.py check-deterministic
.venv-help-contracts/bin/python -m unittest tests/test_help_contracts.py
```

`activation-check` additionally fails while a load-bearing discrepancy is open or cross-repo credentials are absent.

## Enforcement activation

The workflow and required check name are installed as `Help contract`, but changed-file merge enforcement is disabled until the repository variable `HELP_CONTRACT_ENFORCEMENT` is set to `active`.

Do not set it to `active` until:

1. full inventory validation reports zero gaps and overlaps;
2. every load-bearing fact has real automated test evidence;
3. every load-bearing discrepancy is resolved with a decision and linked commit;
4. the cross-repo GitHub App secrets below exist; and
5. branch protection requires the `Help contract` check on the relevant integration and release branches.

## Cross-repo setup

Create one GitHub App owned by `carlheinmostert`:

1. Give it repository permission `Contents: Read and write` and `Pull requests: Read and write`.
2. Install it only on private repositories `myClick` and `myclick-help`.
3. Store the App id as the app-repo Actions secret `HELP_PROJECTION_APP_ID`.
4. Generate a private key and store the complete PEM as the app-repo Actions secret `HELP_PROJECTION_PRIVATE_KEY`.
5. Run `Open Help projection PR` manually or merge a projection-changing app PR to prove it can push `automation/app-contract-projection` and open a visible PR in `myclick-help`.
6. Require `Help contract` in branch protection only after `python scripts/help_contracts.py activation-check` passes in CI.

The workflow deliberately fails rather than writing directly to Help `main` or silently skipping a missing token.

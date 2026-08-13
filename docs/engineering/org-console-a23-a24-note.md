# Organisation console A23 / A24 / A25 / A22 — branch note

## Table of contents

1. [What landed](#what-landed)
2. [Docs-on-main still owed](#docs-on-main-still-owed)
3. [A24 schema choice](#a24-schema-choice)

## What landed

Feature branch `feat/org-console-a23-a24`:

- **A23** — three-card overview (Licenses, Members, Audit log); rooms replace the admin body; Licenses holds steppers/basket/delivered meter; Members holds the table.
- **A25** — Create invitations is a modal; always `role: 'member'`; no join-as picker; outcomes stay in the modal.
- **A22** — Organisation cohort join links removed from the console; `create_organisation_invitation` and `list_organisation_invitations` raise fail-loud; migration `0123` revokes live unaddressed invitations.
- **A24** — `organisation_audit_log` + `_organisation_audit_append` + `list_organisation_audit_log`; monetary-impact RPCs append fail-loud; Audit log room in the console.

## Docs-on-main still owed

These falsify accepted docs that live on `main` via the Library rule:

- [ADR-0058](../adr/0058-addressed-invitations-and-per-photographer-flow.md) §2.2 ("The cohort link stays") — cohort links are retired for Organisations.
- Register decision 3 / any organisation register that kept cohort links.
- Help / mock copy that still shows join-link minting.

Commit those amendments on `main` (worktree-off-main + Library rebuild) when this feature merges; do not leave ADR-0058 claiming cohort links remain.

## A24 schema choice

Smallest fail-loud design:

| Column | Purpose |
| --- | --- |
| `organisation_id` | Scope |
| `actor_id` | Seat Admin who acted (`auth.uid()`) |
| `action` | Text verb (`organisation.licence_set`, `organisation.members_invited`, …) |
| `detail` | jsonb ids/counts/products — **no invitee emails** |
| `invoice_number` | null until billing; basket request is an Order |
| `created_at` | When |

No updates/deletes from clients. Insert failure raises and rolls back the triggering write.

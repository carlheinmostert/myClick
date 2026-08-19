# Portal E2E (A19)

Playwright-core automation for the Organisation console, fenced under `tests/portal/` so the dependency never rides the iOS app or the repo root.

## Table of contents

1. [What it covers](#1-what-it-covers)
2. [Auth](#2-auth)
3. [Safe writes](#3-safe-writes)
   - [Addresses the rig invents](#addresses-the-rig-invents)
4. [Local run](#4-local-run)
   - [Email — what actually happens](#email--what-actually-happens)
5. [CI](#5-ci)
   - [Exit codes, and why there are three](#exit-codes-and-why-there-are-three)
6. [Adding a case](#6-adding-a-case)

---

## 1. What it covers

Cases under `cases/`:

- **signin-overview** — test-door sign-in, open the test Organisation, assert three cards (Licenses / Members / Audit log), no cohort UI, dashboard RPC returns one row.
- **invite-mint-revoke** — Members → Invite modal → **pick a licence** → mint an invented address → status `Invited` (A32 shortened the vocabulary; the date moved into Comment, so the status is read out of the status CELL and not the whole row) → cancel → DB `member_status = invitation_cancelled`. Since A28 the case is no longer about a bare address: the modal carries exactly one `<select>`, it is the licence picker, and the minted row is asserted to carry that `licence_product` — the seat is reserved BY the mint, in the same transaction, which is what allows the invitation email to name a licence at all. It picks whichever product the Organisation can actually seat (streaming first, else photographer) and throws **`SKIP_NO_SEATS`** when neither has a spare, so this case skips on a bare staging condition too — it is not only the licence case that can.
- **licence-allocate-return** — climb the licence ladder on the admin's own row and come back down it, in **three presses**: press Photographer to take a photographer seat, press Photographer *again* to step DOWN onto a streaming seat, then press Streaming to hand it back. Each press is read back from `list_organisation_member_rows` rather than believed off `aria-pressed`, because the middle one looks exactly like a release on screen — the Photographer mark going dark — while writing an assignment, and only the server row tells the two apart. Skips loud on either of the two staging conditions it cannot fix:
  - **`SKIP_NO_SEATS`** until the test Organisation has a spare seat of **each** type. The case loops `["photographer", "streaming"]` and needs one of both: a photographer seat to take, and a streaming seat to step down onto. A spare photographer seat alone is **not** enough — each button is gated on the seat its own press would consume, so with no streaming seat spare the console greys the Photographer button out, and the second press would hit an `aria-disabled` button, write nothing, and eventually time out on a pressed-state that never changed. Mint seats via `sync_organisation_subscription` against the staging test org, then re-run.
  - **`SKIP_HELD_ELSEWHERE`** when the account already holds **any** Organisation seat, of **any** product, in **any** Organisation it belongs to. `assign_licence` refuses a second seat whoever is paying for it, and `reset_test_organisation` only clears seats in the test Organisation. The skip names the Organisation and the product; take the seat back by hand and re-run.

**That bullet used to describe A35 and was two versions stale, which cost a live run.** It said the case was "the SAME BUTTON pressed twice" and named a spare **photographer** seat as the only seat precondition. A40 replaced the two rival toggles with a three-rung ladder, so the second press is a step down rather than a release, and the case has needed a spare seat of **each** type since. On 2026-08-19 a photographer seat was released on the strength of the old text and the case would still have skipped, for want of a streaming seat: `A19 Portal E2E` held three paid photographer seats and **zero** streaming seats when that was checked. The `SKIP_HELD_ELSEWHERE` half was stale in the same direction: A40 widened it from a photographer seat in *another* Organisation to any seat anywhere, because a streaming seat held elsewhere fails the *second* press instead of the first, which is the same failure one step later and harder to read.

Against the A23 three-card IA (invite modal Members-only, audit log, no cohort UI, A20 no-account invite status) and the A30 Members table (one row of text per licence: six columns — Member, Status, Comment, Licence, Role, Change — short status words, and a licence column of two `aria-pressed` toggles rather than a menu or a radio panel).

A40 made those two toggles a **ladder rather than rivals**, which is what the case above exercises: the rungs are none → streaming → photographer, `aria-pressed` reads "at or above this rung" so a photographer row lights BOTH marks (the R99 seat includes the R49 one), and turning Photographer off assigns streaming instead of releasing. Releasing is the Streaming toggle, and it is the only press that costs no seat.

## 2. Auth

Default: **test door** — `scripts`-style `generate_link` token_hash + `web/console/env.js` hook → `verifyOtp` (same ticket exchange as `passkey-login-finish`).

Virtual authenticator is not the default: server RP ID / origin is locked to `myclick.camera`. Set `PORTAL_WEBAUTHN=1` only once a seeded credential path exists; today that path fails loud on purpose.

## 3. Safe writes

- Own Organisation named `PORTAL_TEST_ORG_NAME` (default `A19 Portal E2E`).
- Flagged via `mark_test_organisation` (founder must be `account.is_test_rig`).
- Reset via `reset_test_organisation` (fail-closed unless `organisation.is_test_rig`).

Do not point `PORTAL_ADMIN_EMAIL` at a real Organisation administrator.

### Addresses the rig invents

**Every invented address is a Resend sandbox address** — `delivered+<label>@resend.dev`. Resend's sandbox is designed to be sent to: it reports as delivered and does not touch domain reputation. The `+label` keeps the per-run uniqueness the invite case's wait depends on, and survives the invite RPC's `lower(btrim(...))` normalisation.

This is not cosmetic, and it replaces something that was actively harmful. The rig used to mint invitations to `a19-invitee-<timestamp>@example.test`. Minting an invitation queues the email on the row, the every-minute pg_cron drain claims it, and `send-organisation-invitations` posts it to **real Resend** — so those invitations were mailed for real, from the verified `myclick.camera` domain, to a reserved TLD that can never resolve. Every one was a guaranteed hard bounce, and hard bounces are charged against the reputation of the same domain that will carry real invitations to real parents. Twelve of the last fifteen sends from it were this rig's.

**The rig is no longer what keeps this safe.** `supabase/functions/_shared/email-core.mjs` refuses any recipient in an RFC 6761 / RFC 2606 reserved name (`.test`, `.invalid`, `.example`, `.localhost`, and `example.com/.net/.org`) inside the request builder, before a request is shaped — so a future caller reaching for a throwaway address is refused rather than mailed, whether or not it read this section. The refusal fails loud: the delivery row lands in `failed` with the address and the rule in `email_last_error`, and it does not retry, because a reserved name will not become deliverable. `supabase/functions/_shared/email-core.test.mjs` covers it and runs in `console-tests.yml` on every pull request.

## 4. Local run

One command once deps and secrets are set:

```bash
cd tests/portal && npm test
```

First time / CI-shaped setup:

```bash
cd tests/portal
npm install          # installs playwright-core + Chromium
npm run test:smoke   # harness / env.js checks only

# Live against staging (admin must be is_test_rig):
export PORTAL_SUPABASE_URL=https://….supabase.co
export PORTAL_SUPABASE_SERVICE_ROLE_KEY=…
export PORTAL_ADMIN_EMAIL=…          # is_test_rig account
# optional: PORTAL_SUPABASE_ANON_KEY=…  (else service_role is used as apikey)
# optional: PORTAL_BASE_URL=http://127.0.0.1:4177  (default; serves web/)
# optional: PORTAL_TEST_ORG_NAME="A19 Portal E2E"
npm test
```


Migration `0126` + canonical `mark_test_organisation` / `reset_test_organisation` must be applied on the target before live cases pass.

### Email — what actually happens

This section used to read "edge `RESEND_ENDPOINT` may point at a fake on staging; production default stays real Resend." That was wrong in the way that matters: `RESEND_ENDPOINT` is a Supabase secret an operator sets by hand, **nothing in this repository sets it**, and no deployment has it set. `grep -rIl RESEND_ENDPOINT` matches only `email-core.mjs`, its test, `email.ts`, and prose. Staging therefore resolves the production default and posts to real Resend with the real key.

So: **assume the live rig sends real mail.** The override still works and is still useful for a local fake, but it is not load-bearing and nothing should be written as though it were. What protects the sending domain is the reserved-name refusal in the request builder (see [Safe writes](#3-safe-writes)), which holds regardless of endpoint, caller, or what any future case does.

## 5. CI

`.github/workflows/portal-e2e.yml`:

- Triggers on every `pull_request` and on `push` to `staging` (and `main`, same pattern as other repo gates).
- The workflow file must exist **on the `staging` branch** for `push` to `staging` to run it — landing only on an integ branch is not enough.
- Always runs harness smoke (`harness/*.test.mjs`).
- Runs live cases when repository secrets `PORTAL_SUPABASE_URL`, `PORTAL_SUPABASE_SERVICE_ROLE_KEY`, and `PORTAL_ADMIN_EMAIL` are set (Carl allowed GHA to hold a staging secret).

No production deploy from this workflow. Add new cases under `tests/portal/cases/` and register them in `run.mjs` — do not invent a second harness.

### Exit codes, and why there are three

| Exit | Meaning | CI |
| --- | --- | --- |
| `0` | Every live case ran and passed | green |
| `1` | At least one live case failed | red |
| `2` | Nothing failed, but at least one live case **never ran** | green, plus a warning annotation and the reasons in the job summary |

A skip is not a failure — a case skips on a shared-staging condition it cannot fix and must not paper over, which is the operator's to clear. But a skip is also **not a pass**, and it used to report as one: `run.mjs` recorded a skipped case as `ok: true`, exited `0`, and closed with "N case(s) finished", so a licence case that never ran made the whole run look green. Exit `2` and the mandatory tally line are what make those two runs tell themselves apart.

The verdict lives in `harness/outcome.mjs` and is covered by `harness/outcome.test.mjs`. That placement is deliberate, and **the reason given here used to be false.** It read "the live path never runs in CI — the three `PORTAL_*` secrets are absent". All three have been set on the repository since **2026-08-13**, which is the same decision recorded two paragraphs up, and the live half runs on every run that can see them. That sentence also contradicted its own section.

What the placement actually rests on is still true: **the smoke step is the only portal step that always runs.** A pull request from a fork gets no secrets, `run.mjs` exits before `runLive` whenever any of the three is unset, and a live run can end at exit `2` having never reached a case at all. So anything whose correctness sits inside `run.mjs` goes unverified on exactly the runs where a wrong verdict does the most damage, and the decision it must protect is a pure module the smoke can import.

## 6. Adding a case

1. Add `cases/<name>.mjs` exporting `{ name, run }`.
2. Register it in `run.mjs` `CASES`.
3. Reset at the start of `run` via `ensureOrg` (already resets).
4. Assert screen and at least one RPC/DB fact. Fail loud; no silent skip. A case may skip ONLY on a staging condition it cannot fix and must not paper over, by throwing a message carrying a `SKIP_<REASON>` marker that says what an operator has to do — `skipMarkerIn` in `harness/outcome.mjs` matches any of them, so a new condition needs no change there. There are two today: `SKIP_NO_SEATS` and `SKIP_HELD_ELSEWHERE`.
5. Write the skip message as **an instruction to an operator**, not a description of a state. It is reproduced verbatim in the run summary and in the CI job summary, and it is the only thing telling a reader how to turn exit `2` back into exit `0`.
6. Invent addresses as `delivered+<label>@resend.dev`, never in a reserved name — see [Addresses the rig invents](#addresses-the-rig-invents).

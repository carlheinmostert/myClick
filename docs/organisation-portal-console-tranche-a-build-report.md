# Organisation console, tranche A — build report and test plan

## Table of contents

1. [Where it stands](#1-where-it-stands)
2. [What is already proven, without you](#2-what-is-already-proven-without-you)
3. [The one thing still unproven](#3-the-one-thing-still-unproven)
4. [Decisions I made while you were out](#4-decisions-i-made-while-you-were-out)
5. [Deviations from the plan, and why](#5-deviations-from-the-plan-and-why)
6. [To deploy, when you say so](#6-to-deploy-when-you-say-so)
7. [The test plan](#7-the-test-plan)
8. [What is still owed](#8-what-is-still-owed)

---

## 1. Where it stands

**Tasks 1 to 6 of the plan are built, tested, committed and pushed.** Task 7 is
the production deploy and device verification; the deploy is prepared but not
run, and the verification is yours.

Branch `feat/org-console-tranche-a`, cut from `staging`, registered on the wave
board as a spawn of workline A. Five commits:

| SHA | What |
|---|---|
| `5088aee6` | `list_my_organisations()`, its test, the seed-list entry |
| `cb2a40af` | the vendored Supabase SDK, its provenance, two guard tests |
| `bfff61de` | the data layer, sign-in, and rendering — 37 tests |
| `0a84c508` | the page itself |
| `86cdaa06` | keeping the Vercel link state out of the repo |

The new database read is **live on staging** and callable by `authenticated`,
not by `anon`.

## 2. What is already proven, without you

More than I expected going in.

**The database read.** Twelve assertions across six cases, run against the real
staging project inside a rolled-back transaction. The one that matters: a
**removed** member enumerates nothing. Also proven — an ordinary member (not an
admin) can still list their own Organisations, active-member counts exclude
removed people, and seat counts distinguish handed-out from spare. Staging was
byte-identical afterwards: zero organisations, zero memberships, zero
subscriptions, licences back to five.

**37 JavaScript tests**, using the test runner Node already ships — no
dependency, no build step, no framework added.

**The console makes zero external requests.** Not asserted by reading the code:
measured in a browser with the performance API, which reported an empty list.
There is also a guard test that walks `web/` and fails if anything loads a
resource from an outside host, and that guard carries a negative case so a guard
that cannot fail gets caught.

**Steps 1 and 2 of the sign-in path work from a browser.** I submitted an
address with no passkey and the page reached staging's `passkey-login-begin` for
real, got back well-formed options with an empty credential list, and rendered
the right message. So the browser-to-edge-function path, CORS included, is
proven. That was not on the plan's list of things this slice could establish
without you.

**The page renders as the mockup you approved** — accent resolving to exactly
`#2F6BFF` with white text, the tinted notice treatment you picked, no console
errors.

## 3. The one thing still unproven

**The ticket exchange — step 5.** When the server finishes verifying your
passkey it hands back a one-time ticket rather than a session, and the browser
has to redeem it. No browser has ever done that; only the iPhone app has.

It cannot be tested without a real authenticator, which means it cannot be
tested without you. Everything else in this tranche exists so that when it is
tested, it is tested on a page with nothing else that could be wrong.

The design's open risk stands: that ticket is a magic-link token normally
consumed within seconds of being emailed, and it may not survive a slow Face ID
prompt on a poor connection. **If test 4 below fails at that step, the page will
say so in as many words** — that message is the finding, not a bug to work
around, and the fallback is a design change rather than a patch.

## 4. Decisions I made while you were out

**D1 — SQL verified against staging in rolled-back transactions, not a local
stack.** Docker's daemon was down, and the Supabase CLI's reset path is known to
break on this repo's duplicate `0065` migration ordinal, so bringing a local
stack up unattended was a gamble with your machine's state. Staging-with-rollback
is the technique that proved 39 of 39 checks earlier today with zero residue, and
it tests the real deployed schema rather than a rebuilt approximation. *Tradeoff:*
one transaction means the clock is frozen — irrelevant here, since nothing in
this test asserts on time.

**D2 — The external-request guard checks resources the page LOADS, not every URL
in the text.** My first version flagged a TestFlight link in `web/join/` that a
user clicks, and a GitHub OAuth call in `web/api/` that runs on a server. Neither
is a request the page makes. The guard now looks at `src`, stylesheet `href`,
`@import`, `fetch` and `import` — the positions that actually cause a fetch —
and skips `web/api/` as server-side. *If you disagree,* the alternative is
banning outbound links from `web/` entirely, which would mean removing the
TestFlight link.

**D3 — Seats are minted through the real RPC in the test, not inserted by hand.**
My plan's fixture inserted licence rows directly and was wrong twice: `licence_kind`
has no `organisation_seat` label (it is `free_personal` / `paid`), and a paid
licence must carry a subscription. Rather than hand-build a valid row I call
`sync_organisation_subscription` and `assign_licence`, which is both correct by
construction and more faithful to how seats really appear.

**D4 — The test file has no ordinal.** Test files are named for the migration
that introduced the feature. This change needs no migration, so there is no
ordinal to match; it is `_list_my_organisations.test.sql`, following the existing
`_stream_blob_deliverable_to_recipient_principal.test.sql` precedent.

**D5 — The publishable key is in the client source.** That is what a publishable
key is for: it identifies the project and carries no authority. Every
Organisation table is deny-all with zero policies and every read is an enumerated
`SECURITY DEFINER` function, so the key opens nothing on its own. Flagging it
because a key in a public repo deserves to be a conscious choice rather than an
oversight.

**D6 — The console points at staging, as designed.** The URL and key in
`main.js` are the staging project. Pointing it at production is a later, separate
change and should not happen by accident.

## 5. Deviations from the plan, and why

**`node --test tests/console/` does not work; `node --test tests/console/*.test.mjs`
does.** Passing the bare directory made Node try to load it as a CommonJS module.
Use the glob.

**ES modules are blocked over `file://`.** The page cannot be opened as a local
file — the browser refuses the module graph on CORS grounds. It must be served
over HTTP. This is worth knowing before anyone tries to "just open it" and
concludes the console is broken.

**The vendored bundle does not export under Node.** It is a top-level
`var supabase = ...`, which becomes `window.supabase` in a browser but stays
module-local under Node's CommonJS wrapper. My first verification attempt
concluded the bundle was broken; it was my check that was wrong. The test now
evaluates it the way a browser does, and `PROVENANCE.md` records this so the next
person does not lose the same twenty minutes.

## 6. To deploy, when you say so

The Vercel project is **already linked** (`myclick-web`, under
`carlheinmosterts-projects`), and the link state is git-ignored so it cannot leak
into the repo. The CLI is authenticated as you.

```bash
cd /Users/chm/dev/myclick-org-portal/web && vercel --prod
```

Then, before anything else, the canary:

```bash
curl -sSI https://myclick.camera/.well-known/apple-app-site-association | grep -i '^content-type'
```

It must say `application/json`. **If it says anything else, stop.** iOS refuses
to create or use passkeys at all when that file is served wrong, which would
break sign-in on the phone as well as in the console.

I did not deploy. Verification needs your device, so deploying early would only
have put an untested page on the domain your passkeys depend on with nothing
gained.

## 7. The test plan

Seven tests. Run them at `https://myclick.camera/console/` after the deploy.
**Test 4 is the one this whole tranche exists for.**

| # | What to do | PASS | FAIL means |
|---|---|---|---|
| 1 | Open `myclick.camera/console/` | Tinted "under construction" bar across the top, an email field, a blue Continue button. No Organisation data visible anywhere. | Anything about an Organisation is on screen before sign-in |
| 2 | Type an address that has no passkey, press Continue | "No passkey is registered for this device." Nothing tells you whether that account exists. | It reveals whether the account exists, or shows a different error |
| 3 | Type your real staging address, press Continue | The button greys out and reads "Waiting for your device", and Face ID prompts. | No prompt appears |
| 4 | Complete Face ID | **The Organisation page appears with its real name.** | **"Your device was verified, but we could not finish signing you in" — this is the finding. Send me the exact words.** |
| 5 | Read the seats table and the Flow gauge | Seats match staging; the gauge leads with GB remaining, not a percentage. Seat holders show as long ids — expected, and ugly on purpose. | Numbers disagree with staging, or a region is blank rather than saying it failed |
| 6 | Refresh the page | Still signed in. **No second Face ID prompt.** | It asks for Face ID again, or dumps you back to sign-in |
| 7 | Press Sign out, then refresh | Back to the sign-in screen, and the refresh does not restore the session. | The session survives sign-out |

Two extras if you have a second device to hand:

| # | What to do | PASS |
|---|---|---|
| 8 | Sign in on a desktop browser while your passkey lives on the phone | A QR code appears; scanning it completes sign-in. This is standard passkey behaviour, not something the console controls — the test is whether it is tolerable, not whether it works |
| 9 | Open the console in light mode | Everything readable; the blue button still carries white text |

Note on test 5: you will see **one** Organisation only if staging has one for
your account. Staging currently holds **zero** Organisations — the smoke test
rolled its data back. So on a first run you should expect *"You are not a member
of any Organisation"*, which is itself a correct result and proves the read
worked. Tell me and I will create one for your account so tests 5 and 6 have
something to show.

## 8. What is still owed

- **The production deploy** — one command, yours to authorise.
- **Tests 1 to 9** — yours to run.
- **The `main` splash is still the old one.** Merging the splash branch to
  staging closed half the revert trap; `main` still holds a third, older variant,
  so the next staging-to-production promotion will carry it forward. Still your
  call, still unmade.
- **Tranche B — email infrastructure**, which unblocks both web bootstrap and
  the parent notices slice 1 already enqueues and nothing delivers.
- **The member-email read**, which needs legal sign-off before the People screen
  can be built.

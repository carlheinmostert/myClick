# Two-phone cloud test plan — every cross-account behaviour (2026-07-18)

## Table of contents

- [How to use this plan](#how-to-use-this-plan)
- [Test record](#test-record)
- [Before you start — the rig](#before-you-start--the-rig)
- [How the cloud actually behaves](#how-the-cloud-actually-behaves)
- [Known limitations you will see](#known-limitations-you-will-see)
- [Tier 1 — repeatable tests](#tier-1--repeatable-tests)
  - [A. Signing in and finding your account id](#a-signing-in-and-finding-your-account-id)
  - [B. Creating a Click](#b-creating-a-click)
  - [C. Invites and joining](#c-invites-and-joining)
  - [D. Admitting a member](#d-admitting-a-member)
  - [E. The photographer handshake](#e-the-photographer-handshake)
  - [F. Opting a child in, and the other phone recognising that face](#f-opting-a-child-in-and-the-other-phone-recognising-that-face)
  - [G. The co-guardian flow](#g-the-co-guardian-flow)
  - [H. Turning streaming on](#h-turning-streaming-on)
  - [I. Receive scope and notification settings](#i-receive-scope-and-notification-settings)
  - [J. Publishing and receiving a photo](#j-publishing-and-receiving-a-photo)
  - [K. Video and Live Photo](#k-video-and-live-photo)
  - [L. Push, the notification extension, and the Live Activity](#l-push-the-notification-extension-and-the-live-activity)
  - [M. The provenance stamp](#m-the-provenance-stamp)
  - [N. Premises and geofence scoping](#n-premises-and-geofence-scoping)
  - [O. Fail-closed and honest-failure cases](#o-fail-closed-and-honest-failure-cases)
  - [P. Leaving a Click](#p-leaving-a-click)
- [What two phones cannot test](#what-two-phones-cannot-test)
- [Gaps found — the model exists, the button does not](#gaps-found--the-model-exists-the-button-does-not)
- [Tier 2 — irreversible tests](#tier-2--irreversible-tests)
  - [Recommended order](#recommended-order)
  - [The irreversible tests](#the-irreversible-tests)
- [Rig health check](#rig-health-check)

---

## How to use this plan

This is the sit-down-with-two-phones plan. It covers every behaviour where the **server sits between two accounts** — invites, admission, roles, rosters, publishing, receiving, notifications. Anything that happens entirely on one phone (the camera, the Light Table, obscuring) is out of scope here; other test scripts cover that.

The plan is in **two tiers, and the boundary matters**:

- **Tier 1 is repeatable.** Every test in it can be run today, tomorrow, and the day after, on the same rig, without consequence. Run these as often as you like. This is the bulk of the plan.
- **Tier 2 is irreversible.** Each test there destroys something — a photo that can never be decrypted again, a membership that costs a rebuild, a person purged from the server. Each one states what it costs and how to rebuild afterwards. You choose when to run them, and they live in their own fenced section at the end.

Every test has an id (`C-03`, `J-07`) so you can report results as a list of ids and verdicts. Each test gives you: what it proves, which phone acts and which watches, what state you need first, the steps in plain language with the real on-screen labels in quotes, what PASS looks like, and how long to wait before you call it a failure.

Read [How the cloud actually behaves](#how-the-cloud-actually-behaves) before you start. Half the "bugs" you might file are that section.

---

## Test record

Fill this in before testing:

- Tester:
- Date/time:
- Branch:
- Git SHA (`git rev-parse HEAD`):
- Build number shown in-app:
- Phone A model / iOS version:
- Phone B model / iOS version:
- Phone A account email:
- Phone B account email:
- Phone A account id (Settings, "Account" screen):
- Phone B account id (Settings, "Account" screen):
- Test Click name:
- Result / notes:

---

## Before you start — the rig

You need two iPhones, two separate accounts, and a **development build** on both. The Stream itself ships in Release, but a handful of surfaces this plan uses — the diagnostics, the provenance report, the notification-extension failure reasons — exist only in a dev build. Run the whole plan on the dev build so the diagnostic tests are available.

### The two phones

| | Phone A | Phone B |
|---|---|---|
| Account | the account that owns the children | the second, empty account |
| Device | iPhone 17 Pro (or your primary) | iPhone 12 mini (or your secondary) |
| People enrolled | four children, all of them guarded by A | none |
| Role in the test Click | admin **and** photographer | member and photographer, **not** admin |
| Stream entitlement | trial | trial |

Phone A is the parent with the family. Phone B is the other parent who joined. That asymmetry is deliberate and several tests depend on it.

### The three Clicks you want on the rig

1. **The test Click** — a peer-cohort Click ("Peer cohort" is the wording in the app). Streaming on. Four people on the roster. **No premises.** A is admin and photographer. B is an approved photographer but not an admin. B's receive scope is "Everything". This is where most of Tier 1 runs.
2. **A revocation fixture** — a second Click that B was removed from. Leave it alone; it is the ready-made "what a removed member sees" fixture, and it is the only Click carrying a premises polygon, so the premises tests use it too.
3. **A negative control** — a third peer Click where B is an active member but has **never** been granted photographer rights. Several tests need a member who is deliberately not a photographer.

Write preconditions by **role and state**, not by Click name — if you rebuild the rig, the ids change but the shapes should not.

### One thing to know about phone B before you start

**Phone B has a group-key escrow only for its own family Click.** Clicks that B did not create and does not administer have no escrow on B's side. This is the single most important fact in the rig, because it determines what survives a wipe and what does not. It is why `T2-06` costs what it costs.

### Turning on the Developer section

Several tests need diagnostics that live in a hidden menu.

1. Open **Settings** in the app.
2. Find the **"Build"** row — it shows the build number and the environment, e.g. `1568 · staging`.
3. **Triple-tap it.** A **"Developer"** section appears below, with the footer "Internal builds only. Triple-tap the Build row to reveal the tools."
4. It **re-collapses every time you reopen Settings.** If a test says "open the Developer section", triple-tap "Build" again. This is not a bug.

Diagnostics you will need from that section: **"Warm NSE cache now"**, **"Export roster (JSON)"** and **"Import roster (JSON)"**, **"Accounts (dev)"**, **"myClick Streaming (live)"**, and **"Provenance report (dev)"**.

**Account id is somewhere else.** It is not in the Developer section. Open **Settings**, tap the first row — labelled **"Account"** when you are signed in — and the **"Account id"** row is on that screen, under the email. Write both phones' ids down; the co-guardian screens show nothing but id stubs.

---

## How the cloud actually behaves

Read this once. It will save you from filing designed behaviour as a defect.

**Nothing updates while you watch it.** There is no live-updating socket anywhere in the app — no Realtime subscription, nothing pushed into an open screen. Every cross-account change arrives one of two ways: an **Apple push notification**, or because the receiving phone **re-read the server** when it came to the foreground or when you refreshed by hand. A screen sitting idle on your desk will sit there stale forever. **No test in this plan may be judged by staring at an unattended screen.**

**Pushes are drained on a schedule, not sent the instant you tap.** Publishing enqueues a notification; a scheduled job sends it. **Budget up to about a minute** for every cross-account notification. If a test says "wait up to a minute", it means it. If nothing has arrived after two minutes, that is a genuine failure worth recording.

**There is no pull-to-refresh in the Clicks screens.** Dragging down the "My Clicks" list does nothing. Your three reliable refreshes are:

1. the **refresh icon** (the circular arrow) in the top bar of "My Clicks";
2. **backing out of a subscreen and going back in**;
3. **backgrounding the app and foregrounding it again**.

Use these deliberately. When a test says "refresh", pick one and note which.

**Admin actions are gated on a fresh snapshot.** If you try to admit a member or approve a photographer request against a stale view, the app refuses with:

> Connect and refresh your Clicks before you *(admit a member / approve a photographer request)*. Admin changes need a recent sync.

That is a **guard, not a bug** — it stops an admin acting on a picture of the Click that has since changed. If you see it, tap the refresh icon and try again. Note that **declining and rejecting are not gated**; only the approving actions are.

**Names lag by one app launch across accounts.** Right after you admit somebody, the admin phone will legitimately show a placeholder like `Member 7QF2ABCD` instead of their name. The real name lands after the *other* phone next comes to the foreground and publishes its sealed display name. Give it one launch of the other phone before you call it a naming bug.

**Co-guardian request rows show no names at all** — only a short id stub. That is by design (the request is evaluated before there is a trusted name to show). This is why you were asked to write down **both account ids** from the Developer section: on that screen, the id stub is the only thing identifying the other party.

**Some surfaces are dev-build-only.** The Stream, publishing and receiving all ship in Release. What does *not* is the dev tooling: the "myClick Streaming (live)" rig entry, the provenance report, the streaming diagnostic toggles, the ViewTime reset, and — importantly for `L-03` — the bracketed failure reason the notification extension appends to a fallback banner. Run this plan on the dev build or several diagnostics simply will not be there.

---

## Known limitations you will see

These are the app's own words, and they are honest, not defects. Do not file them.

From the "Danger zone" at the bottom of a Click:

> Revocation is forward-only — we can't reach into photos that are already in someone's library.

From the leave confirmation:

> You'll stop sharing and seeing this Click's roster. Photos already taken stay where they are — leaving can't reach into anyone's library.

From the invite revoke confirmation:

> The link stops working, so no one new can join with it. It doesn't remove anyone who already joined.

From the photographer disclosure, before you request the role:

> When you're a photographer here, your account email is written into every photo you take — a quiet record of who took it. The people in your photos are never named; only you are. You can stop being a photographer whenever you like.

That last sentence is **currently a promise the app does not keep** — there is no control to stop being a photographer. As of today it is specified and owed rather than merely missing, so it is a build task, not an open question. It is listed under [Gaps found](#gaps-found--the-model-exists-the-button-does-not). Do not raise it as a test failure against the flows below.

One more piece of stale copy you may hit: the Clicks list can show "Couldn't refresh your Clicks. Pull to try again." in the hub footer, where there is no pull-to-refresh. Known copy bug.

---

## Tier 1 — repeatable tests

Everything from here to the end of section P can be run any day, in any order within a section, without consequence. Nothing here destroys a photo, a key, a person, or a membership.

Conventions used below: **A** is phone A, **B** is phone B. "Acts" is the phone you touch; "observes" is the phone you watch. Where a control has a real on-screen label it is given in quotes exactly as it appears.

### A. Signing in and finding your account id

#### A-01 — Both phones are signed in as different accounts

**Proves** the rig is actually two accounts, not one account twice — the mistake that silently invalidates every other test.

**Acts:** both. **Observes:** both.

**Preconditions:** the Debug build installed on both phones.

1. On A, open **Settings** in the app and tap the first row, **"Account"**. Confirm the email shown is A's account.
2. On the same screen, find **"Account id"** and write the value down in the Test record.
3. Repeat steps 1-2 on B.

**PASS:** two different emails, and two different account ids. If the ids match, you are signed into the same account on both phones and nothing else in this plan is meaningful.

**If nothing happens:** the Developer section re-collapses each time Settings is opened. Triple-tap "Build" again, and make sure you are tapping the row itself.

#### A-02 — Each phone sees its own world

**Proves** the server scopes reads to the calling account.

**Acts:** both. **Observes:** both.

1. On A, open **"My Clicks"**.
2. Note the pinned family row (it reads **"My Family"**) and the count of enrolled people beside it.
3. On B, open **"My Clicks"** and look at the same family row.

**PASS:** A's family shows its four enrolled people. B's family shows none — B owns no people. The two lists differ.

**If nothing happens:** tap the refresh icon (the circular arrow) in the top bar of "My Clicks". Remember there is no pull-to-refresh.

---

### B. Creating a Click

#### B-01 — Creating a Click mints it immediately with a starter name

**Proves** the no-blank-forms rule, and that a Click is created server-side on the spot.

**Acts:** A. **Observes:** A.

1. On A, open **"My Clicks"**.
2. Tap **"Add a Click"**.
3. On the **"New Click"** screen, under **"What kind of Click?"**, tap **"Peer cohort"**.

**PASS:** you land straight on the new Click's detail screen. It already has a name — **"New Click"** — the name is in the app bar with the keyboard up and the text selected, and there is no Save button. Type a name; it persists without you confirming anything.

**Note:** there are only two options on that screen, **"Organization"** and **"Peer cohort"**. There is deliberately no Family option — your family Click is minted for you.

#### B-02 — A newly created Click appears on the other phone only after admission

**Proves** Clicks are private to their members; B cannot see a Click it has not joined.

**Acts:** A. **Observes:** B.

1. Do B-01 on A to create a fresh Click.
2. On B, open **"My Clicks"** and tap the refresh icon.

**PASS:** B's list does not contain the new Click, under any heading.

**If nothing happens:** that *is* the pass. The failure would be B seeing the Click.

---

### C. Invites and joining

Run every test in this section **before** any Tier 2 removal test. Removing a member rotates the Click's key, and rotation **revokes every live invite** for that Click. If you do the removal first, your invite links go dead and you will chase a phantom bug.

#### C-01 — An admin can mint an invite

**Proves** the invite path exists and produces a real link.

**Acts:** A. **Observes:** A.

**Preconditions:** A is an admin of the Click.

1. On A, open **"My Clicks"** and tap into the test Click.
2. Open the **"Members"** row.
3. Tap **"Create an Invite"**.

**PASS:** an invite appears with a **"Share invite"** action beside it. The footer explains the scope honestly: "Anyone with the link can join this Click as a member. It doesn't bring their people in..."

#### C-02 — Any member can share an invite, not just an admin

**Proves** the share rail on the hub row is open to ordinary members.

**Acts:** B. **Observes:** B.

**Preconditions:** B is an active member of the test Click (not an admin).

1. On B, open **"My Clicks"**.
2. On the test Click's row, tap the **share** icon (the square-with-arrow on the row).

**PASS:** an invite is minted and the share sheet opens with a message reading "You're invited to join *(Click name)* on myClick." and a link. B never needed admin rights.

#### C-03 — The invite link opens the app, not the website

**Proves** the universal link is live end to end: the domain serves the association file, the build carries the entitlement, and iOS routes the tap into the app.

**Acts:** A sends, B opens. **Observes:** B.

**Preconditions:** B has the app installed and is signed in. B is **not** already a member of the Click being shared.

1. On A, mint an invite for a Click B is not in (use the Click from B-01), and share it to B — Messages is easiest.
2. On B, tap the link in Messages.

**PASS:** the myClick app opens directly onto a **"Join a Click"** sheet. Safari does not open. The sheet names the Click and the inviter: "You've been invited to join *(Click)*, invited by *(inviter)*."

**If nothing happens:** if Safari opens instead of the app, tap and hold the link and choose to open in myClick — then record it as a failure, because the direct tap is the behaviour under test. Do not judge this test from a link you pasted into the address bar; universal links do not fire from a typed URL.

#### C-04 — Joining sends a request; it does not make you a member

**Proves** the honest join copy, and that admission is a separate act by an admin.

**Acts:** B. **Observes:** B, then A.

1. Continue from C-03 with the "Join a Click" sheet open on B.
2. Read the body copy, then tap **"Ask to join"**.

**PASS on B:** the sheet turns into "You've asked to join." with the explanation that an admin will let you in, and a **"Done"** button. B is explicitly *not* in yet.

**PASS on A:** open **"My Clicks"** on A, tap the refresh icon, open the Click, open **"Members"**. Under **"Waiting to be let in"** there is a row for B reading **"Asked to join"**. Because B has not foregrounded since, that row may legitimately show `New member · <id stub>` rather than B's name.

**How long to wait:** A will not learn about this on its own. Refresh on A. Give the request up to a minute to be visible after B taps.

#### C-05 — A revoked invite is refused honestly

**Proves** invite revocation works and the recipient gets an honest message, not a crash.

**Acts:** A revokes, B opens. **Observes:** B.

1. On A, mint a fresh invite (C-01) and share it to B, but **do not open it yet**.
2. On A, in the same Members screen, tap **"Revoke this invite"**, then tap **"Tap again to revoke"** to confirm.
3. On B, now tap the link.

**PASS:** B sees **"This invite is no longer valid."** with the explanation that it may have expired or been revoked, and a **"Close"** button. No crash, no silent nothing.

#### C-06 — A pending Click shows as waiting, and stays closed

**Proves** a pending member holds no key and cannot see inside.

**Acts:** B. **Observes:** B.

**Preconditions:** B has asked to join a Click (C-04) and A has **not** admitted yet.

1. On B, open **"My Clicks"** and tap the refresh icon.
2. Find the **"Waiting to join"** section.

**PASS:** the Click sits under "Waiting to join", shows a generic kind title such as "Peer Click" rather than the real name, and the row is not openable. The footer reads "You've asked to join the waiting ones. We'll open them once an admin lets you in." The real name is withheld because B holds no group key yet — that is the crypto working, not a display bug.

---

### D. Admitting a member

#### D-01 — Admission hands over the key and the name appears

**Proves** the central cross-account act: an admin's device distributes the group key, and only then can the joiner decrypt the Click's name and roster.

**Acts:** A. **Observes:** B.

**Preconditions:** B is pending on a Click A administers (C-04).

1. On A, open **"My Clicks"** and tap the refresh icon **first** (see the freshness gate note below).
2. Open the Click, open **"Members"**.
3. On B's row under **"Waiting to be let in"**, tap **"Approve"**.
4. On B, background the app and foreground it again, then open **"My Clicks"** and tap the refresh icon.

**PASS on A:** the row leaves the waiting section and becomes an ordinary member row.

**PASS on B:** the Click moves out of "Waiting to join" and into the main list, **showing its real decrypted name**. That name appearing is the proof the key arrived — a member without the key would show an id stub.

**If nothing happens:** if A refuses with "Connect and refresh your Clicks before you admit a member...", that is the freshness gate. Tap the refresh icon and tap "Approve" again. On B, the change will never arrive by itself — you must foreground or refresh. Allow up to a minute.

#### D-02 — Admission does not make the new member a photographer

**Proves** ADR-0025: admission grants membership only, in every category.

**Acts:** A. **Observes:** B.

**Preconditions:** B has just been admitted (D-01) and has not requested the photographer role.

1. On A, in the Click's **"Members"** list, look at B's row.
2. On B, open the same Click's **"Members"** list and look at B's own row.

**PASS:** B carries the tag **"Member"**, not "Photographer". Nowhere did B get asked to accept anything, and nowhere was B silently made a photographer. On B's own row there is a **"Request to be a photographer"** button, which is the only route to the role.

**Note:** the third Click on your rig — the one where B is a member but never a photographer — exists to keep a permanent example of this state without re-running D-01.

#### D-03 — Declining is not freshness-gated

**Proves** the guard is scoped to the actions that need a fresh picture, and does not block a rejection.

**Acts:** A. **Observes:** A.

**Preconditions:** a pending member request you are happy to throw away (make one from a spare Click).

1. On A, open the Click's **"Members"** screen without refreshing first.
2. On the waiting row, tap **"Reject"**.

**PASS:** the rejection goes through without the "Connect and refresh your Clicks..." message. Only "Approve" is gated.

---

### E. The photographer handshake

The role is **member-requests, admin-approves**. There is no path where an admin proposes and the member accepts — that direction exists in the data model as a future billing flow and has no screen.

#### E-01 — The member requests, and is told what it costs them

**Proves** the affirmative-consent act, and that the email disclosure is shown *before* the request is sent.

**Acts:** B. **Observes:** B.

**Preconditions:** B is an active member of a Click and is not a photographer there.

1. On B, open **"My Clicks"**, open the Click, open **"Members"**.
2. On B's own row, tap **"Request to be a photographer"**.

**PASS:** a dialog appears titled **"Your email goes on your photos"** before anything is sent, explaining that B's account email is written into every photo B takes and that the people in the photos are never named. It has a confirm button also reading "Request to be a photographer" and a "Cancel".

3. Tap **"Request to be a photographer"** to confirm.

**PASS:** B's row now reads **"Asked to be a photographer — waiting for an admin"**. B is not a photographer yet.

#### E-02 — The admin sees the request and can approve it

**Proves** the admin half of the handshake and the badge that surfaces it.

**Acts:** A. **Observes:** A, then B.

**Preconditions:** E-01 done.

1. On A, open **"My Clicks"** and tap the refresh icon.
2. Note the count badge on the Click's row, then open the Click and look at the **"Members"** row — it carries an attention badge too.
3. Open **"Members"**. Under **"Wants to be a photographer"** there is a row for B reading **"Wants to take photos here"**.
4. Tap **"Approve"**.

**PASS on A:** the request leaves the queue and B's row gains the **"Photographer"** tag. The badge count drops.

**PASS on B:** foreground B, refresh, and B's own row shows **"Photographer"**.

**If nothing happens:** if A refuses with "Connect and refresh your Clicks before you approve a photographer request...", refresh and retry. Allow up to a minute for B to reflect the change after foregrounding.

#### E-03 — An admin can decline a photographer request

**Proves** the request is a declinable state, not a demand.

**Acts:** B requests, A declines. **Observes:** both.

1. On B, request the photographer role on the third (negative-control) Click as in E-01.
2. On A, refresh, open that Click's **"Members"**, and under "Wants to be a photographer" tap **"Decline"**.
3. On B, foreground and refresh.

**PASS:** the request clears on A. B is not a photographer, and B's row offers "Request to be a photographer" again. Nothing about B's membership changed.

#### E-04 — A non-photographer member cannot publish under that Click

**Proves** the role actually gates capture and distribution, not just a label.

**Acts:** B. **Observes:** B.

**Preconditions:** B is an active member but **not** a photographer of the third Click (the negative control), and that Click has streaming on.

1. On B, take a photo and go to the Light Table.
2. Open the publish destinations.

**PASS:** the negative-control Click is not offered as a destination B can publish to. B holds membership without the photographer role, and the role is what puts a Click into B's capture and distribution world.

---

### F. Opting a child in, and the other phone recognising that face

This is the heart of the product. Everything before it is plumbing; this is the bit where A's child becomes recognisable to B's camera, and nothing about that child ever reaches the server in the clear.

#### F-01 — Opting a child into a shared Click, with informed consent

**Proves** the consent gate is real — you cannot opt a child in by flicking a switch.

**Acts:** A. **Observes:** A.

**Preconditions:** A has enrolled children; the test Click exists and A is a member of it.

1. On A, open **"My Clicks"**, open the test Click, and open the **"Recognised people"** row.
2. Under **"Your People"**, tap one of A's children. The screen title is the child's name.
3. Read the first card, titled **"Recognise *(name)* in *(Click)*"**.

**PASS:** the toggle labelled **"Opt-In"** is not usable yet. Above it is a checklist headed **"Confirm these to enable"** with four statements you must tick:

- "*(name)*'s face becomes recognisable to everyone in *(Click)*."
- "Only this Click's members can recognise them — the server never sees their face."
- "You can switch this back off later, but it's forward-only."
- "You stay *(name)*'s steward — this doesn't hand them over."

4. Tick all four. The hint reads "flip the switch below to switch *(name)* on."
5. Turn **"Opt-In"** on.

**PASS:** the child is opted in. You had to affirm four specific things first — that is the gate working.

#### F-02 — The other phone's camera recognises that child

**Proves** the whole cross-account thesis: A's child, enrolled only on A's phone, is recognised by B's camera because B holds the Click's group key and can decrypt the roster.

**Acts:** A opts in, B shoots. **Observes:** B.

**Preconditions:** F-01 done. B is an approved photographer of the test Click.

1. On B, foreground the app and open **"My Clicks"**, tap the refresh icon.
2. Open the test Click and open **"Recognised people"**. Confirm A's child now appears on the roster B can see.
3. On B, open the camera and take a photo of that child — the real child, or a clear printed photo of them.

**PASS:** on B's Light Table, that face is **kept clear**, not obscured. Any other face in the frame is obscured. The trust chip should read some number of members kept and some number blurred.

**How long to wait:** B learns about the opt-in only on a refresh or a foreground. Give it up to a minute and refresh explicitly. If the roster has not updated, B's camera will correctly obscure the child — that is fail-closed working, not a recognition bug. Refresh and shoot again before recording a failure.

**If the face is obscured after a confirmed roster refresh:** that is a real recognition failure. Note the lighting, the angle, and whether the child is facing the camera, and record it.

#### F-03 — The distribution switch is separate from the recognition switch

**Proves** two distinct consents: being recognised is not the same as being shown to everyone in the streamed copies.

**Acts:** A. **Observes:** A.

**Preconditions:** F-01 done — the child is opted in for recognition.

1. On A, on the same child's screen, look at the second card: **"Appear in the group's streamed photos"**.

**PASS:** it is a separate toggle, labelled **"Opt-in"**, with its own four-statement checklist:

- "*(name)*'s clear photos reach everyone in *(Click)* for the retention window."
- "It's end-to-end encrypted — the relay that carries the photos never sees a face."
- "Switching this off is forward-only — it can't pull back copies already streamed out."
- "You stay *(name)*'s steward, and this never touches your own saved photos."

If the recognition switch is off, this card reads **"Turn on 'Recognise *(name)*' first."** and is unavailable. The footer states the limit plainly: "Sharing (streaming) only affects new streamed photos — it can't reach copies already streamed out."

#### F-04 — Distribution off means the child is blurred in the streamed copy only

**Proves** the per-Click distribution consent — the photographer keeps their own clear copy, everyone else gets the blurred one.

**Acts:** A. **Observes:** B.

**Preconditions:** the child is opted in for recognition (F-01) but the streaming switch (F-03) is **off**.

1. On A, take a photo of that child and publish it to the test Click (see `J-01`).
2. On A, look at your own copy on the Light Table.
3. On B, wait up to a minute, foreground, open the Stream, refresh, and open the photo.

**PASS:** A's own copy has the child clear. **B's received copy has the child obscured.** Same photo, two renders, decided by that one switch.

4. Turn the streaming switch **on** for that child (F-03), then publish a **new** photo.

**PASS:** the new photo reaches B with the child clear. The **earlier** photo is unchanged in B's feed — forward-only, exactly as the copy warned.

#### F-05 — Opting out is forward-only, and says so

**Proves** the honest limit at the moment it applies.

**Acts:** A. **Observes:** A, then B.

1. On A, on the child's screen, turn **"Opt-In"** off.

**PASS:** an inline confirmation appears reading "They'll be blurred like a stranger in *(Click)* from now on. It doesn't reach photos already taken, and it leaves your other Clicks alone." with **"Stop recognising *(name)*"** and **"Keep recognising"**.

2. Tap **"Keep recognising"** to back out — for Tier 1 you only need to *see* the gate, not fire it.

**PASS:** nothing changed. Actually opting the child out is a Tier 2 test, `T2-02`, because rebuilding costs a re-wrap.

---

### G. The co-guardian flow

**Read this before you plan the session.** The co-guardian *request* can be raised from the shipping app, but the **accept-or-decline inbox cannot**. That inbox lives on a screen production replaced with the "My Clicks" hub, and the hub does not mount it. On a normal build, phone B will never see the request. To exercise the accepting half you must launch with the browse rig.

That is a genuine gap, not a mistake in this plan — it is in [Gaps found](#gaps-found--the-model-exists-the-button-does-not).

#### G-01 — Duplicate-child detection offers the co-guardian path

**Proves** the app notices when two accounts are trying to bring in the same child, and offers to share one record instead of making a second.

**Acts:** B. **Observes:** B.

**Preconditions:** A has opted a child into the test Click (F-01). B has enrolled a person who is *the same child*.

1. On B, open the test Click, open **"Recognised people"**, and try to opt B's copy of that child in.

**PASS:** a dialog appears titled **"*(name)* looks already enrolled in *(Click)*"**, explaining "Someone else in *(Click)* seems to have already brought this child in. Join their record as a co-guardian to keep a single record, or say it's a different child to add a new one." The buttons are **"Join as co-guardian"**, **"This is a different child"**, and **"Cancel"**.

2. Tap **"Join as co-guardian"**.

**PASS:** the request is sent. Nothing has changed yet — B is not a co-guardian until A accepts.

**If it fails:** "Couldn't send the co-guardian request right now. Nothing changed — try again in a moment."

#### G-02 — The request row shows id stubs, not names

**Proves** the deliberate design: the request is evaluated before there is a trusted name to display.

**Acts:** B requests, A observes. **Observes:** A.

**Preconditions:** G-01 done. **A must be launched with the browse rig** for the inbox to exist.

1. Launch A with the `-ClicksBrowseRig` argument so the Clicks browse screen is available.
2. Find the **"Co-guardian requests"** section.

**PASS:** there is a row reading **"Someone wants to co-guardian your child"**, with a second line reading **"From *(8-character id stub)* · child *(8-character id stub)*"** in small monospaced text. **No names appear anywhere.** The footer explains: "Someone asked to co-guardian one of your children. Accepting shares that one record with them — no second copy is made. Only you can see this, and the server can't read any of it."

3. Compare the requester id stub against the account id you wrote down for B in `A-01`.

**PASS:** the stub matches the first eight characters of B's account id. **This is the only way to tell who is asking** — which is precisely why `A-01` asks you to record both ids.

#### G-03 — Accepting shares one record, not two

**Proves** co-guardianship is a shared single record.

**Acts:** A. **Observes:** A, then B.

**Preconditions:** G-02, on the rig.

1. On A, tap **"Accept"** on the request row.

**PASS:** the confirmation reads **"Done — they're a co-guardian now."** No second person record was created.

2. On B, foreground and refresh.

**PASS:** B now co-guards the child. There is one record, guarded by two accounts.

**If it fails:** the alert is titled "Couldn't update that".

#### G-04 — Declining changes nothing

**Acts:** A. **Observes:** A, then B.

1. Raise a fresh request (G-01) and on A tap **"Decline"**.

**PASS:** the row clears. B is not a co-guardian and B's own enrolment is untouched.

### H. Turning streaming on

#### H-01 — An admin turns streaming on, and is told what that means

**Proves** the admin-only streaming switch and its honest confirmation.

**Acts:** A. **Observes:** A.

**Preconditions:** A is admin of a non-family Click with streaming currently off.

1. On A, open the Click and find the **"Streaming"** card.
2. Turn on **"Stream this Click"**.

**PASS:** before anything changes, a dialog appears titled **"Turn on streaming for this Click?"** explaining that developed photos will reach members for the retention window, that it is end-to-end encrypted and "the relay never sees a face", and that you can turn it off any time. Buttons are **"Turn on streaming"** and **"Cancel"**.

3. Tap **"Turn on streaming"**.

**PASS:** the toggle stays on. A **"Retention"** row appears showing a number of days. The footer reads "End-to-end encrypted — the relay never sees a face. Retention is 7 to 90 days."

**If it fails:** you get **"Couldn't update streaming"** with "Couldn't turn streaming on right now. Try again in a moment." That is the fail-loud path — record it, do not retry silently.

#### H-02 — A non-admin cannot turn streaming on

**Proves** the switch is governance, not preference.

**Acts:** B. **Observes:** B.

**Preconditions:** B is a member but not an admin of the test Click.

1. On B, open the test Click and find the **"Streaming"** card.
2. Try to move **"Stream this Click"**.

**PASS:** the toggle is disabled for B. B can read the state and the footer but cannot change it.

#### H-03 — A family Click has no streaming at all

**Proves** the family-never-streams rule, and that it is enforced by absence rather than by an error you have to trip over.

**Acts:** A. **Observes:** A.

1. On A, open **"My Clicks"** and open the pinned **"My Family"** row.

**PASS:** there is **no "Streaming" card at all** — and no Members, Places, or Danger zone either. A family Click shows its name and a read-only "About". You cannot turn streaming on because there is nothing to turn.

**Note:** the server also refuses a family Click outright if a request ever reached it. There is no family-specific error message in the app, because the app gives you no way to ask. If you ever see "Couldn't turn streaming on right now" against a family Click, that means something reached the server that should not have — file it.

#### H-04 — A family Click is never a publish destination

**Proves** the same rule on the distribution side.

**Acts:** A. **Observes:** A.

1. On A, take a photo and go to the Light Table.
2. Look at the **"STREAMS"** band at the bottom.

**PASS:** your family Click is not among the bands. It is filtered out silently — there is no greyed-out row and no explanation, it is simply absent. **"My Photos"** is always there, and every streaming-enabled non-family Click is there.

**If the rack is empty** you will see **"No Click to publish into"**, which means no non-family Click has streaming on.

---

### I. Receive scope and notification settings

#### I-01 — Setting receive scope to Everything

**Proves** the member-side control over what reaches them.

**Acts:** B. **Observes:** B.

1. On B, open the test Click and find the **"Receive"** card.
2. The picker has three options: **"Off"**, **"My family"**, **"Everything"**.
3. Select **"Everything"**.

**PASS:** the selection sticks. This is the baseline state the publish tests assume.

**If it fails:** you get **"Couldn't change that"** with "Couldn't change that right now. Try again in a moment." and the picker snaps back.

#### I-02 — Receive Off delivers nothing

**Proves** the first clause of the delivery gate.

**Acts:** B sets, A publishes. **Observes:** B.

1. On B, set **"Receive"** to **"Off"**.
2. On A, publish a photo to the test Click (see `J-01` for how).
3. Wait up to a minute. On B, foreground the app and open the Stream, then refresh.

**PASS:** nothing arrives. No banner, no photo, no waiting count.

4. On B, set **"Receive"** back to **"Everything"** and refresh.

**PASS:** the photo published in step 2 now appears. It was never lost — the gate was refusing to deliver it, not deleting it.

#### I-03 — Receive "My family" delivers nothing to a member who guards nobody

**Proves** what "My family" actually means, and stops you misreading an empty feed as a broken publish.

**Acts:** B sets, A publishes. **Observes:** B.

**Preconditions:** B owns and guards **no people** — the rig baseline.

1. On B, set **"Receive"** to **"My family"**.
2. On A, publish a photo of one of A's children to the test Click.
3. Wait up to a minute, foreground B, open the Stream, refresh.

**PASS:** **nothing arrives, and that is correct.** "My family" delivers a photo only when someone *you guard* is a subject of it. B guards nobody, so the honest answer is zero photos. This is the sharpest illustration in the plan of why the rig has B set to "Everything".

4. Set B back to **"Everything"** and refresh. The photo appears.

**Note:** to see "My family" deliver something *positively*, you need a third account that guards a child in the photo. See [What two phones cannot test](#what-two-phones-cannot-test).

#### I-04 — Notifications depend on receive being on

**Proves** the settings are correctly chained and honest about why they are unavailable.

**Acts:** B. **Observes:** B.

1. On B, open the test Click and find the **"Notifications"** card.
2. Set **"Receive"** to **"Off"** and look at the Notifications card again.

**PASS:** the Notifications section is disabled, with the helper text **"Turn receive on first."** If the Click's streaming were off you would instead see **"Streaming is off."**

3. Set Receive back to **"Everything"**. The **"Notifications"** toggle becomes usable.

---

### J. Publishing and receiving a photo

Publishing is not a button. In the Light Table you **arm a destination and flick the photo down into it**. The band header says so: "Live Clicks rise · flick photo down to publish".

#### J-01 — Publish a still, and B receives it

**Proves** the whole cross-account pipeline: seal on A's device, blind relay, five-clause delivery gate, decrypt on B's device.

**Acts:** A. **Observes:** B.

**Preconditions:** the test Click has streaming on; A is a photographer there; B is an active member with receive scope **"Everything"**.

1. On A, take a photo of one of the enrolled children and let it land on the Light Table.
2. Look at the **"STREAMS"** band. Find the test Click's chip.
3. Tap the **"LIVE"** half of the chip to arm it. It should read as armed.
4. **Flick the photo downward** into the band.

**PASS on A:** a flash banner reads **"Published → *(Click name)*"**, and on the very first publish to that Click it also tells you how many members it went to: "· goes to the *n* subscribing members of *(Click name)*".

5. On B, wait up to a minute, then foreground the app and open the Stream. Refresh if needed.

**PASS on B:** the photo appears in the feed and **decrypts to a viewable image**. A tile that stays on **"Encrypted"** or turns to **"Couldn't decrypt"** with a **"Retry"** is a real failure — record which.

**If nothing happens:** give it the full minute; pushes are drained on a schedule. Then foreground B and refresh. If the feed is empty, check B's receive scope before anything else — see `I-03`.

#### J-02 — Nothing armed means nothing published

**Proves** publishing is a deliberate act, not something a stray gesture can do.

**Acts:** A. **Observes:** A.

1. On A, with a photo on the Light Table and **no** chip armed, flick the photo down.

**PASS:** a banner reads **"Pick a stream to publish to"**. Nothing left the device.

#### J-03 — Publishing to My Photos is a separate destination

**Proves** the local save lane is distinct from the cross-account lane.

**Acts:** A. **Observes:** A.

1. On A, arm **"My Photos"** and flick a photo down.

**PASS:** the banner reads **"Saved to My Photos"** and the photo appears in the iOS Photos app. Nothing was sent to any Click.

**Remember:** this is the leak boundary. A photo written to Photos syncs to iCloud and is out of the app's reach forever. Be deliberate.

#### J-04 — Catching a publish back

**Proves** the short grace window between flick and upload.

**Acts:** A. **Observes:** A.

1. On A, arm the test Click and flick a photo down.
2. Immediately catch the photo on its way.

**PASS:** you get **"Caught it — upload cancelled"** if you were in time, or **"Caught it — retracted from *(Click)*"** if it had already gone and was pulled back, or **"Too late to catch — Retract it from the Stream's Outbound side"** if the window closed. All three are correct outcomes; note which you got.

#### J-05 — B cannot publish into a Click where B is not a photographer

**Proves** the capture role gates distribution on the server, not just in the UI.

**Acts:** B. **Observes:** B.

**Preconditions:** the negative-control Click (B is a member, not a photographer).

1. On B, take a photo and check the **"STREAMS"** band.

**PASS:** the negative-control Click is not offered as an armable destination. If it somehow is, and you arm and flick, the failure sheet should say **"Not authorized to capture"** — either outcome proves the gate; the first is the intended one.

#### J-06 — What a newly admitted member can see of the back catalogue

**Proves** — or rather, **measures** — history exclusion. Read the expected result carefully; this one is an observation, not a pass/fail.

**Acts:** A. **Observes:** B.

**Preconditions:** a spare Click with streaming on, where A has already published two or three photos, and B is **not yet** a member.

1. On A, publish two photos to the spare Click. Note the time.
2. On A, invite B, and on B ask to join.
3. On A, refresh and **"Approve"**.
4. On B, foreground, refresh, open the spare Click's Stream.

**Expected today:** **B sees the photos published before B joined.** The design intent is cryptographic history exclusion — a new member gets a fresh stream epoch and cannot open anything older. The shipped build does not do that yet: it derives one stream epoch per Click from the Click's group key, admission hands over the current group key without rotating anything, and neither the feed listing nor the fetch gate filters by join date.

**Record what you actually see.** If B sees the back catalogue, that matches the current build — note it and move on. If B sees nothing older than their admission, something has changed for the better and that is worth knowing.

**The one boundary that does exist:** if the Click's key has been **rotated** since those photos were published, a member admitted afterwards receives only the current key version and the older photos will fail to open for them. That is a real cut in history, and it is the only one you have today.

#### J-07 — A retracted photo is unreachable

See `T2-01`. That test is irreversible and lives in Tier 2.

---

### K. Video and Live Photo

#### K-01 — Publish a video and receive it

**Proves** the video lane through the same envelope and gate.

**Acts:** A. **Observes:** B.

1. On A, record a short video (a few seconds), let it land on the Light Table.
2. Arm the test Click and flick it down.
3. On B, wait up to a minute, foreground, open the Stream, refresh.

**PASS:** the video arrives and plays on B.

#### K-02 — A long video is trimmed with consent, not silently

**Proves** the cap is disclosed rather than applied behind your back.

**Acts:** A. **Observes:** A.

1. On A, record a video longer than the stream cap and flick it into an armed Click.

**PASS:** a sheet appears titled **"Streams keep the first *n* seconds"**, telling you plainly: "Your full video stays with you — this only trims the copy that goes to a Stream." Buttons offer **"Publish the first *n* seconds"**, **"Unlock full-length sharing"**, and **"Not now"**.

2. Tap **"Publish the first *n* seconds"**.

**PASS:** the banner reads **"Published the first *n*s → *(Click name)*"**. Your original is untouched on the Light Table.

#### K-03 — A Live Photo arrives whole or not at all

**Proves** the atomic aggregate: a Live Photo is one publication carrying both the still and the paired movie, and there is deliberately no still-only or movie-only fallback.

**Acts:** A. **Observes:** B.

**This is the most valuable test in the section.** A half-landed Live Photo — a still with no motion, or a tile that plays but has no key frame — is a genuine failure mode, not a cosmetic one.

1. On A, take a Live Photo of an enrolled child.
2. Arm the test Click and flick it down.
3. On B, wait up to a minute, foreground, open the Stream, refresh.
4. On B, open the item and **press and hold** it.

**PASS:** the item arrives as a Live Photo and plays its motion on a long press. Both halves are there.

**FAIL, and worth filing carefully:** the item arrives as a still that will not play; or it arrives but shows **"Couldn't decrypt"**; or it plays but the key frame is wrong. Any of these means the both-or-nothing rule broke.

5. On B, download it and check it in the iOS Photos app.

**PASS:** the banner reads **"Saved Live Photo to your Photos"** and Photos shows it as a Live Photo, not a still.

---

### L. Push, the notification extension, and the Live Activity

The notification extension does real work: it wakes on a content-light push, decrypts the Click name and a thumbnail on the device, and rewrites the banner before you see it. That is what makes a banner with a name and a picture meaningful — the server never had either.

#### L-01 — A push arrives with the decrypted Click name and a thumbnail

**Proves** the notification extension decrypting on B's device.

**Acts:** A. **Observes:** B.

**Preconditions:** B has notifications allowed for the app at the iOS level, streaming on for the Click, receive scope **"Everything"**, and the Click's **"Notifications"** toggle on. **Phone B must be locked or the app backgrounded** — a foreground app does not show a banner.

1. On B, confirm the setup above, then lock the phone.
2. On A, publish one photo to the test Click.
3. Wait, watching B's lock screen. **Give it up to a minute.**

**PASS:** the banner's **title is the Click's real name** and the body reads **"1 new photo"**, with a **thumbnail image** attached. Name plus picture means the extension unwrapped the group key and decrypted both, on-device.

**If nothing happens after two minutes:** record it as a failure. Before you do, check that iOS notification permission is actually granted for the app on B, and that the Click's Notifications toggle is on.

#### L-02 — The fallback banner tells you the extension failed

**Proves** you can tell a working extension from a failing one at a glance.

**Acts:** A. **Observes:** B.

1. Run `L-01` and look closely at the banner you got.

**PASS (the extension worked):** title is the Click name, and there is a thumbnail.

**The failure signature:** title is the literal words **"New photos"**, body is "1 new photo", and **there is no image**. That generic, imageless banner means the extension could not decrypt — the key was missing, the cache was cold, or the payload would not parse. It is not a cosmetic difference; it is the honest failure signal.

**A third state to recognise:** title is the Click name but there is **no thumbnail**. That means the name decrypted but the image did not download or decrypt. Note it distinctly from the other two.

#### L-03 — Read the failure reason on a dev build

**Proves** you can diagnose an extension failure without a debugger.

**Acts:** A. **Observes:** B.

**Preconditions:** B is on a **dev build**. This test does not exist on a production build.

1. Provoke a fallback banner — the easiest way is to reinstall B, sign in, and publish before B has ever opened the Click (so the extension's key cache is cold).
2. Read the banner body.

**PASS:** the body carries a bracketed reason after the photo count, such as `[group-key unwrap failed]` or `[notification key missing]`. That bracket is your diagnosis.

3. To fix a cold cache deliberately: on B, open **Settings**, triple-tap **"Build"**, and use **"Warm NSE cache now"** in the Developer section. Then publish again and confirm you get a proper named banner with a thumbnail.

#### L-04 — Three or more photos start a Live Activity

**Proves** the burst behaviour and its threshold.

**Acts:** A. **Observes:** B.

**Preconditions:** as `L-01`. B locked. Live Activities allowed for the app on B.

1. On A, publish **three photos in quick succession** to the test Click.
2. Watch B's lock screen. Allow up to a minute.

**PASS:** a Live Activity tile appears on B's Lock Screen showing the app icon, the **Click's name**, a count reading **"3 new photos"**, and the words **"Tap to view"**. On a Dynamic Island phone the compact view shows the icon and the bare number.

**Deliberately not a failure:** the tile shows **no photo thumbnails**. Images are not rendered in the Live Activity on purpose — they blow the widget render budget and cause a spinner. Text and count only is correct.

3. Publish only **two** photos in a fresh burst.

**PASS:** no Live Activity tile starts. The threshold is three.

4. Tap the tile.

**PASS:** the app opens onto the Stream for that Click, showing the new arrivals.

#### L-05 — Notifications off means no banner, but the photo still arrives

**Proves** the notification toggle governs the poke, not the delivery.

**Acts:** B sets, A publishes. **Observes:** B.

1. On B, open the test Click and turn the **"Notifications"** toggle off.
2. On A, publish a photo.
3. Wait a minute with B locked.

**PASS:** no banner appears. Then unlock B, foreground the app, open the Stream and refresh — **the photo is there.** Silencing the notification did not stop the delivery.

---

### M. The provenance stamp

#### M-01 — The received photo names the photographer

**Proves** the accountability field: the stamp is assembled and sealed by the photographer's device at publish time, so what B reads is **A's** email, not B's.

**Acts:** A publishes. **Observes:** B.

**Preconditions:** `J-01` done — B has a photo from A in the feed.

1. On B, open the received photo in the one-up view.
2. Tap the small **information** glyph on the photo.

**PASS:** the pill expands and the first line reads **"Taken by *(A's account email)*"** — A's email, spelled out. Below it you should see the mode and style ("Capture · ..."), a kept/obscured/removed count, the contributing Click names, and a timestamp.

**The thing to check hardest:** the email is **A's**, not B's. If B's own email appears on a photo B received, the stamp is being re-written at download instead of riding sealed inside the payload, and that is a serious failure.

**Also check what is absent:** no child is named, anywhere in the pill. Only the photographer is identified. That asymmetry is the whole design.

#### M-02 — The photographer knew this would happen

**Proves** the disclosure and the behaviour match.

**Acts:** B. **Observes:** B.

1. Re-read the dialog from `E-01`: "When you're a photographer here, your account email is written into every photo you take — a quiet record of who took it. The people in your photos are never named; only you are."
2. Compare against what `M-01` actually showed.

**PASS:** the promise and the behaviour agree, in both directions — the photographer is named, the subjects are not.

#### M-03 — Provenance is presentation, never baked into pixels

**Proves** the watermark is chrome, not part of the image.

**Acts:** B. **Observes:** B.

1. On B, with **"Provenance"** turned on, download a received photo to Photos.
2. Open it in the iOS Photos app and zoom right in.

**PASS:** there are **no watermark pixels** in the saved image. The provenance you saw on screen was an overlay; the real stamp lives in the file's metadata where it belongs.

---

### N. Premises and geofence scoping

A Click with no places recognises everywhere. A Click with places recognises **only inside them**. The polygon itself is one of the few things the server stores in the clear — it is a shape on a map, not a biometric — so this is a good area to be precise about.

The premises fixture on your rig is the second Click, the one B was removed from. Phone A can still exercise it.

#### N-01 — A Click with no places says so

**Proves** the default scope is honest and visible.

**Acts:** A. **Observes:** A.

**Preconditions:** the test Click, which has no premises.

1. On A, open the test Click and open the **"Places"** row.

**PASS:** the list is empty and the banner reads **"This Click recognises everywhere, with no place limit."** The call-site row explains the same thing: "Where this Click recognises — the grounds and event windows you set. With no places, it recognises everywhere."

#### N-02 — Adding a place scopes the Click to it

**Proves** the polygon is authored on the device and takes effect.

**Acts:** A. **Observes:** A.

**Preconditions:** A is an admin.

1. On A, open a Click's **"Places"** and tap **"Add a place"**.
2. A place is minted immediately with the starter name **"New place"** — no blank form. Rename it inline.
3. Tap **"Place boundary here"** to drop a shape at the centre of the map.
4. Follow the on-screen instructions: "Drag a corner to move it; drag a + on an edge to add a corner; drag the centre dot to move the whole shape. Tap a corner to delete it." Shape it around where you are.
5. Tap **"Done"**.

**PASS:** the place is saved and appears in the list with the caption **"Always on"** and **"Recognises here whenever you capture"**. The unrestricted banner is gone.

**If a shape has too few corners:** you get "A place needs at least three corners. Drag a + on an edge to add one."

#### N-03 — Outside the place, everyone is blurred

**Proves** the geofence actually gates recognition, and does so fail-closed.

**Acts:** A. **Observes:** A.

**Preconditions:** a Click whose only place is somewhere you are **not**. The easiest way to arrange this without travelling is to draw the boundary around a location a few streets away.

1. On A, make sure the only Click that recognises your children is the one with that distant place.
2. Open the camera and look at the viewfinder banner.

**PASS:** the banner reads **"Your Clicks only recognise at their places — everyone's blurred here."** Take a photo of an enrolled child: they are obscured.

3. Now open the test Click (the one with no places) and confirm it is active.

**PASS:** with an everywhere-scoped Click contributing, the child is recognised again.

#### N-04 — Location permission off is a distinct, honest state

**Proves** the app distinguishes "you are outside the place" from "I cannot tell where you are", and blurs in both cases.

**Acts:** A. **Observes:** A.

1. On A, turn **Precise Location** off for myClick in the iOS Settings app.
2. Open the camera with a place-scoped Click active.

**PASS:** the banner reads **"Precise Location is off, so myClick can't tell which of your places you're in — everyone's blurred. Turn it on in Settings."** — a different message from `N-03`, naming the actual cause and the fix.

3. Turn Precise Location back on.

**PASS:** recognition returns when you are inside the place.

#### N-05 — Removing the last place widens the scope, with a warning

**Proves** the widest-scope change is not something you can do by accident.

**Acts:** A. **Observes:** A.

1. On A, in a Click with exactly one place, swipe the row and delete it.

**PASS:** a confirmation appears titled **"Remove the last place?"** with the message "With no places left, this Click recognises everywhere, always — the widest scope there is. You can add a place again any time." The buttons are **"Remove the last place"** and **"Keep it"**.

2. Tap **"Keep it"**.

**PASS:** nothing changed. You have seen the gate without widening anything.

---

### O. Fail-closed and honest-failure cases

The rule is: when the app cannot decide, it obscures. These tests prove the rule holds and — just as important — that the app tells you **which** kind of failure happened. Three different situations produce three deliberately different messages, and confusing them will send you down the wrong diagnostic path.

#### O-01 — Signed out means everyone is blurred

**Proves** the fail-closed baseline.

**Acts:** B. **Observes:** B.

1. On B, sign out in Settings.
2. Open the camera.

**PASS:** the banner reads **"Sign in to recognise your Clicks — everyone's blurred until then."** Every face in a photo is obscured.

3. Sign back in.

#### O-02 — No Click you can shoot under

**Proves** the photographer role gates recognition itself, not just publishing.

**Acts:** B. **Observes:** B.

**Preconditions:** B is a member of Clicks but a photographer in none of them. The negative-control Click gives you this if B has no photographer role anywhere — otherwise, note that this state is hard to reach on a rig where B is already a photographer somewhere.

1. On B, open the camera.

**PASS:** the banner reads **"You're not in a Click you can shoot under yet — everyone's blurred."**

#### O-03 — Cannot reach the server means blur, not guess

**Proves** the app refuses to recognise from a stale or unreadable roster.

**Acts:** B. **Observes:** B.

1. On B, turn on Airplane Mode.
2. Open the camera and take a photo of an enrolled child.

**PASS:** you get an offline state — the banner **"Offline mode engaged"**, or the dialog titled **"You're offline"** explaining "myClick is running on your last-known Clicks. You can take photos and save them to your Photos, but you can't publish or stream to your Click until you're back online."

**Note the honest nuance:** offline runs on the **last-known** Clicks, so recognition may still work from cached data. What is blocked is publishing. If instead the roster cannot be read at all you get **"Can't reach your Clicks right now — everyone's blurred to be safe."** — a different message and a stricter outcome. Record which one you saw.

3. Turn Airplane Mode off. Publishing works again.

#### O-04 — A detector failure is not the same as an empty frame

**Proves** the single most important distinction in this section.

**Acts:** either phone. **Observes:** same phone.

1. Take a photo of a **wall** — no faces at all.

**PASS:** **no message appears.** The card resolves normally and the trust chip reads `0 members kept · 0 blurred`. An empty frame is not an outage, and the app deliberately says nothing about it.

2. Now take a photo where faces are present but cannot be processed — a very dark, very blurred, or heavily obscured group shot works.

**PASS, if recognition could not run on faces it did find:** the banner reads **"Recognition unavailable — everyone obscured"**. Everyone is blurred.

**PASS, if the obscuring pass itself failed:** you get the loud card **"Couldn't make this photo safe"** with the body **"Nothing was saved. Discard this card and take the shot again."** — and **no photo is shown at all**. This is the strongest fail-closed state in the app: rather than risk writing an unobscured frame, it writes nothing.

**The point of this test:** silence means no faces. "Recognition unavailable" means faces were found and could not be matched. "Couldn't make this photo safe" means the render failed and nothing was saved. If you file a bug, say which of the three you saw.

#### O-05 — A photo that cannot be decrypted says so

**Proves** the receive side fails loudly rather than showing a blank tile.

**Acts:** A publishes. **Observes:** B.

**Preconditions:** most easily reached right after a reinstall on B, before the keys are warm.

1. On B, in the Stream, look for a tile that will not open.

**PASS:** the tile reads **"Couldn't decrypt"** and offers a **"Retry"**. It does not silently show an empty square, and it does not show a partial image.

**Related honest failures on download:** "this photo is no longer on the relay", "couldn't decrypt this photo — wrong or missing key", "not a member of this Click". Each names the real cause.

### P. Leaving a Click

#### P-01 — A member can leave, and leaving is honest about its limits

**Proves** the member-side exit, and that the app tells the truth about what leaving cannot undo.

**Acts:** B. **Observes:** B, then A.

**Preconditions:** B is an active member of a **spare** Click — not the test Click, because you will want the test Click intact. Create one and admit B if you need a throwaway.

1. On B, open **"My Clicks"**, open the spare Click, and scroll to the **"Danger zone"** section at the bottom.
2. Read the footer: "Revocation is forward-only — we can't reach into photos that are already in someone's library."
3. Tap **"Leave this Click"**. The button arms and changes to **"Tap again to leave"**, with the message "You'll stop sharing and seeing this Click's roster. Photos already taken stay where they are — leaving can't reach into anyone's library."
4. Tap **"Tap again to leave"** to confirm.

**PASS on B:** the Click disappears from B's list. Any photos B already received stay in B's Photos — that is the forward-only guarantee, stated plainly, working as written.

**PASS on A:** refresh on A; B is gone from the members list.

**Note:** the armed state disarms itself after about three seconds if you do not tap again. That is the intended safety, not a missed tap.

**Why this is Tier 1:** leaving a *spare* Click costs you a spare Click. Do not run it on the test Click — rebuilding B's membership there means a new invite, a new admission, and a fresh photographer request.

#### P-02 — Archiving is reversible and says so

**Proves** the admin-side hide, and that it is not a delete.

**Acts:** A. **Observes:** A.

**Preconditions:** A is admin of a spare Click.

1. On A, open the spare Click and scroll to **"Danger zone"**.
2. Tap **"Archive this Click"**, then **"Tap again to archive"**.

**PASS:** the Click is hidden and new captures under it stop. The confirmation says so plainly: "Archiving hides the Click and stops new captures under it. It's reversible — nothing is deleted."

**Note:** there is **no delete-a-Click button** anywhere in the app. Archive is the only Click-level destructive action exposed. The delete call exists in the data layer with no screen behind it — see [Gaps found](#gaps-found--the-model-exists-the-button-does-not).

---

## What two phones cannot test

Some behaviour needs a third account or a school-category Click. Two phones cannot reach it, and pretending otherwise produces false passes.

**Needs a third account:**

- **Receive scope "My family" delivering something.** Phone B guards nobody, so with scope set to "My family" B receives **zero** photos by design — the server delivers a photo to a "My family" member only when one of the people *they guard* is a subject of it. To prove "My family" positively you need a third account that guards a child who appears in the photo. With two phones you can only prove the negative (see I-03), which is still worth doing.
- **An admin who is not the photographer.** Everything here has A as both. A three-account rig separates governance from capture.
- **A member watching another member's removal.** Only the removed party and the admin are observable with two phones.
- **Concurrent admin actions** and the stale-snapshot conflict path.

**Needs a school-category Click:**

- **The staff-only "Everything" scope.** In a school Click, "Everything" is for staff and admins; an ordinary member asking for it is silently held to just-their-family. You can create an **"Organization"** Click on your rig to exercise this, but you need at least one non-admin member and one child guarded by that member to see the difference land.
- **Asymmetric capture.** School Clicks default the whole membership to non-photographer and grant staff explicitly.
- **The school admin verified-email exception.**

**Needs the browse rig rather than a third phone:**

- **Accepting or declining a co-guardian request.** The request can be raised from the shipping app; the inbox that answers it cannot be reached. Launch with the browse rig to complete the loop (section G).

**Not reachable from the app at all right now:** see the next section.

---

## Gaps found — the model exists, the button does not

These came out of checking the app against the data model while writing this plan. They are not test failures; they are missing surfaces. They are listed so a tester does not go hunting for a control that was never built.

| Gap | What exists | What is missing |
|---|---|---|
| **Removing an active member** | the remove call, its freshness gate, its key rotation, and even its partial-failure copy are all implemented | no button anywhere calls it. An admin cannot remove a member from the app. The only reachable removal is **rejecting a member who is still pending**. |
| **An admin revoking photographer rights** | the revoke call is implemented, freshness-gated, with its own failure copy ("Couldn't remove their photographer role right now...") | no screen calls it. Note that **admin** rights *can* be granted and withdrawn — the member row carries "Make admin" and "Remove admin". It is only the photographer role that has no revoke button. |
| **A member stopping being a photographer** | as of 2026-07-18 this is **specified but not yet built**. ADR-0025 and the data model now define a member's own unilateral withdrawal — needing no admin and blockable by none, on the ground that a consent its subject cannot withdraw is not a consent | neither the migration nor the UI exists in the app today. Meanwhile the disclosure dialog already **promises** "You can stop being a photographer whenever you like." Until the spec is implemented, that sentence is not true. This is the sharpest copy-versus-behaviour gap in the list — and as of today it is a build task rather than an open question. |
| **Retroactive consent withdrawal** | the withdrawal call, the epoch machinery, and the delivery gate that honours it are all built and correct | no screen calls it. The shipped consent toggle is **forward-only**: it stops future photos and does nothing about photos already delivered. The retroactive promise is a real product claim with no way to exercise it. |
| **Co-guardian accept and decline** | the request, the inbox section, the accept and decline calls all exist and work | the inbox is mounted on a screen production replaced with the "My Clicks" hub, and the hub does not mount it. **You cannot accept a co-guardian request from the shipping app** — only from the browse rig. See section G. |
| **A confirmation before deleting a person** | the delete purges the server correctly, and there is a failure alert if it goes wrong | there is **no confirmation dialog at all**. A swipe on "My Family" purges immediately. For an action this destructive, that is a real omission. |
| **A warning before retracting a photo** | retract genuinely crypto-shreds — the wrapped key is nulled, so the photo can never be decrypted again by anyone | the only confirmation is an inline "Tap again to retract" on a three-second armed tile. **Nothing tells the user the photo is destroyed rather than hidden.** |
| **An explanation of the school "Everything" restriction** | the rule is enforced correctly on both client and server | the "Everything" option is simply absent for an ordinary school member — no footer, no hint, no reason given. A parent sees two options where staff see three and is told nothing. |
| **Biometric identity verification** | the service is fully built (ADR-0045) and the backend slice has landed | no screen mounts it. |
| **Licensing and subscriptions** | the assign / accept / revoke / transfer calls all exist | none has a caller in the app. The propose-then-accept capture flow is likewise parked with no screen. |
| **Deleting a Click** | the delete call exists | no button. Archive is the only exposed path. |

One behaviour worth calling out separately, because it is easy to mistake for a gap and is really a **shipped limitation**:

**A newly admitted member can see the back catalogue.** The intended design is cryptographic history exclusion — a new member gets a new stream epoch and therefore cannot decrypt anything published before they joined. In the build as it stands, the stream epoch is a pre-production bootstrap: **one epoch per Click, derived from the Click's group key**, with the real per-epoch recipient wraps still to come. Admission distributes the current group key and does not rotate anything, and neither the feed listing nor the fetch gate filters by when you joined. So a member admitted today can decrypt photos published last week. Test `J-06` measures this deliberately and records what you actually see rather than asserting a pass.

The one thing that *does* cut history is a **key rotation** — a member admitted after a rotation receives only the current key version, so anything sealed under an older version fails to open for them. That is a real boundary, and it is the boundary you get today.

---

## Tier 2 — irreversible tests

> **STOP. Everything below this line costs something you cannot get back.**
>
> These tests destroy photos that can never be decrypted again, memberships that take a rebuild to restore, and people that are purged from the server. They are all worth running — some of them prove the strongest claims the product makes — but run them **deliberately**, not as part of a routine pass.
>
> Nothing above this line is affected by re-running it. Everything below it is a one-way door.

Each test states what it proves, what it costs, and exactly how to rebuild the rig afterwards.

### Recommended order

Run them in this order. The ordering is not cosmetic — two of these constraints will cost you a rebuild if you get them wrong.

1. **`T2-01` Retract a published photo.** Self-contained. Costs one photo.
2. **`T2-02` Opt a child out of the shared Click.** Reversible in practice, but it re-runs the wrap dance. Do it before anything that touches keys.
3. **`T2-03` Delete a person.** Costs one enrolment. Do this while the Click keys are still stable.
4. **`T2-04` Archive a Click.** Cheap, but do it after the tests that need a live Click.
5. **`T2-05` Remove phone B from a Click.** **Every invite-link test (section C) must be finished before this.** Removal rotates the group key, and rotation **revokes every live invite for that Click**. Run C first or your links go dead mid-plan.
6. **`T2-06` Wipe and reinstall phone B.** Last. It is the most expensive to rebuild and it depends on the key state the earlier tests leave behind.

The single rule to remember: **invite tests before removal tests, and key rotation near the end.**

### The irreversible tests

#### T2-01 — Retract a published photo

**Proves** the crypto-shred: retraction is not a hidden flag, it destroys the wrapped key so nobody — not the recipient, not the server, not you — can ever decrypt that photo again.

**Acts:** A. **Observes:** B.

**Preconditions:** A has published a photo to the test Click and B has it in the feed (J-01 done). Pick a photo you do not care about.

**What it costs:** that photo, permanently. If B already downloaded it into Photos, that copy stays — retraction is forward-only like everything else here. What dies is the ability to fetch and decrypt it again.

> **The app will not warn you.** There is no dialog and no "this cannot be undone". The whole confirmation is an inline **"Retract"** tile that arms for about three seconds with the hint **"Tap again to retract"**. A second tap destroys the photo. The absence of a warning on an irreversible action is itself a gap — see [Gaps found](#gaps-found--the-model-exists-the-button-does-not).

1. On A, open the Stream and select the photo you published. Retract only works on your **own** publications — selecting someone else's gives you "Retract is outbound-only".
2. Tap **"Retract"**, then tap again when the hint reads **"Tap again to retract"**.

**PASS on A:** a banner reads **"Retracted your *(Click name)* photo"**.

3. On B, foreground the app, open the Stream for that Click, and refresh.

**PASS on B:** the photo is gone from B's feed. If B still has a stale tile on screen, tapping it fails honestly — **"Couldn't decrypt"** with a **"Retry"** that keeps failing — rather than showing the image. If B downloaded it into Photos earlier, that downloaded copy is untouched; say so in your notes, it is the forward-only limit correctly applied.

**If it fails:** you may get **"That photo changed — re-checked, try again"** (someone else changed it under you — just retry) or **"Retract failed"**.

**Rebuild:** publish a fresh photo. Nothing else to restore.

#### T2-02 — Opt a child out of the shared Click

**Proves** that removing a child from a Click's roster actually removes them from the recognition universe on the other phone, and that the change is forward-only.

**Acts:** A. **Observes:** B.

**What it costs:** the child's opt-in and the key wrap behind it. Rebuilding is a few taps but it re-runs the consent gate and a re-wrap, and B needs a refresh cycle to pick it up.

1. On A, open the test Click, open **"Recognised people"**, and tap the child under **"Your People"**.
2. Turn the **"Opt-In"** switch off.
3. Read the inline confirmation — "They'll be blurred like a stranger in *(Click)* from now on. It doesn't reach photos already taken, and it leaves your other Clicks alone." — then tap **"Stop recognising *(name)*"**.
4. On B, foreground, refresh, and open the same Click.
5. On B, take a photo of that child (or of their printed photo).

**PASS:** the child no longer appears on B's roster for that Click, and B's camera obscures that face rather than recognising it. Photos B already took stay exactly as they were — the forward-only limit, applied where it matters most.

**Rebuild:** on A, turn **"Opt-In"** back on. You will have to tick all four consent statements again under **"Confirm these to enable"** — the checklist does not remember that you agreed last week. Then refresh B and confirm with a fresh capture that the face is recognised again. If the child was also opted into the streamed photos, turn that second switch back on too, with its own four statements.

#### T2-03 — Delete a person

**Proves** the full server-side purge: a deleted person's embeddings and rows are gone from the server, and the deletion survives a reinstall rather than being resurrected by a heal.

**Acts:** A. **Observes:** A, then B.

**What it costs:** that person's entire enrolment — every captured look, their embeddings, and their encrypted face-crop sidecars. **The face crops are device-only and are not recoverable.** You will have to physically re-enrol the child with the camera.

> **There is no confirmation step.** This is the one test in Tier 2 with no safety net in the app. On the **"My Family"** screen, a swipe-to-delete on a person fires immediately and purges the server — no dialog, no warning, no undo. The **"Remove from roster"** button on the person's own screen behaves the same way. Be certain you have the right person under your finger before you swipe. This missing confirmation is itself worth filing; it is in [Gaps found](#gaps-found--the-model-exists-the-button-does-not).

1. On A, open **"My Family"** and find the person.
2. Double-check you have the right one.
3. Swipe the row and delete, or open the person and tap **"Remove from roster"**. It happens at once.
4. On B, foreground and refresh the test Click's roster.

**PASS:** the person is gone on A, gone from the Click's roster on B, and does not come back after A backgrounds and foregrounds. B's camera no longer recognises that face.

**Rebuild:** re-enrol the person from scratch with the camera on A — the full guided capture, all looks. Then re-opt them into the test Click and refresh B. Budget real time for this one; it is the most tedious rebuild in the plan.

#### T2-04 — Archive the Click

**Proves** archiving stops new captures under a Click without deleting anything.

**Acts:** A. **Observes:** B.

**What it costs:** little, but the Click leaves both phones' working lists and you may not have a way back to it from the app.

1. On A, open a Click you can spare, scroll to **"Danger zone"**, tap **"Archive this Click"**, then **"Tap again to archive"**.
2. On B, foreground and refresh.

**PASS:** the Click stops offering itself for capture and publication on both phones. The copy is honest that nothing is deleted.

**Rebuild:** if the app offers no un-archive control, create a replacement Click, invite B, admit, and re-request the photographer role. Which is why you archive a **spare**, not the test Click.

#### T2-05 — Remove phone B from a Click

**Proves** the strongest revocation claim in the product: removal rotates the group key, hands the new key only to the remaining members, deletes the removed member's wraps, re-seals the Click name and every member name under the new key, and kills every live invite.

**Acts:** A. **Observes:** B.

**What it costs:** B's membership, B's access to that Click's history, **and every outstanding invite link for that Click**. B is not an admin and has no escrow for this Click, so B cannot recover it alone — only a fresh admission by A brings B back.

**Before you run it:** finish every test in [section C](#c-invites-and-joining). Rotation revokes live invites.

**Warning about the app:** there is currently **no button to remove a member** (see [Gaps found](#gaps-found--the-model-exists-the-button-does-not)). To run this test today you must trigger removal outside the app. If you would rather not, the cheaper substitute is `P-01` — have B **leave** a spare Click, which also rotates the key and gives you most of the same observations.

1. Remove B from the Click.
2. On A, refresh and confirm B is gone from the members list.
3. On A, check that the Click's **name still renders correctly** and that every remaining member's name renders correctly.
4. On B, foreground and refresh.
5. On B, attempt to open the Click and its Stream.

**PASS on A:** the Click name and all member names still display properly. If any of them fall back to an id stub, the re-seal failed — that is exactly the observable signal this test exists to catch, and it is a real bug worth filing.

**PASS on B:** the Click is inaccessible. Any invite link A minted for that Click before the removal is now dead — verify with one.

**PASS on the forward-only limit:** photos B already downloaded into Photos are untouched. Confirm and note it.

**Rebuild:** on A mint a **fresh** invite (the old ones are dead), share it to B, B taps "Ask to join", A refreshes and taps "Approve", B foregrounds and refreshes, B taps "Request to be a photographer" and confirms the disclosure, A refreshes and taps "Approve". Then set B's receive scope back to **"Everything"**. That is the full rebuild — six cross-account round trips.

#### T2-06 — Wipe and reinstall phone B

**Proves** the sharpest asymmetry in the whole system: **the Clicks you own or administer come back; a Click you joined as an ordinary member does not.** This is the single most instructive test in the plan and the most expensive.

**Acts:** B. **Observes:** B.

**What it costs:** everything device-bound on B. Specifically:

- B's **Secure Enclave identity key is gone forever** — it cannot leave the device and is never escrowed.
- B's **vault key comes back** from iCloud Keychain, so B's **own** family and people return.
- **Group keys return only for Clicks B owns or administers.** B is a non-admin in the test Click, so the test Click is **permanently lost to B** until A re-admits.
- Any **enrolment face crops on B are gone** — they are device-only in the shipped code and there is no server copy, whatever some older documents may suggest.

**Do not run this expecting crops to survive. They will not.**

1. Note B's account id from the Developer section first.
2. Delete the app from B, reinstall the same build, and sign back in as the same account.
3. Open **"My Clicks"** on B and refresh.

**PASS — the recovering half:** B's own family Click is back with its people, because the vault key came home from iCloud Keychain.

**PASS — the losing half:** the test Click, which B joined as a non-admin, is **not** usable. It should fail **loudly** — an honest "we can't open this Click" state — not silently show an empty roster. A silent empty roster here is a real bug.

**PASS — the identity half:** B's identity key is new. Any server-side wrap sealed to the old identity key is unopenable, which is exactly why the non-admin Click is lost.

**Rebuild:** run the full `T2-05` rebuild sequence — fresh invite, ask to join, approve, request photographer, approve, set receive scope to "Everything". Then re-run `A-01` to confirm B's account id is unchanged (it should be; the account survived, the keys did not).

---

## Rig health check

Run this after any Tier 2 test to confirm the rig is back to the baseline the Tier 1 tests assume.

1. **Two accounts.** `A-01` passes: different emails, different account ids.
2. **A owns four people.** A's family row shows four enrolled.
3. **B owns nobody.** B's family row shows none.
4. **The test Click.** Peer cohort. Streaming on. Four people on the roster. No premises.
5. **Roles.** A is admin and photographer. B carries the **"Photographer"** tag and does **not** carry "Admin".
6. **B's receive scope** is **"Everything"** — not "My family", or B will receive nothing at all and every publish test will look broken.
7. **The negative-control Click** still has B as a member with no photographer tag.
8. **One live invite** exists, or you can mint one, for the test Click.
9. **Both phones** foreground cleanly and the hub refreshes without the "Refresh failed" toast.

If 6 is wrong, everything in [section J](#j-publishing-and-receiving-a-photo) fails for a reason that has nothing to do with publishing. Check it first.

# The login gate

1. [What this is](#what-this-is)
2. [The problem](#the-problem)
3. [The reframe](#the-reframe)
4. [The flows](#the-flows)
5. [Decisions](#decisions)
6. [The copy, and why](#the-copy-and-why)
7. [What this makes impossible](#what-this-makes-impossible)
8. [Open items](#open-items)
9. [Companion files](#companion-files)

---

## What this is

A design for myClick's sign-in surface, worked through with Carl on 2026-07-19 and settled to the
point of a spec. Not yet built.

The visual reference is the companion mockup — four core states plus the invited-newcomer path,
drawn against the app's real tokens.

## The problem

Sign-in currently lives inside the account page, as a drill-down. Tapping Sign Out pops back through
that navigation and leaves whatever remains of the account page standing in as a login screen.

Carl's report: *"what's left of the account page is our login page. It's not very user-friendly at
all."*

Two further problems sit behind that one. There is no coherent path for a brand-new user to create an
account and verify an email. And there is no fast path for a returning user who simply wants to tap a
passkey and get on with it.

## The reframe

**Sign-in is a gate, not a destination.** It sits in front of the app rather than inside it.

This follows from a premise Carl states plainly: there is no point having the app on your phone
without an account. If that is true, the gate is not a screen you navigate to — it is what the app
*is* until you are through it. Opening the app is signing in.

The reframe does most of the work. The sign-out bug stops existing rather than getting patched,
because there is no navigation to pop and nothing behind the gate to be stranded in.

## The flows

### The newcomer

One email field. No sign-up-or-sign-in choice — the same address serves both, so nobody has to work
out which of the two they are.

They receive a **six-digit code**, entered in the app. That single act both signs them in and verifies
their address. There is deliberately no unverified-but-inside state.

Immediately afterwards they are offered a passkey. Skippable, re-asked next launch.

They land on the camera and see **their own face blurred**, with the existing empty-roster prompt
offering a route into enrolment. The blur is not a broken state; it is the product demonstrating
itself before it asks for anything.

### The returning user

The passkey prompt fires on launch. The gate behind it is nearly empty — the wordmark and one quiet
line offering a code instead, for a new device or a lost phone.

This is the screen a user sees hundreds of times, and the design goal is that they never really
notice it.

### The invited newcomer

Someone taps an invite link while signed out. The gate names who invited them and explains what a
Click is, because most people arriving this way have never heard the word.

The invite token **persists across account creation and verification**. On completion they land
already inside the Click — not merely signed in and hunting for what they were invited to.

The landing states an honest limit immediately: joining a Click does not enrol anyone, so their own
child is still blurred until they enrol them. Better delivered there than discovered at a school gate.

## Decisions

| Decision | Settled as | Why |
|---|---|---|
| Gate or screen | **Gate**, dominating the UI | No navigation to pop, nothing to be stranded in |
| Verification | **Is the login**, not a step on top of it | The first login is an emailed credential; opening the mail does both |
| Unverified access | **None** | Carl: letting people in early means "shutting down things and opening other things. It's very confusing" |
| Code or link | **Six-digit code** | Keeps the user in the app; works when mail lands on another device; never broken by link rewriting |
| Passkey timing | **After first sign-in**, gently forced | A newcomer has no passkey yet. Asked at the moment the slow way just happened |
| Passkey mandatory | **No** — skip allowed, re-asked | A hard block locks out anyone whose device or settings will not cooperate |
| Landing surface | **The camera**, not enrolment | Seeing yourself blurred is the pitch; the existing prompt routes onward |
| Behind the gate | **Flat near-black** | The gate is a threshold, not a card screen, and should not pretend to be one |
| Invite handling | **Own gate, token persists, lands inside the Click** | The link is the most persuasive thing that will ever happen to that person |
| Anonymous browsing | **None** | An app that photographs children should not have an anonymous mode |

Two of these are load-bearing on each other and should not be separated:

**The code choice and the invite promise are the same decision.** The invite has to survive account
creation and verification. With a code the person never leaves the app, so the pending invite simply
waits. A magic link sends them out to Mail and back in through a second entry point, which is exactly
where a held invite gets dropped.

## The copy, and why

**Gate** — *Your camera blurs everyone it doesn't know. Sign in to tell it who your people are.*
States the default before asking for anything. The blur is not a feature you switch on; it is what
happens until you have said otherwise.

**Under the button** — *We'll email you a code. No password to forget.*
Sets the expectation before they tap, and names having no password as the upside it is.

**Waiting** — *This is the only way in. Once you're through we'll set up Face ID, so you never do this
again.*
Carl's instinct — this matters, nothing happens until it is done — paired with the payoff. Friction
people understand and can see the end of is friction they accept.

**Passkey ask** — *Never do that again.*
Names the benefit as the headline rather than the mechanism. Nobody wants a passkey; everyone wants
to skip the email.

**Under it** — *Your face stays on this phone. It never reaches our servers.*
The one place this app cannot be vague. Answered at the exact moment the question occurs to them.

**Invite gate** — *Kakak invited you.* Then what a Click is, then *Your invite is held until you're
done* — a promise the code path can actually keep.

## What this makes impossible

- Being stranded in a half-drawn account page after signing out
- An account that exists but cannot log in, because the address was never verified
- Reaching any part of the app without an account
- An invite that dies during sign-up

## Implementation reality

Established by code recon against the wave on 2026-07-19. Every claim below carries file evidence in
the recon; the summary is what changes the shape of the work.

### The good news: passkeys are done

Passkey authentication is **fully built and merged**. Eight edge functions
(`passkey-register-begin/finish`, `passkey-login-begin/finish`, `passkey-list`, `passkey-delete`,
`passkey-recovery-status/cancel`), two migrations (`0037_webauthn_credentials`,
`0038_webauthn_recovery`), a 513-line `PasskeyService`, WebAuthn verification via
`@simplewebauthn/server`, a 5-minute challenge TTL and a 6-hour recovery cooldown. The RP id is
`myclick.camera` and is marked never-to-change.

So the returning-user experience is not blocked on building passkeys. It is blocked on **when they are
offered**: today the only way to get one is a manual "Set up a passkey" button in Settings. Nothing
offers it after sign-in and nothing re-asks. Passkey sign-in also requires typing your email first —
there is no discoverable-credential path — so "the prompt fires on launch" is new work.

### It is a magic link today, not a code

`AuthService` calls `signInWithOTP(email:redirectTo:)` with a `myclick://login-callback` redirect, and
completion runs through `session(from: url)`. There is no code-entry UI anywhere in the app.

Usefully, `signInWithOTP` is the *same* Supabase call for both modes — GoTrue decides code-versus-link
by which token the **email template** uses. So the change is three parts: an email-template edit in the
Supabase dashboard, a new in-app code-entry screen, and swapping the exchange to
`verifyOTP(email:token:type:)`. The SDK overload is already in production use on the passkey rail.

There is also **no rate limiting, no resend cooldown and no attempt counter** on the email rail today.
A code flow needs all three, built from scratch.

### Carl's sign-out complaint, confirmed exactly

The gate is one-way. `dismissGate()` sets `.dismissed`, `beginLaunchGate()` hard-returns if already
dismissed, and the documented intent is that once dismissed it stays dismissed for the app's lifetime.
Sign-out calls `signOut()` then `refresh()` — **neither touches the gate**.

So you stay pushed inside the Settings navigation stack, on `SignInView`, whose body simply swaps its
signed-in section for its signed-out one in place. The navigation title still reads "Account". That is
precisely the husk. The fix needs a `raiseGate()` path, re-arming what is currently deliberately
one-way.

### Behind the gate is a live camera today

`SignInGateView` renders `FrostedViewfinderBackdrop(treatment: .viewfinder)` — a live blurred camera
frame at 34pt blur with a 0.45 darken. The decision for flat near-black is therefore a deliberate
*removal* of the current treatment, not a description of it. Straight swap.

Related: the camera runs live behind the gate today, fail-closed with everyone blurred. A commit that
stops it exists but is not merged into this wave.

### Two traps for whoever builds it

**Do not clean up the magic-link machinery.** `passkey-login-finish` mints its session by calling
service-role `generateLink({type:'magiclink'})` and reading the hashed token — *no email is sent*. It
is a server-side token mint that the passkey rail depends on. Switching the user-facing email to a
code does not disturb it, but a tidy-up that removes "the magic link stuff" would break passkey
sign-in entirely.

**ADR-0017 keeps email as the permanent recovery rail** and is explicit that passkeys are "not a
rip-and-replace", accepting email as "the real security floor". This design replaces the link with a
code but is silent on whether the code is also the recovery rail. It should say so. Note the ADR and
its executable spec are **not in this wave** — they live on commit `fea68ec7` and descendants.

## Open items

None outstanding. The design is settled and the work is scoped.

### The invite requirement, stated correctly

An earlier draft of this document read "lands already in the Click" and flagged it as conflicting with
the pending-membership model. That was an over-reading. Carl's intent, in his words: *"I didn't mean
to bypass admin controls. I just meant that it's not forgotten and that the whole dance to get an
account doesn't break down the purpose of the link itself."*

So **admin admission stands unchanged.** The requirement is invite *survival*, not automatic
membership. An invited newcomer completes account creation and verification and is delivered to the
join step for the Click they were invited to — which, under the existing model, terminates honestly at
*"You've asked to join. An admin will let you in — you're not in yet."*

That is the correct terminus and needs no protocol change. What is broken today is the survival: the
token lives only in SwiftUI state on the App struct with no persistence, and the magic-link callback
URL does not carry the invite, so an app exit during the email round-trip loses it silently.

There is a small bonus in this shape. The wait for admission is exactly when a new parent should
enrol their own child — they have to do it anyway, and it fills otherwise dead time. The landing can
offer enrolment rather than leaving them staring at a pending state.

### Scoped work, no decisions outstanding

- Email template switched to a code; in-app code-entry screen; exchange swapped to `verifyOTP`
- Rate limiting, resend cooldown and attempt handling on the email rail — none exist today
- A `raiseGate()` path so sign-out re-arms the gate
- Passkey offered automatically after first sign-in, with a persisted "skipped" flag and a re-ask
- Discoverable-credential passkey sign-in, so a returning user is not asked to type an email first
- Gate backdrop swapped from the live blurred camera to flat near-black
- A durable pending-invite store. Today the token lives only in SwiftUI state on the App struct; the
  link flow forces an app exit, and the callback URL does not carry the invite. A code flow fixes this
  by never leaving the app, but the store should exist regardless
- Copy replacements: two user-facing strings still say "link"

## Companion files

- [Interactive mockup](login-gate-mockup.html) — six states drawn against the app's real tokens, with
  annotations and the copy rationale

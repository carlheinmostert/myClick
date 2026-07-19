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

## Open items

**Implementation reality is not yet established.** The design is settled; what exists in code is not.
Two questions decide whether this is a screen redesign or a substantial piece of engineering:

1. **Does the Supabase setup email a code or a magic link today?** The design assumes a code. If it is
   a link, that is a different call and a different email template — backend work, not a screen.
2. **Do passkeys exist and are they merged?** The returning-user experience is the whole point of the
   redesign, and it depends on passkey auth being real. If that work is unmerged or unfinished, this
   is two pieces of work.

Also unestablished: whether an invite currently survives sign-in at all, or is simply dropped. If
nothing holds it today, that is the engineering hiding inside the nicest part of the design.

## Companion files

- [Interactive mockup](login-gate-mockup.html) — six states drawn against the app's real tokens, with
  annotations and the copy rationale

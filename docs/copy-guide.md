# myClick — Copy Guide

*v1.0 · 2026-05-27 · Locked during the front-end design grilling. §7 added 2026-07-08 with the video / Live Photo feature (see [ADR-0034](adr/0034-video-and-live-photo-async-pocket-render.md)). "Originals never touch disk" retired 2026-07-21 in favour of "Originals are never readable on disk" (see [ADR-0005](adr/0005-capture-on-disk-posture.md)). §8 added 2026-08-18 with the founder decision that a Click's name may be server-visible (see [ADR-0063](adr/0063-managing-clicks-from-the-organisation-console.md) Decision 1); "our servers hold only ciphertext" is retired with it.*

Brand voice and tone for the app, marketing surfaces, and founder-blog content. Companion to [docs/myClick_founding_brief.md](myClick_founding_brief.md). When the brief and this guide disagree, the brief wins until this guide is updated.

## Table of Contents

1. [The voice in one sentence](#1-the-voice-in-one-sentence)
2. [Principles](#2-principles)
3. [Tone calibration — when to lean which way](#3-tone-calibration--when-to-lean-which-way)
4. [Anti-patterns — what we don't sound like](#4-anti-patterns--what-we-dont-sound-like)
5. [v1.0 high-stakes copy checklist (for the brand sprint)](#5-v10-high-stakes-copy-checklist-for-the-brand-sprint)
6. [Working examples](#6-working-examples)
7. [Public promise — video and Live Photo](#7-public-promise--video-and-live-photo)
8. [Public promise — a group's name, and what we can read](#8-public-promise--a-groups-name-and-what-we-can-read)
   - [The approved sentence](#the-approved-sentence)
   - [The phrase to retire, and why](#the-phrase-to-retire-and-why)
   - [Where the console must say it](#where-the-console-must-say-it)

---

## 1. The voice in one sentence

**Plain English, slightly warm, occasionally direct. Honest about limits. No marketing-speak. We sound like a person, not a privacy policy.**

This is the foundational principle. Every copy decision laddered to this sentence. If a piece of copy can't be defended against this sentence, it gets rewritten.

---

## 2. Principles

### Plain English by default

When a precise legal or technical term is unavoidable (e.g., *"biometric embedding"*), translate it inline: *"the encrypted face data — we never store the photo itself."*

The translation isn't optional. A parent should understand every word of every consent screen on first read.

### Second-person — "you", not "users"

Speak directly to the reader.

- ✓ *"You can change your mind at any time."*
- ✗ *"Users have the option to revoke consent at any time."*

### Concrete over abstract

Name the actual thing happening, not the abstract category.

- ✓ *"Sam will appear in school photos."*
- ✗ *"The child will be recognised in institutional photography contexts."*

### Honest about limits, never defensive

When myClick can't do something, say it plainly. Don't apologise for the constraint — explaining it IS the value.

- ✓ *"We can't reach into other people's photos — revocation is forward-only."*
- ✗ *"For technical reasons, we are unable to remove your child from photos already taken by other users. We apologise for any inconvenience."*

### Never apologise for the privacy posture

No *"sorry, this might be a bit inconvenient, but for privacy reasons..."* Privacy is the product. The friction it causes is the proof it's working. Never frame it as a compromise.

- ✓ *"Adults self-enrol once. We use your face only to keep you visible in your own family's photos."*
- ✗ *"We know face enrolment is annoying, but it's necessary for the security of our system."*

### Save "we" for things we actually do

Specific actions, not aspirations.

- ✓ *"We never store the photo. We never see the face data unencrypted."*
- ✗ *"We're committed to your privacy. We take security seriously."*

The second formulation says nothing. Skip it.

---

## 3. Tone calibration — when to lean which way

The voice flexes slightly depending on the moment. The matrix:

| Context | Lean | Why |
|---|---|---|
| **Onboarding, first launch, welcome** | Warmer | The user is new. We want them to feel welcome, not interrogated. *"Let's get you set up. This takes about 3 minutes."* |
| **Consent moments — join screen, capturer grant, event premises notification** | More precise, less warm | Warmth here can feel manipulative. Clarity earns trust. *"By accepting, your photos will recognise opted-in members at Greenfield grounds."* |
| **Error states — recognition failed, network down, processing aborted** | Calm, factual, actionable | Never *"Oops!"* or *"Whoops, something went wrong."* — minimises a real failure. Instead: *"Couldn't process 3 photos. Tap to see why."* |
| **Destructive actions — delete account, archive Click, withdraw consent** | Direct, specific, no softening | The seriousness of the action IS the tone. *"Deleting your account will permanently remove..."* |
| **Success or celebration moments** | Brief | Three or four words at most. *"You're in. Greenfield Admin Photos."* No exclamation marks. No emoji-style fanfare. |
| **Empty states — no Clicks yet, no children enrolled, no captures** | Inviting but not pushy | *"You don't have any Clicks yet. Create one to start sharing with other parents."* Never *"Looks like you haven't created any Clicks!"* |
| **Founder blog posts and AMA responses** | Warmest of all | Carl writing in his own name. Personal, technical when needed, occasionally vulnerable about uncertainty. |
| **Privacy policy, Terms of Service, DPA** | Precise, scannable | Plain English (per principle) — *but* legal precision matters. Use bulleted lists, numbered sections, plain-English headings. Lawyers can review without rewriting. |

---

## 4. Anti-patterns — what we don't sound like

Never:

- **"Oops!"** / **"Uh oh!"** / **"Whoops!"** — patronising; minimises real failure
- **"Awesome!"** / **"Great!"** / **"You're amazing!"** — celebration inflation; cheapens the achievement
- **"We just want to make sure..."** — apologetic-corporate
- **"Don't worry"** — implies they should worry
- **"For your safety / security / privacy"** as a thought-terminator — empty appeal
- Exclamation marks in product copy (acceptable when quoting a user)
- **"leverage", "empower", "elevate", "unlock", "unleash", "delight", "wow"** — marketing-speak
- Emoji as substitutes for words. Emoji can decorate sparingly, never communicate
- **"your data" as if it were a thing we hold** — say *"your child's face data, encrypted on your device"* — more honest, more specific
- **Sentences starting with "Simply..."** — implies the user is slow
- **"Just a moment..."** — minimises the user's wait
- **"Sorry to bother you..."** — apologetic-corporate
- The word *"experience"* unless quoting a user

---

## 5. v1.0 high-stakes copy checklist (for the brand sprint)

These are the copy moments in v1.0 where the voice has to be specifically pitched. Cat owns the brand sprint that produces them — this list is the working backlog.

| Moment | Why it's high-stakes | Where it surfaces |
|---|---|---|
| **First-launch welcome (3-screen explainer)** | Sets the brand tone before the user has touched anything | iOS app, first launch |
| **OG card description for invite links** (drafted in design grilling) | Determines tap-rate when shared in WhatsApp / iMessage / email | The Universal Link landing |
| **Join screen full consent flow** (drafted in design grilling) | Legal load-bearing; sets the school's brand by association | After tapping an invite link |
| **The 5-second read-back sentence** | Audit-loggable consent moment per Decision #14; must be perfectly tuned | The join screen consent block |
| **Capturer grant acceptance screen** | The licence-purchase moment; gets the language right or we lose conversion | Inside the app when an admin grants `can_capture` |
| **Account deletion warning + 30-day soft-delete copy** | The trust moment — proves we mean what we say about privacy | Settings → Account close |
| **Co-parent claim flow email template** | Sensitive, possibly emotionally fraught family scenarios | Triggered email to both parents |
| **Mode B "photo couldn't be processed" error** | School admin's daily moment — must read as factual, not blame-y | Mode B review-by-grid |
| **The "Free for parents" framing across the app** | Recurring brand reassurance — needs consistent wording in 3+ surfaces (OG card, join screen, settings copy) | Multiple surfaces |
| **Push notification copy** — admin approval received, event premises added, capturer grant offered, batch processing complete | The brand reaches the user even when the app is closed | iOS notifications |
| **Event premises notification to parents** | Implicit consent extension with easy opt-out — the framing matters | Push + in-app banner |
| **Capturer grant offer** ("Anna at Greenfield wants you to be a photographer at...") | The licence-billing moment; must explain who's paying for what | In-app modal |
| **"Why we don't need KYC" page in Privacy/About** | Educates the user on the three-layer protection model; supports the trust posture | Settings → About → How myClick handles consent |
| **Camera Normal-Mode override copy** | What we say when the user turns off recognition for one capture | Camera viewfinder toggle |
| **Empty-state copy across all screens** (no Clicks yet, no children, no captures, no premises) | Most-viewed surface for any user who hasn't yet engaged | Multiple surfaces |
| **App Store listing copy** — title, subtitle, description, screenshot captions | App Store editorial team reads this first | App Store Connect |
| **Marketing site v0** — splash, "What we do", "How privacy works", "For schools" | First impression beyond the App Store | myclick.camera |
| **Founder blog post #1** — *"Why I'm building myClick"* | Sets the founder voice for everything that follows | Blog |
| **Founder blog post #2** — *"How the privacy claim actually works"* | Technical credibility builder — links to the open-source repo | Blog |

---

## 6. Working examples

Reference samples that pattern-match the voice. Use as a calibration tool when drafting new copy.

### From the founding brief

> *"Revocation applies to future photos."*
> *— §4. Admits a limit plainly. No hedging.*

> *"Originals are never readable on disk."*
> *— §6. A true claim, stated as fact. No qualifier. It replaces "Originals never touch disk", retired under [ADR-0005](adr/0005-capture-on-disk-posture.md) — every media type does write a sealed original, so the honest claim is about readability, not absence.*

> *"We can't reach into anyone else's photos — revocation is forward-only."*
> *— §4. Honest about limits in conversational tone.*

### From the locked design surfaces

> *"Free for parents."*
> *— OG card chip + join screen reassurance. Two-word brand statement.*

> *"By accepting, you're letting Greenfield Primary School recognise Sam in photos taken on school grounds. You can change your mind at any time."*
> *— Join screen 5-second read-back. Names the parties, the action, the scope, the reversibility.*

> *"You're in. Greenfield Admin Photos."*
> *— Post-approval toast. Three words. No exclamation mark.*

> *"Greenfield Admin Photos extended for Sports Day at Crestwood, 30 May. Your child's opt-in covers this event. Tap to manage."*
> *— Event premises notification. Names the change, the date, the consent implication, the action.*

### Pattern-matched phrases worth keeping consistent

| Concept | Preferred phrase | Avoid |
|---|---|---|
| The privacy guarantee for in-app capture | *"Originals are never readable on disk."* | *"Originals never touch disk", "Strong privacy protections", "Industry-leading security"* |
| The economic framing for parents | *"Free for parents."* | *"No cost to families", "Pay nothing"* |
| The licence inventory model | *"Photographer licence"* | *"User account", "Pro subscription", "Premium plan"* |
| Children opted into a Click | *"Opted-in children"* | *"Enrolled users", "Click subscribers"* |
| The biometric data on device | *"Encrypted face data"* | *"Biometric profile", "Face print", "Faceprint data"* |
| The act of joining a Click | *"Opt in"* | *"Sign up", "Join", "Subscribe"* |
| The act of leaving a Click | *"Withdraw consent"* | *"Unsubscribe", "Leave", "Quit"* |
| The school's role in an institutional Click | *"The school's photographers"* | *"Authorised users", "System administrators"* |
| The act of capturing under a Click | *"Take a photo under [Click name]"* | *"Record an event", "Capture content"* |
| The feature that lets a child you guard be recognised inside another Click | *"myClick Pass"* — product name; the everyday act stays *"opt in"* | *"Cross-Click sharing", "Biometric sharing", "Roster sync"* |
| The feature that streams photos of your child back to you | *"myClick Streaming"* | *"Guardian Photo Streaming", "Photo feed", "Auto-share"* |

This vocabulary stays consistent across the app, marketing surfaces, and founder content. Drift here weakens the brand; consistency reinforces it.

---

## 7. Public promise — video and Live Photo

Founder-approved, 2026-07-08. The public-facing promise for how myClick handles a video or Live Photo — the plain-English companion to [ADR-0034](adr/0034-video-and-live-photo-async-pocket-render.md). It runs on the "what we store" / how-privacy-works surfaces (marketing site, in-app privacy explainer). Use it as approved; edit only for light fit to the surface, and keep the honest limits (audio, iCloud after develop, the encrypted original during review) intact — they are the point. ("Develop" is the app's word for committing a safe photo into Apple Photos — the founder-ruled term; the public copy below uses it in that sense, matching the app's "Develop" action.)

### What happens to a video or Live Photo you take

When you take a photo, myClick hides the faces that aren't yours the instant you tap — the original is never written to your phone in a form anyone could read. That holds for everything myClick develops — a photo, a clip, a Live Photo, an imported shoot.

Video and Live Photos differ in one way, and we want to be straight about it: we can't hide faces as you film. Doing it live, on a moving clip, would cook your phone and wreck the video. So we don't. Instead:

- Your clip records at full quality, exactly like your normal camera.
- It goes straight into a locked space on your phone — not your camera roll, not iCloud. A private, encrypted area only myClick can open, and only while your phone is unlocked and open in front of you.
- In the background — when your phone is cool and you're not still filming — myClick hides the unrecognised faces, carefully, across the whole clip, so nobody flickers into view for even a frame.
- You review the hidden version on the Light Table. Nothing reaches your real photos until you develop it yourself.
- When you develop it, the safe version goes to your photos and the untouched original is destroyed — the key is thrown away, the bytes are gone.

**What we're straight about:**

- We hide faces, not voices. A few seconds of sound might catch a name — we don't strip that.
- Once you develop it, it's a normal photo; it syncs to iCloud like any other. So the review step is where your protection lives — that's the moment that matters.
- The untouched original only exists (encrypted) while the clip is on your Light Table, so you can fix a missed face. Develop it or throw it away and it's gone — no vault of raw footage piling up on your phone.

---

## 8. Public promise — a group's name, and what we can read

Founder decision, 2026-08-18, recorded in [ADR-0063](adr/0063-managing-clicks-from-the-organisation-console.md) Decision 1. **A Click's name may be server-visible.** A Click created or renamed from a surface that supplies a name in readable form — the Organisation web console — has a readable name, and myClick can read it. The reasoning, in the founder's framing: the mission is to protect children's faces from public access, not to protect the name of the thing that manages them; and once a Click can be created from a web page, the naming of it was implicitly outside the encryption promise anyway.

This changes what we may say in public. It changes nothing about photographs, faces, or people's names.

### The approved sentence

Use this, or a light fit of it, wherever the product explains what we can read:

> *We can read the name of a group that was named from the web console. We cannot read the photographs, the faces, or who is in the group by name — and a group named on a phone keeps its name sealed, as it always has.*

Three rules that follow from it, and hold everywhere:

1. **Scope every "we can't read" claim to the thing it is about.** *"We never see the face data unencrypted"* is true and stays. *"Our servers hold only ciphertext"* is not true any more and must not be written. The fix is always the same one this guide already teaches in §4 — be more specific, not more reassuring.
2. **Never say "names" unqualified.** Say *a person's name*, *a member's name*, or *a group's name* — they are three different things with three different answers now. Person and member names are sealed and stay sealed.
3. **Say the forward-only part out loud.** A group named on a phone before this existed keeps its sealed name and cannot be given a readable one, because we have never held the key. An administrator whose existing groups show up unnamed in the console is seeing the product work correctly, and the copy has to say so before they file a ticket.

### The phrase to retire, and why

**"Our servers hold only ciphertext"** — retired 2026-08-18. It was an unqualified claim about everything, and one readable field makes it false. Replace it with the specific version: *our servers hold only ciphertext of your biometrics and your photos.* The glossary already scopes it correctly at the word *ciphertext*; copy should match the glossary rather than the older slogan.

Related, and to be watched rather than retired: the product-level tagline **"On-device, end-to-end encrypted."** It is still fair — the photos and the biometrics genuinely are — but it is now the sentence most likely to be quoted back at us, so it should never appear on the same surface as an unqualified claim about names.

### Where the console must say it

The disclosure is not a footnote in a policy. It belongs at the two moments an administrator meets it:

- **At the point of typing.** When an administrator names a Click from the console, the screen says we can read what is typed there.
- **At the point of the blank.** When an administrator opens the console and finds existing Clicks unnamed, the screen says why — we have never held the key that would let us read those names, and the way to give one a name is to rename it here.

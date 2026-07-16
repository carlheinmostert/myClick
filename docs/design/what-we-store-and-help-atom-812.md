# "What we store" delta and the legal Help atom — decision record (#812)

From slice 780-1 (issue #812, migration 0078): the Click's immutable purpose set. Two things here —
a one-line addition to the "what we store" claim, and a decision record on whether this slice flips
any lawful-basis row in the legal Help atom from planned to live.

The short version: **the one-liner lands; no Help atom row flips.**

## Table of Contents

1. [The "what we store" one-line delta](#the-what-we-store-one-line-delta)
2. [Where it goes — no standalone page exists yet](#where-it-goes--no-standalone-page-exists-yet)
3. [Decision — no legal Help atom rows flip planned to live](#decision--no-legal-help-atom-rows-flip-planned-to-live)
4. [What would make them flip](#what-would-make-them-flip)

---

## The "what we store" one-line delta

```
**A Click's purpose set** — up to four fixed, opaque tokens saying what the group takes photos for (Group Stream, Internal publication, Public, External). No names, nothing per-child. It's written once when the Click is made and can never be changed.
```

## Where it goes — no standalone page exists yet

There is no standalone "what we store" page in any of the three repos. It is a planned marketing
asset — CLAUDE.md and the founding brief both reference it ("The 'What we store' public page is a
marketing asset *because* the list is so short"), but it has not been written.

Its live equivalent today is `PROTOCOL.md` §5.1 "What the server holds", in the public
`myclick-protocol` repo. The §5.1 bullet drafted in `PROTOCOL-note-812-purpose-set.md` covers the
same fact in that document's register, so the claim is honest on the surface that exists now. The
one-liner above is the plain-English form to carry onto the public page when it gets written.

## Decision — no legal Help atom rows flip planned to live

Atom: `/Users/chm/dev/myclick-help/atoms/myclick-and-the-law-on-childrens-photos.md`.

**No rows flip. None of them. It would be wrong to move any of them now.**

| Row | Claim | Verdict |
|-----|-------|---------|
| 32 | "Consent is captured per publication purpose (public and press default off), not a blanket yes." | Stays **planned** |
| 33 | "Those purposes are enforced at the two points we control — develop and the Stream." | Stays **planned** |
| 87 | "Consent is captured per publication purpose, and a photo only develops or publishes for the purposes its subjects consented to." | Stays **planned** |

The reasoning, in full:

- **Row 32** needs the purposes screen (#817) and the purpose-to-opt-in mapping. Today no user can
  declare a purpose — every Click is created with an empty set — so no consent is captured per
  purpose. The claim would be false.
- **Row 33** needs both enforcement gates (the Stream gate and the develop/export gate), which are
  later slices. Nothing reads a purpose and nothing enforces one. The claim would be false.
- **Row 87** is the same as 32 and 33 combined, and fails for the same reasons.

This slice is the foundation those rows will eventually stand on: a Click can now *hold* a purpose
set, the set is genuinely immutable (enforced at the table, verified by trigger-depth measurement,
not by convention), and `get_click_purposes` — the read-back that the About declaration and both
gates will consume — exists and is member-gated. But the slice is invisible to a user. No purpose
can be declared, no gate reads one, and no user-facing behaviour changed at all. Every claim in
those rows is still aspirational.

Flipping a lawful-basis row before the behaviour is real is exactly the failure mode the
`Subject to → planned` marker exists to prevent. The atom's own framing is that **planned** marks
work that is "planned and tracked, but not built yet" — which is precisely this slice's status from
a user's point of view.

Not this slice's rows, for completeness: row 31 (guardian binding) belongs to #813; row 140 (parent
data view) belongs to #783.

## What would make them flip

Rows 32, 33 and 87 flip together when the last #780 slice lands — that is, when all of the
following are true:

1. An admin can actually choose a purpose set at Click creation (#817, the purposes screen).
2. The Stream gate enforces `group_stream` plus the child's `distribute` opt-in.
3. The develop/export gate enforces the declared target export purpose, obscuring any child whose
   Click did not state it.

Until all three ship, the rows stay planned. The flip is the closing act of #780, not a step along
the way.

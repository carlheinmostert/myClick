# Sequencing decision — does #813 (structured names) block the school admin-match slices (#818/#819)?

A scoping decision record, produced while building slice 781-1 (#813). It answers one question: what
do the school admin-match slices actually need from structured names, and what did #813 deliberately
**not** deliver?

**Short answer: #818/#819 are not blocked, and are mostly unblocked by #813.**

Source of truth for the reasoning: `docs/design/guardian-binding-spec.md` §5.1, §5.2, §5.3.

## Table of Contents

1. [The direct answer](#the-direct-answer)
2. [Why the member's surname is not readable by an admin](#why-the-members-surname-is-not-readable-by-an-admin)
3. [Why that is probably fine — the binding is the email, not the name](#why-that-is-probably-fine--the-binding-is-the-email-not-the-name)
4. [The follow-on, if a member's surname is wanted beside their email](#the-follow-on-if-a-members-surname-is-wanted-beside-their-email)

---

## The direct answer

**They are not blocked, and mostly unblocked by this slice.**

- **Child surnames: delivered.** A school admin is a Click member, so `list_click_recognised_people` now
  returns the child's `first_name_ciphertext` / `surname_ciphertext`, decryptable via the group→content-key
  wrap they already hold. Five Sallys are distinguishable today.
- **Member/guardian surnames: NOT delivered.** `account.first_name_ciphertext` / `surname_ciphertext` are
  sealed under the account's **vault key** — readable only by that account, *never* by an admin. The
  admin-visible member name is `membership.member_name_ciphertext` (group-key, 0027), which I deliberately
  left as a single blob.
- **Probably fine:** per spec §5.1/§5.2 the binding is the **verified-email match**, not a name match —
  names are the human disambiguator. So #818/#819 can build the email-match view now.
- **If they want the member's surname beside their email**, that's a small follow-on they should own:
  structured `membership.member_name_ciphertext` (+ re-seal on group-key rotation, PROTOCOL §6.4) and a
  first/surname Settings field. Worth deciding when you scope #818.

---

## Why the member's surname is not readable by an admin

This is a crypto-audience fact, not an oversight. An account's name has four audiences, each sealed under
the key that audience already holds (PROTOCOL.md §5.6):

| Name | Sealed under | Who can read it | Structured by #813? |
|------|--------------|-----------------|---------------------|
| `person.first_name_ciphertext` / `surname_ciphertext` (the child) | the **person's content key** | the guardian (vault wrap) **and any Click member** (`.group` wrap) — so a school admin **can** | **Yes** |
| `account.first_name_ciphertext` / `surname_ciphertext` (the guardian) | the **account's vault key** | **only that account**, across its own devices | Yes — but admin-invisible by construction |
| `membership.member_name_ciphertext` (the guardian, per Click) | that **Click's group key** | every co-member, **including the admin** | **No — left as a single blob** |

So the one member-name surface an admin *can* read is `membership.member_name_ciphertext`, and that is
exactly the one #813 did not restructure. Adding structure to the account's vault-key name does not help an
admin, because no admin can open it.

**Two further gaps, stated honestly**, both deliberate and both belonging to whoever scopes #818:

1. There is **no capture surface** for the account holder's structured name. The "Your name" field in
   Settings is one free-text box. Splitting it into first + surname would mean **guessing** where a
   person's surname starts, and we will not guess at someone's own name. The columns and the
   `set_my_display_name(name, first?, surname?)` RPC are ready; nothing writes them yet, and `nil` means
   "leave unchanged" server-side, so nothing can be clobbered later.
2. The two group-key-sealed name forms are **rotation-bound**: PROTOCOL §6.4 requires re-sealing them under
   a new group-key version. Structuring `member_name_ciphertext` inherits that obligation (the person and
   account structured names do **not** — they are content-key / vault-key bound, so #813 added no rotation
   work).

---

## Why that is probably fine — the binding is the email, not the name

From the guardian-binding spec, §5.1:

> A unique link only proves "*some* account redeemed the link we sent" — and a link is forwardable. The
> verified email is stronger: the account holder has already proven, through our own auth, that they control
> that email.

And §5.2: myClick surfaces, to the admin, each member's **verified account email** alongside **the children
they guard**; the school matches those emails against its own enrolment records. The match happens on the
school's side.

So the load-bearing join for #818/#819 is **email ↔ school roster**. Names are not the binding — §5.3 is
explicit that structured names exist so an admin can **find and disambiguate** a person in a large Click
("five Sallys in a 300-child roster are indistinguishable"), not to prove guardianship.

That disambiguation problem is at its worst for **children** (a 300-child roster), and children's surnames
are delivered. The member list is smaller and is already keyed by a unique, verified email. Hence: build the
email-match view now.

---

## The follow-on, if a member's surname is wanted beside their email

Scoped small, and owned by #818/#819 rather than back-ported into #813:

1. **Migration** — add `membership.member_first_name_ciphertext` / `member_surname_ciphertext` (group-key
   sealed, mirroring `member_name_ciphertext`, 0027); drop+recreate `set_member_name` and
   `list_click_members` with trailing defaulted params (the 0023 precedent, as 0079 did).
2. **Rotation** — extend the §6.4 re-seal to the new pair (`ProfileNameModel.fanOutMemberName` /
   `reconcileMemberName` are the existing seams; the group-key rotation reseal is migration 0031).
3. **Capture** — a first/surname field in Settings' "Your name". This is the design call: two fields, or one
   field plus an explicit surname. Do **not** auto-split an existing display name.
4. **PROTOCOL.md** — extend the §5.6 append (see `PROTOCOL-note-813-structured-names.md`) to note that the
   group-key-sealed member name is now structured and therefore rotation-bound.

**Standing hazard to respect when doing (1):** rebuild each dropped function from its **latest** version, not
the migration that introduced it. `list_click_members` is latest in **0052** (it added `receive_scope`), not
0027. Rebuilding from 0027 would silently drop that column — the same class of bug that would have re-opened
the 0024 plaintext-Click-name leak in this slice.

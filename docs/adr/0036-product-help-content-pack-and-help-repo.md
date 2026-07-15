# ADR 0036 — Product Help: dedicated help repo + versioned content pack

*Status: Accepted (2026-07-09). Workline AB (`feat/mobile-web-friendly-product-guide`).*

## Table of contents

1. [Context](#1-context)
2. [Decision](#2-decision)
3. [Alternatives considered](#3-alternatives-considered)
4. [Consequences](#4-consequences)

## 1. Context

People will need to *read* how myClick works — the app is not fully self-explanatory — from different viewpoints (photographing, receiving streams, running a Click, looking after people, getting oriented, school / institutional). Help must also be **context-sensitive** (where you are in the product) and **role-aware** without hard-gating content behind a single persona.

The same knowledge must serve:

1. A browsable Help surface on the web (`myclick.camera/help/`)
2. Contextual entry points in the app later (Global Help + screen-local “?”)
3. The planned in-app Assistant (#342) as a **derived consumer**, not a second corpus

Internal engineering docs (founding brief, ADRs, wave board) must never be the Assistant’s reading room. Isolation has to be structural.

## 2. Decision

### Corpus and isolation

- Author **all** user-facing Help prose in a dedicated private repo: **`myclick-help`** (public later when the corpus is not hollow).
- Shape: **atomic cards** (markdown + YAML frontmatter) composed into **hubs** and **articles**.
- Tags on every atom: `hubs`, `screens` (stable product surface ids), `roles`, `intents`.
- Six hubs, in teaching order: Getting oriented → Photographing → Looking after people → Running a Click → Receiving streams → **School / institutional** (overlay; includes the teacher-photographer → parents differentiator).
- Boundary: product how-to + short honest limits. Legal (Privacy / ToS / DPA) stays on dedicated pages; no internal docs in the corpus.
- The Assistant (#342) is allowlisted to `myclick-help` and/or the published pack — **never** the private `myClick` tree.

### Distribution

- Build a **versioned content pack** (atoms + resolved compositions + manifest + retrieval aids). The pack is the only runtime dependency for app, web, and (later) Assistant retrieval.
- Host Help UI + packs on **`myclick.camera/help/`** (and `/help/pack/…`). Do not disturb `/.well-known/` or `/join`.
- App (when wired) fetches the pack and caches it; ships a **fallback pack** in the binary for offline / first launch.
- Publish path: skill opens a **PR**; **CI publishes on merge** only.

### Experience

- Entry points: Global Help + screen-local “?” + hub chooser. Soft empty-state tips later.
- Role UX: **screen-first soft ranking** + a primary role for that screen + “Also see…” — never hard-gate by persona.
- Interactivity: guided reading **plus** interactive whiteboard diagrams (tap hotspot → atom). Hotspots live in **diagram frontmatter** (`regionId → atomId`), not buried only in SVG path soup.
- Media: whiteboard SVG diagrams by default (lo-fi hand-drawn teaching style; skill `help-whiteboard-diagram`); screenshots sparingly with rot metadata.
- Formatting: semantic HTML from markdown + thin **theme tokens** (`help-theme.css`) so brand can restyle without rewriting atoms.

### Skills

- **`help-author-publish`** lives in `myclick-help`: edit corpus, validate, open PR; CI builds/deploys.
- **`help-whiteboard-diagram`** lives in `myclick-help` (copied from the AB worktree lock): create/redraw diagrams.

Full pack schema, hub topic maps, screen/role enums, and theme live in `myclick-help` (contract). This ADR is the short pointer engineers and #342 should find inside `myClick`.

## 3. Alternatives considered

- **Help corpus inside `myClick/docs/`.** Rejected: mixes user-facing knowledge with internal canon; weak Assistant isolation.
- **CMS / Notion outside git.** Rejected: fights open-source posture, copy-guide discipline, and skill-driven updates.
- **App-bundled docs only (no remote pack).** Rejected: every Help fix waits on an App Store build.
- **Separate bot KB from human Help.** Rejected: will drift within a month; Assistant derives from the same pack later.
- **Hard persona profiles.** Rejected: people wear several hats; soft-rank instead.

## 4. Consequences

- New standing repo `myclick-help` and a publish pipeline to `myclick.camera/help/`.
- In-app Help shell and screen “?” are **follow-on** features once the pack URL is stable; they consume the pack, they do not own prose.
- #342 Assistant grounding is unblocked in principle; KB authoring is this corpus, not a third wiki.
- Brand sprint can retokenize Help chrome and whiteboard SVG variables without a content rewrite.
- `myclick-help` stays private until the first full corpus + Help UI are fit for school-facing eyes; then flip public.

## Amendment 2026-07-15 — plain-English legal duties may live as Help atoms

The original isolation posture (recorded in the myclick-help ARCHITECTURE.md isolation table) held that legal pages — Privacy Policy, Terms, DPA — link out and are never duplicated as atoms. That is refined: a plain-English **explanation** of a school's legal duties for photographing children now lives in Help as atoms, under a new `legal` hub titled "Your rights & the law", anchored by the atom `myclick-and-the-law-on-childrens-photos` (a POPIA/GDPR obligation map) plus supporting atoms (deletion/crypto-shred, stream retention, provenance, open-source posture, the DPA). What still links out and is NOT reproduced: the **binding** legal instruments themselves (the signed Privacy Policy, Terms, and school DPA). The full contract change is in the myclick-help repo (ARCHITECTURE.md isolation table + the new hub), on branch `feat/legal-hub-childrens-photos` / PR #79. The Help corpus stays user-facing product Help; it is an explanation, never a substitute for the binding documents.

# Workline stacks — backup

## Table of contents

- [What this is](#what-this-is)
- [Why it exists](#why-it-exists)
- [Status](#status)

## What this is

One JSON file per workline, mirroring the live stacks that the `wb-session-*`
skills read and write at
`~/.claude/projects/-Users-chm-dev-myClick/stacks/<branch>.json`.

Each file holds that workline's **requirements** — the stack items: their text,
type, state, confidence, and open gaps.

## Why it exists

Until 2026-07-17 the stacks existed **only** on Carl's Mac. Nothing was tracked
in git and nothing was on the server. A disk failure would have taken every
requirement, confidence score and recorded decision across every live workline
with it, with no copy anywhere.

This directory closes that hole. It is a **backup**, committed as-is.

## Status

**Backup only — the local files remain authoritative for now.** The tooling does
not yet read from here, so these copies can go stale between refreshes.

Carl's decision of 2026-07-17 makes the stack a first-class persistent store:
the board row becomes a thin spine (label, branch, base, target, worktree,
build), requirements hang off the row one-to-many, and **tests hang off their
requirement** rather than off the board. That rebuild is gated and will make
this directory authoritative rather than a mirror. Until then, treat a file here
as a snapshot, not the source of truth.

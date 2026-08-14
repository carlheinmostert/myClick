# Ring surface transition — triangular channel rotation (handover to a local build session)

## Table of Contents

1. [Why this handover exists](#why-this-handover-exists)
2. [What was built](#what-was-built)
3. [The model](#the-model)
4. [Decisions Carl already made](#decisions-carl-already-made)
5. [What has NOT happened](#what-has-not-happened)
6. [How to build it](#how-to-build-it)
7. [Device test list](#device-test-list)
8. [Where to look when it breaks](#where-to-look-when-it-breaks)
9. [Open threads](#open-threads)

---

## Why this handover exists

The work was done in a Claude Code cloud session, which has **no Swift toolchain and no Xcode**. None of it has been compiled. The cloud container's git proxy also **rejects tag pushes**, so the `deploy-staging-*` tag that triggers a build could not be pushed from there. Both of those need a local session on the machine with the runner.

Everything is committed and pushed. The only thing outstanding is the build.

- **Branch:** `claude/ui-surface-transition-animation-bcf5x4`
- **Base:** `integ/post-2217-wave` (Carl's instruction — do **not** merge it there yet)
- **PR:** [#1056](https://github.com/carlheinmostert/myClick/pull/1056), draft
- **Tip at handover:** `c91aef01`

## What was built

A replacement for the horizontal slide between Camera, Stream and Light Table. Five commits:

| Commit | What |
| --- | --- |
| `20d2087e` | The triangular channel and the 120-degree turn |
| `695698a5` | Camera freeze held by explicit state (fixes a `withAnimation` state-jump bug) |
| `41d8dda6` | Veils — every wall wears a cached still, dissolving into live |
| `4707bd8e` | Finger-turn: drag the channel from an edge strip |
| `c91aef01` | Drag strip mounted on the Light Table too |

All of it is behind the **`-RingRotate`** launch arg, DEBUG only. Release and the default launch keep the shipped slide. `RingNavShell` itself carried exactly this posture under `-RingNav` before it became the default.

## The model

Carl's description, which the geometry implements literally: each surface is a rectangle hinged to its neighbours along its vertical edges. Seen from above the three form an equilateral triangular channel around a centre rod. The glass is a fixed window; changing surface turns the channel until the next wall slots in.

For a channel whose side is the glass width `W`, each wall sits at the apothem `0.2887 x W` from the rod. Walls render flat and rotate about an anchor pushed that far behind their own centre (`rotation3DEffect(anchorZ:)`), so all three share one axis with no per-face translation to keep in sync.

An interactive reference model of the geometry, agreed before the code was written:
https://claude.ai/code/artifact/2b8a0f73-94a7-4f74-9bd9-737c404bc690

**A triangle closes, so every wall touches both others.** The old Stream/Light Table "wrap" stops being a shortcut and becomes an ordinary one-step edge. That fell out of the model rather than being designed.

**Nothing turns live.** Every wall wears a still for the whole rotation and dissolves into its live view once the channel seats. This was Carl's call and it is the load-bearing simplification: a turn puts two surfaces on screen at once, which is what collapsed the Stream to a column in build 948 and letterboxed the camera in 954. With stills up, whether a covered live surface lays itself out correctly no longer changes what anyone sees. The live views stay mounted underneath so their cost is paid during the turn rather than at the landing — remounting `LightTableView` on arrival is the stutter this area has been fighting.

The camera is deliberately **not** screenshotted. `drawHierarchy` returns black over a hardware video preview layer, which is why the shipped freeze is built from `model.displayImage`. The camera keeps that; only Stream and Light Table are captured, on departure, while they still fill the glass.

## Decisions Carl already made

Do not relitigate these without him:

- **Fold sharpness: keep it.** Both walls sit 60 degrees off the glass at mid-turn. `RingRotation.perspective = 0.72` is the dial if it ever needs softening — higher is more theatrical, lower flattens toward the old slide.
- **All three walls turn**, camera included. The alternative (camera holds still as the ground) was considered and rejected as not being the channel he drew.
- **Both taps and drag.** Bean taps kept; the edge drag D4 removed is revived, reworked to turn the rod rather than slide a panel.
- **Drag on all three surfaces, Light Table included** — made knowing the cost (below).
- **Reduced motion cross-fades**, does not spin.
- **The Light Table's filmstrip entrance is dropped.** "The filmstrip should just be there, otherwise it is too much." `instantActivation` lights the room and seats the film on the first painted frame, with no warm-up beat and no reel thrown in from off-screen right. This also takes beat 2's `asyncAfter` off the open path, which is where the open used to stutter — and is what pays for the Light Table being animated into at all, rather than cut to as it is today.

## What has NOT happened

State this plainly to anyone picking this up:

- **Nothing has been compiled.** No toolchain in the cloud container.
- **CI has not compiled it either.** The three green checks on #1056 are SQL tests, Help contract and Function redefinition diff. `Build & test (iOS simulator)` only runs on PRs to `staging` and `main`, and this PR targets an integration branch, so it never fired. **Green CI on #1056 says nothing about whether this builds.**
- No device run, no simulator run, no screenshots.

## How to build it

`beta_dev` has **no** branch gate — the Fastfile comment says explicitly that the dev track ships from staging or feature branches, unlike production `beta` which is pinned to `main`. So a branch build is a supported path.

The deploy workflow checks out `github.ref_name`, so tagging the branch tip builds that code.

```bash
git fetch origin
git tag deploy-staging-2026-08-01-1 origin/claude/ui-surface-transition-animation-bcf5x4
git push origin refs/tags/deploy-staging-2026-08-01-1
```

Before pushing:

- **The `chm-mac-mini` runner must be awake**, or the job queues.
- Expect the archive step to be the **first compile**. Swift errors surface there.
- It ships to the shared **myClick-dev** TestFlight and consumes a build number.

Cheaper alternative if you would rather not spend a runner slot discovering a compile error: retarget #1056 at `staging` (do not merge). That fires `Build & test (iOS simulator)` on a GitHub-hosted runner — full compile and test verdict, nothing uploaded, base change reversible in a click.

Delete the deploy tag afterwards, per the CI playbook.

## Device test list

Launch with `-RingRotate`. Everything below is new behaviour; without the arg the app must be unchanged.

1. **Default launch is untouched.** Launch normally, no arg. Surfaces still slide horizontally exactly as before. This is the regression check that matters most.
2. **Camera comes back after a turn.** With the arg, turn Camera to Stream and back. The live camera fills the glass, not a letterboxed column. **This is the highest-risk item** — see below.
3. **The turn reads as a channel.** Tap the right bean from Camera. The Light Table swings in around a rod rather than sliding across.
4. **Stream to Light Table is one step**, not a sweep through the camera.
5. **Light Table arrives already set.** No warm-up beat, no reel thrown in from the right. The strip is simply there as the wall arrives.
6. **Light Table entry no longer stutters.** It is animated now, not cut. Compare against the current build's hard cut.
7. **Drag turns the channel.** From Camera, drag from either screen edge. The wall tracks your thumb. Release past about a third of a turn (or flick) commits; short of that it rocks back.
8. **Drag works from the Light Table too**, and — the thing to watch — **scrub film hard near both edges**. The outer 32pt each side now turns the channel instead of paging film. Check nothing feels stolen.
9. **Beans still work everywhere**, including a stationary tap inside the drag strip.
10. **Reduced motion.** Turn the system setting on. Surfaces cross-fade; nothing spins.

## Where to look when it breaks

- **Camera letterboxed after a turn settles** — `RingNavShell.rotatingBody`, the `.frame(width:height:)` pin on the wall container. `ViewfinderView` now sits inside a sized box, where on the shipped path it is the unconstrained root, and "ViewfinderView in a sized box" is the shape that letterboxed it on five earlier attempts. The pin is to its own natural full-bleed size so it should be inert. If it is not: drop the `.frame` and let the camera size the stack. Any collapse *during* a turn is invisible behind the veil, so this only shows after landing.
- **Light Table still stutters on entry** — `LightTableOpenTrace` is already wired through this exact path. Read the checkpoints; the glass-freeze / preview-pause / deferred-camera-stop ceremony is untouched and still runs.
- **A wall shows a tilted or half-turned still** — the capture fired mid-rotation. `turnChannel` skips its capture when veils are already up specifically to prevent this on the drag-commit handover; check that guard.
- **No dissolve, stills snap away** — the `wallVeil` / `veilMounted` split. `wallVeil` is animated opacity; `veilMounted` is the mount gate. Collapsing them into one breaks the dissolve, because `withAnimation` assigns state its destination immediately and only renders the interpolation. This bug was hit twice in different forms during the build.
- **Filmstrip feels stolen near the edges** — `stripsLive`, one line back to `surface != .lightTable`.

## Open threads

- **Do not merge to `integ/post-2217-wave`.** Carl was explicit. #1056 is a draft and will not merge on its own.
- The **`app-shell` and `light-table-editing` Help contracts** are not updated. That is correct while the rotation is dev-gated — #1056 carries a `help-impact: none` exemption saying so. **Whatever change flips this on by default owns those contracts.**
- This work was never registered as a wave on the board. The cloud session could not reach the docs worktree on `main`.

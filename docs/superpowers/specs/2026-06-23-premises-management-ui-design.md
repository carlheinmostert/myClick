# Premises management UI — design (Slice 5)

> The admin-facing surface to author where a Click recognises: an address-search + polygon-draw map editor for permanent and time-bounded event premises. The premises backend, the CRUD RPCs, and the on-device point-in-polygon evaluator already exist and are fail-closed — this slice is only the UI that calls them.

## Table of contents

1. [What this is and why](#what-this-is-and-why)
2. [What's already built vs new](#whats-already-built-vs-new)
3. [Decisions](#decisions)
4. [The editor](#the-editor)
5. [Where it attaches](#where-it-attaches)
6. [Event premises](#event-premises)
7. [Unrestricted scope](#unrestricted-scope)
8. [Privacy posture and fail-closed](#privacy-posture-and-fail-closed)
9. [Components](#components)
10. [Testing](#testing)
11. [Deferred and out of scope](#deferred-and-out-of-scope)

---

## What this is and why

A Click's **premises** are polygons on a map that scope *where* its recognition is active. They are how the 800-parent school Click stays safe: recognition only fires inside the school grounds (and inside time-bounded event premises for off-site shoots). The on-device evaluator that gates recognition by the photographer's location is already built and proven; what's missing is the way an admin actually *creates and edits* those polygons. This slice is that management UI — entirely client-side, calling RPCs that already exist.

## What's already built vs new

**Already built (do not rebuild):**
- **Backend:** one `premises` table (`kind` = permanent | event, `polygon` jsonb GeoJSON, nullable `start_at`/`end_at` window with CHECK constraints) + an `event_exclusion` table (per-child opt-out). Seven RPCs, all SECURITY DEFINER, admin-gated CRUD + guardian-gated exclusion: `list_my_premises`, `add_premises`, `add_event_premises`, `extend_event`, `update_premises`, `delete_premises`, `event_exclude_person`. (Migrations 0003/0008/0021.)
- **Client data layer:** `PremisesRow`, `PremisesKind`, `GeoJSONPolygon`, the param types, and `ApiClient.listMyPremises/addPremises/addEventPremises/extendEvent/updatePremises/deletePremises/eventExcludePerson` (ApiTypes.swift / ApiClient.swift "Family 5"). **Zero UI callers today.**
- **On-device evaluation:** `PremisesEvaluator` (pure, unit-tested point-in-polygon + event-window, fail-closed) and `BackendRosterProvider`'s scope resolution (premises-read-failure → `premisesUnavailable`, no-premises Click → always-applicable-with-warning, premises-gated Click → applicable only when the location fix is inside an active polygon).

**New (this slice):** only the management UI — an address-search + polygon-draw map editor, the per-Click "Places" section it lives in, the event-window controls, and the unrestricted-scope confirmation. No new RPC, no schema change, no migration.

## Decisions

- **Editor = address search + polygon draw** (Carl): a search field locates/centres the map on the venue, then the admin traces the boundary as a polygon (tap to add vertices, drag to adjust). Emits the existing `GeoJSONPolygon` (`[[[lon, lat], ...]]`, exterior ring, GeoJSON lon/lat axis order) so it round-trips through the RPCs and `PremisesEvaluator` unchanged.
- **Both permanent and event premises this slice** (Carl): admin authoring of permanent premises *and* time-bounded event premises (start/end window + extend).
- **Parent per-event opt-out + notification delivery: deferred.** Building the per-child toggle now would be a dead control — `event_exclusion` rows aren't read on-device yet (no enforcement) and APNs delivery is unbuilt. The admin-authored *notification-copy field* on an event is captured (so it's ready), but sending + the parent opt-out screen land with the notifications/APNs work.
- **Monochrome over standard tiles:** the map uses Apple's standard tiles (colour by nature); *our* overlay — the polygon fill/stroke, vertex handles, and controls — stays monochrome/single-accent per the house rule.
- **Never-blank-forms:** adding a place mints a premises immediately with a default label and a small starter polygon at the current location, opens the editor, and the label is an inline dashed-underline field that auto-commits via `updatePremises` — no blank form, no Save button, matching the Click-rename pattern.

## The editor

A net-new `PremisesEditorView` (the app has no existing MapKit UI):

- **Locate:** an address search (`MKLocalSearchCompleter`) above/over the map; choosing a result recentres the map. Optional — the admin can also just pan/zoom.
- **Draw:** a SwiftUI `Map` with a polygon overlay. Tapping the map adds a vertex; dragging a vertex handle moves it; a vertex can be removed. The working polygon renders as a monochrome overlay. The view converts the on-screen coordinates to/from `GeoJSONPolygon` (lon/lat, exterior ring first).
- **Persist:** auto-commit on edit — a new place calls `addPremises`/`addEventPremises` on mint; subsequent geometry edits call `updatePremises(polygon:)`; the label edits call `updatePremises(label:)`. No explicit Save.
- **Starter geometry:** on mint, a small default polygon (a ~150 m square/circle approximated as a polygon) centred on the current location or the searched address, so the editor never opens on an empty map.

The drag-to-refine *feel* is device-truth (the simulator's synthetic drag emits no intermediate moves); the search, recentre, vertex placement, GeoJSON round-trip, and RPC wiring are sim- and unit-verifiable.

## Where it attaches

A new admin-only **"Places"** section in `ClickDetailView.swift`, alongside the existing `if isAdmin { ... }` governance sections (pending members/approvals, invite), inside the `if !isFamily` guard (a family Click has no premises concept). It lists the Click's `PremisesRow`s (permanent + event, each with its label, kind, and — for events — its window), each opening the editor; an "Add a place" / "Add an event" affordance mints a new one. CRUD is gated by `isAdmin` exactly like the existing sections.

## Event premises

An event premises is the same polygon plus a `start_at`/`end_at` window (the off-site-shoot model: the Click's recognition travels to a venue for a bounded time, then auto-reverts). Authoring this slice:
- "Add an event" mints an event premises (default window e.g. today 08:00–18:00) via `add_event_premises`, then opens the same editor with start/end date-time pickers and a notification-copy text field (templated default, admin-editable — captured for the future send).
- An existing event can be extended (`extend_event`) and edited/deleted like a permanent one.
- Expired events auto-drop from recognition via the already-built `isEventActive` window check (no client cleanup needed).

The parent notification *send* and the per-child opt-out screen are **not** in this slice (see Deferred).

## Unrestricted scope

A Click with **zero** premises recognises everywhere, always — there is no flag, it's simply the absence of premises rows, and the resolver already treats it as always-applicable. Because that is the riskiest configuration for a school Click, the Places section states it plainly ("This Click recognises everywhere, with no place limit") and requires an **explicit confirmation gesture** to leave a Click premises-less (or to delete the last premises). Monochrome, plain copy, no alarm-red — consistent with the brand's honest-about-limits voice.

## Privacy posture and fail-closed

- **No new server data-flow:** the slice only calls the seven existing premises RPCs. Polygons are stored as they are today (jsonb GeoJSON, plaintext in v1 per the existing schema — encryption is a separate, already-noted v2 concern, out of scope here).
- **Fail-closed is already enforced upstream and unchanged:** a premises-read failure yields `premisesUnavailable` (no Click applicable), a premises-gated Click with no location fix is not applicable, and an on-edge/degenerate polygon is handled safely by `PremisesEvaluator`. This slice doesn't touch that path; it only writes premises the evaluator then reads.
- The editor handles the location permission honestly (if location is unavailable, it still allows search-and-draw; it just can't centre on "here").

## Components

Small, focused units:
- **`PremisesEditorView`** — the map + search + polygon-draw surface; owns the working polygon and the address search; converts to/from `GeoJSONPolygon`; auto-commits via the RPCs.
- **A polygon ↔ GeoJSON helper** — pure conversion between the editor's coordinate list and `GeoJSONPolygon` (lon/lat order, ring closure), unit-tested independently of the view, round-tripping against `PremisesEvaluator`.
- **The "Places" section** in `ClickDetailView` — lists premises, mints new ones, gates on `isAdmin`/`!isFamily`, hosts the unrestricted-scope confirmation.
- **Event controls** — start/end pickers + notification-copy field, used by the editor for event premises.
- A small **premises view-model** if the detail view needs to load/refresh `list_my_premises` for the Click and reflect add/edit/delete.

## Testing

- Pure polygon ↔ GeoJSON conversion: a drawn vertex list round-trips to `GeoJSONPolygon` and back; lon/lat order correct; ring closed; a point known-inside/outside agrees with `PremisesEvaluator.isInside`.
- The starter-geometry mint produces a valid non-degenerate polygon `PremisesEvaluator` accepts.
- The "Places" section: admin sees it, non-admin/family does not (logic-level test of the gating).
- Unrestricted-scope: deleting the last premises requires the confirmation; a Click with no premises is reported as always-on.
- Sim-verify: the section renders, search recentres, a polygon can be placed and saved, and it appears back in the list (round-trip through the RPC against the staging backend).
- Device-verify (tomorrow): the drag-to-refine feel and the live-location centring.

## Deferred and out of scope

- **Parent per-event opt-out + notification delivery** — the per-child toggle screen and the APNs send. Blocked on on-device enforcement of `event_exclusion` (currently write-only) and the unbuilt APNs layer; lands with the notifications work. The admin notification-copy field is captured now so it's ready.
- **On-device enforcement of `event_exclusion`** — `list_my_premises` doesn't return exclusion rows and `PremisesEvaluator` has no exclusion input; closing that is part of the deferred opt-out work, not this slice.
- **Mode B import scope by photo timestamp vs event window** — surfaced during grounding: Mode B recognises against the importer's *current* context, not the photo's EXIF timestamp. This matches the decision already taken for Mode B (context comes from the importer, not the photo), so it is **not** a change here — noted only so it isn't rediscovered as a bug.
- **Polygon encryption (v2)**, precise-boundary ergonomics beyond the basic draw, and any list-screen premises hint — out of scope.

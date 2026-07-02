# Integration wave board

**Short name:** Wave board · **File:** `docs/engineering/integration-wave-board.md`

**Ask:** *Show the wave board* · *Update the wave board* · *Wave board: integ/light-table-wave-july — #573 B2 fail* · *Refresh wave board from GitHub* · *Close integ/light-table-wave-july*

One table below: each **integration branch** is a full-width header row; feature branches and device tests are rows underneath. Add a new integ block by copying the empty template at the bottom. Closed integ branches move to [History](#history).

**Status:** `Pending` · `Pass` · `Fail` · `Blocked` · `Deferred` · **On fail:** fix on feature branch → merge to that integ again ([workflow §13](git-pr-integration-workflow.md#13-device-test-failed-after-merge--fix-forward)).

---

## Wave board

<table>
<thead>
<tr>
<th>Label</th>
<th>Feature branch</th>
<th>Tier-1 PR</th>
<th>Into integ</th>
<th>Test</th>
<th>Status</th>
<th>Notes</th>
</tr>
</thead>
<tbody>

<tr>
<td colspan="7"><strong>integ/light-table-wave-july</strong> · wave <code>light-table-wave-july</code> · tip <code>132083fb</code> · staging base <code>3644fc43</code> · <em>On device test</em> · device build <em>(not set)</em> · Tier-2 PR <em>(not opened)</em> · install from <code>integ/light-table-wave-july</code></td>
</tr>
<tr>
<td>A</td>
<td><code>feat/light-table-layout-ratios</code></td>
<td><a href="https://github.com/carlheinmostert/myClick/pull/572">#572</a></td>
<td>Merged</td>
<td>A1 — Light Table five-band layout portrait + landscape</td>
<td>Pending</td>
<td></td>
</tr>
<tr>
<td>A</td>
<td><code>feat/light-table-layout-ratios</code></td>
<td><a href="https://github.com/carlheinmostert/myClick/pull/572">#572</a></td>
<td>Merged</td>
<td>A2 — Peanut handles full width on all surfaces</td>
<td>Pending</td>
<td>F14</td>
</tr>
<tr>
<td>A</td>
<td><code>feat/light-table-layout-ratios</code></td>
<td><a href="https://github.com/carlheinmostert/myClick/pull/572">#572</a></td>
<td>Merged</td>
<td>A3 — LT-3 publish picker; F6 Places Done</td>
<td>Pending</td>
<td></td>
</tr>
<tr>
<td>B</td>
<td><code>feat/light-table-streaming-destinations</code></td>
<td><a href="https://github.com/carlheinmostert/myClick/pull/573">#573</a></td>
<td>Merged</td>
<td>B1 — Matrix rain on streaming Clicks rows</td>
<td>Pending</td>
<td></td>
</tr>
<tr>
<td>B</td>
<td><code>feat/light-table-streaming-destinations</code></td>
<td><a href="https://github.com/carlheinmostert/myClick/pull/573">#573</a></td>
<td>Merged</td>
<td>B2 — Publish bands match streaming Clicks</td>
<td>Pending</td>
<td></td>
</tr>
<tr>
<td>S</td>
<td><em>(whole stack)</em></td>
<td>—</td>
<td>—</td>
<td>S1 — Launches; no crash on Camera / Stream / Light Table</td>
<td>Pending</td>
<td>smoke</td>
</tr>
<tr>
<td colspan="7"><em>Backlog Tier-1 → this integ:</em> none</td>
</tr>

<!-- Template — copy this block for the next integration branch:

<tr>
<td colspan="7"><strong>integ/</strong> · wave <code></code> · tip <code></code> · staging base <code></code> · <em>Stacking</em> · device build <em></em> · Tier-2 PR <em></em> · install from <code>integ/</code></td>
</tr>
<tr>
<td></td>
<td><code>feat/</code></td>
<td></td>
<td>Open / Merged</td>
<td></td>
<td>Pending</td>
<td></td>
</tr>
<tr>
<td colspan="7"><em>Backlog Tier-1 → this integ:</em> none</td>
</tr>

-->

</tbody>
</table>

**Last updated:** 2026-07-02

---

## History

| Integration branch | Wave id | Tier-2 PR | Closed | Outcome |
| --- | --- | --- | --- | --- |
| — | — | — | — | *(none yet)* |

When an integ lands on `staging`, cut its block from the table above and append a summary row here.

---

## Maintainer notes

- **New integ:** copy the HTML template in the table; fill the colspan header row, then feature + test rows.
- **New feature on an integ:** add rows under that integ's header (feature branch + one row per test from the Tier-1 PR).
- **Device feedback:** update Status + Notes on the matching row; name the integ if you have more than one.
- **Commit:** doc-only changes direct-to-`main`; run `python3 scripts/build-library.py` after `library.json` changes.

Related: [Git and PR workflow (two tiers)](git-pr-integration-workflow.md)

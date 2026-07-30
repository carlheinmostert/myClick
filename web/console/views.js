// Pure rendering. Every function returns an HTML string and touches no DOM, so
// the whole of it is testable under Node with no browser.
//
// EVERYTHING interpolated goes through escapeHtml. Organisation names are
// operator-supplied text today, and these same tables carry member email
// addresses in a later tranche -- so the escaping is not defensive habit, it is
// on the path of data an Organisation admin does not control.

export function escapeHtml(value) {
  if (value === null || value === undefined) return "";
  // Ampersand first: escaping it after the others would double-escape the
  // entities they produce.
  return String(value)
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&#39;");
}

export function renderOrganisationList(rows) {
  return rows
    .map(
      (r) => `<li><button type="button" data-organisation-id="${escapeHtml(r.organisation_id)}">
      <span class="name">${escapeHtml(r.name)}</span>
      <span class="meta">${escapeHtml(r.role)} &middot; ${escapeHtml(r.member_count)} members</span>
    </button></li>`,
    )
    .join("");
}

const PRODUCT_LABELS = { photographer: "Photographer", streaming: "Streaming" };

// viewerAccountId lets the caller's own seat read "You" instead of a raw id. It
// discloses nothing -- the browser already knows who it is signed in as. Every
// OTHER holder still shows as an id, because an Organisation has no readable
// name for its members and no email is reachable from an Organisation context.
// That gap closes when the member-email read ships, not here.
export function renderSeatRows(seats, viewerAccountId) {
  return seats
    .map((s, i) => {
      // An unrecognised product shows its raw label rather than a blank cell --
      // a new product added server-side should look odd, not invisible.
      const product = PRODUCT_LABELS[s.product] || s.product;
      let held;
      if (!s.assignee_id) {
        held = `<td class="spare">Spare</td>`;
      } else if (viewerAccountId && s.assignee_id === viewerAccountId) {
        // Guarded on viewerAccountId being truthy as well as equal: an
        // unassigned seat has a null assignee, and a signed-out or unknown
        // viewer has a null id, so a bare equality check would label an EMPTY
        // seat "You".
        held = `<td class="you">You</td>`;
      } else {
        held = `<td class="id">${escapeHtml(s.assignee_id)}</td>`;
      }
      return `<tr><td>${i + 1}</td><td>${escapeHtml(product)}</td>${held}</tr>`;
    })
    .join("");
}

export function renderFlowGauge(pool) {
  const allowance = Number(pool.allowance_gb) || 0;
  const consumed = Number(pool.consumed_gb) || 0;
  // A zero allowance is a real state before any seat is handed out -- the bundle
  // follows the seat that has been assigned, not the one that was bought. Guard
  // the division rather than letting NaN reach a style attribute.
  const raw = allowance > 0 ? (consumed / allowance) * 100 : 0;
  const percent = Math.max(0, Math.min(100, raw));
  // Remaining leads: it is the number an administrator can act on. Utilisation
  // comes back as a two-decimal numeric from the database and is not shown.
  return `<div class="big">${escapeHtml(pool.remaining_gb)} GB remaining</div>
    <div class="track"><div class="fill" style="width: ${percent}%"></div></div>
    <div class="nums">
      <span>${escapeHtml(pool.consumed_gb)} GB used of ${escapeHtml(pool.allowance_gb)} GB</span>
      <span>${escapeHtml(pool.period_start)} to ${escapeHtml(pool.period_end)}</span>
    </div>`;
}

export function renderNotice({ title, body }) {
  return `<div class="notice"><div class="mark">!</div><div>
      <strong>${escapeHtml(title)}</strong>
      <p>${escapeHtml(body)}</p>
    </div></div>`;
}

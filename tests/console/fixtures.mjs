// Row shapes as list_organisation_member_rows and get_organisation_dashboard
// actually return them, spelled out in full rather than as the two or three fields
// a given test happens to read.
//
// That is deliberate: a fixture carrying only the fields under test will not catch
// a renderer that quietly depends on a column the server does not send, and every
// one of these column names is a contract with a SQL file in the same commit. The
// names below were copied out of the two `returns table (...)` blocks.
//
// This file is NOT named *.test.mjs, so the glob the suite runs with does not try
// to execute it.

export const MEMBER = {
  row_kind: "member",
  account_id: "acc-1",
  invitation_id: null,
  address: "parent@greenfield.test",
  address_provenance: "snapshot",
  address_recorded_at: "2026-08-08T09:00:00Z",
  address_status: "on_record",
  role: "member",
  member_status: "active",
  joined_at: "2026-07-01T00:00:00Z",
  removed_at: null,
  invited_at: null,
  invitation_expiry: null,
  has_identity_key: true,
  licence_id: null,
  licence_product: null,
  extra_licence_count: 0,
  flow_bundled_gb: null,
  flow_consumed_gb: null,
  flow_pack_drawn_gb: null,
  flow_state: null,
  flow_exhausted_at: null,
  flow_grace_expires_at: null,
};

// A photographer inside their own 200 GB and drawing nothing from the shared pack.
export const PHOTOGRAPHER = {
  ...MEMBER,
  account_id: "acc-photo",
  address: "teacher@greenfield.test",
  licence_id: "lic-1",
  licence_product: "photographer",
  flow_bundled_gb: 200,
  flow_consumed_gb: 40,
  flow_pack_drawn_gb: 0,
  flow_state: "ok",
};

export const INVITATION = {
  row_kind: "invitation",
  account_id: null,
  invitation_id: "inv-1",
  address: "newparent@greenfield.test",
  address_provenance: null,
  address_recorded_at: null,
  address_status: "addressed",
  role: "member",
  member_status: "invited",
  joined_at: null,
  removed_at: null,
  invited_at: "2026-08-09T10:00:00Z",
  invitation_expiry: "2026-08-23T10:00:00Z",
  has_identity_key: null,
  licence_id: null,
  licence_product: null,
  extra_licence_count: 0,
  flow_bundled_gb: null,
  flow_consumed_gb: null,
  flow_pack_drawn_gb: null,
  flow_state: null,
  flow_exhausted_at: null,
  flow_grace_expires_at: null,
};

// Five photographer seats spare, twenty-eight streaming seats spare, a live pack.
//
// THE THREE PACK FIGURES ARE A SHAPE THE SERVER CAN ACTUALLY PRODUCE, and the old
// two-figure fixture was not: it paired pack_balance_gb 500 with pack_available_gb
// 380 as though the first were the money bought, when the column carrying that name
// was the period's opening headroom and went to zero the moment the pack lapsed.
// A fixture modelling a contract the server never had is why nobody caught it.
//
// 500 on the pack, nothing drawn by closed periods since the anchor (so the period
// opens with the whole 500), and 120 GB of over-draw this period, leaving 380.
export const DASH = {
  organisation_id: "org-1",
  name: "Greenfield Preparatory",
  role: "admin",
  state: "active",
  member_count: 12,
  invited_count: 3,
  photographer_seats_owned: 8,
  photographer_seats_assigned: 3,
  streaming_seats_owned: 40,
  streaming_seats_assigned: 12,
  pack_settled_balance_gb: 500,
  pack_period_opening_gb: 500,
  pack_available_gb: 380,
  pack_expires_at: "2027-01-01T00:00:00Z",
  period_start: "2026-08-01",
  period_end: "2026-09-01",
  org_consumed_gb: 620,
  photographers_over_bundle: 1,
  photographers_paused: 0,
  request_id: null,
  request_photographer_seats: null,
  request_streaming_seats: null,
  request_pack_topup_gb: null,
  request_requested_at: null,
};

// Markup that escapes an attribute if anything is interpolated raw.
export const HOSTILE = `x" onclick="alert(1)`;

export const NOW = Date.parse("2026-08-09T12:00:00Z");

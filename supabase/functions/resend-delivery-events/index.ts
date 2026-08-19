// resend-delivery-events
//
// A48. WHAT COMES BACK AFTER A SEND. Resend's delivery webhook lands here, the signature is
// verified, and the one fact it carries is handed to
// record_organisation_invitation_delivery_event. Nothing else in this function touches the
// database, and nothing else in the system may write a bounce.
//
// This is the missing half of a test that passed. A-T34 proved the reserved-domain guard
// refuses an undeliverable address before a request is shaped. It proved nothing about the
// rows that get PAST that guard and fail afterwards -- a real domain that rejects the
// mailbox, a full inbox, a school's mail server having a bad week. Until this endpoint
// existed there was no channel by which we could ever learn about any of them.
//
// ---------------------------------------------------------------------------
// REQUIRED SUPABASE SECRET
//   RESEND_WEBHOOK_SECRET — the whsec_... signing secret Resend shows when the endpoint is
//                           created. THERE IS NO WEBHOOK CONFIGURED ON THE ACCOUNT YET
//                           (verified 2026-08-19: zero webhooks), so this endpoint is inert
//                           until somebody creates one pointing here and sets this secret.
//                           It fails loud rather than quietly accepting anything in the
//                           meantime.
//
// ---------------------------------------------------------------------------
// WHY THIS ONE IS NOT GUARDED THE WAY THE DISPATCHERS ARE
// ---------------------------------------------------------------------------
// send-account-notices and send-organisation-invitations check a bearer secret we choose,
// because we also write the caller (pg_cron). We do not write this caller. Resend decides
// what it sends and it sends Svix headers, so the Svix signature IS the authentication --
// see the long note in _shared/resend-webhook-core.mjs. Unverified, anyone who learned this
// URL could post a bounce for any message id, put "not delivered" on a healthy invitation
// and write an audit row a school would read as fact.
//
// ---------------------------------------------------------------------------
// WHY ALMOST EVERYTHING ANSWERS 200
// ---------------------------------------------------------------------------
// Svix retries any non-2xx with backoff and eventually disables an endpoint that keeps
// failing. An event we have nothing to do with -- email.opened, or a bounce for an account
// notice rather than an invitation -- is not a failure, and answering 4xx to those would
// eventually take down the delivery of the bounces we DO care about. So: a bad SIGNATURE is
// 401 (it must be, or the check is decorative), a missing secret or a database fault is 5xx
// (both are ours to fix and both should be retried), and everything else is 200 with a
// summary saying exactly what was done. The summary is what keeps that from being silent.

import { createClient } from "npm:@supabase/supabase-js@2";
import {
  parseDeliveryEvent,
  verifySvixSignature,
  WebhookVerificationError,
} from "../_shared/resend-webhook-core.mjs";

const JSON_HEADERS = { "Content-Type": "application/json" };

Deno.serve(async (req) => {
  if (req.method !== "POST") return json({ error: "method not allowed" }, 405);

  const secret = Deno.env.get("RESEND_WEBHOOK_SECRET");
  if (!secret) {
    // NOT a skipped check. See the header: a verification that turns itself off when
    // unconfigured is the failure this codebase refuses, and it would do it at the moment
    // the endpoint is newest and least watched.
    console.error("resend-delivery-events: RESEND_WEBHOOK_SECRET is not configured");
    return json({ error: "webhook secret is not configured" }, 500);
  }

  // THE RAW BODY, READ ONCE, BYTE FOR BYTE. The HMAC is over exactly these bytes;
  // re-serialising parsed JSON changes key order and spacing and breaks the signature for
  // reasons that look nothing like a signature problem.
  const rawBody = await req.text();

  try {
    await verifySvixSignature({
      secret,
      headers: {
        "svix-id": req.headers.get("svix-id") ?? "",
        "svix-timestamp": req.headers.get("svix-timestamp") ?? "",
        "svix-signature": req.headers.get("svix-signature") ?? "",
      },
      rawBody,
      nowMs: Date.now(),
    });
  } catch (error) {
    if (error instanceof WebhookVerificationError) {
      console.error(`resend-delivery-events: ${error.message}`);
      return json({ error: "signature verification failed" }, 401);
    }
    throw error;
  }

  let payload: unknown;
  try {
    payload = JSON.parse(rawBody);
  } catch {
    // Signed by us and still unparseable is strange enough to say so, and still not worth
    // making Resend retry: the next attempt would carry the same bytes.
    console.error("resend-delivery-events: signed body was not JSON");
    return json({ handled: false, reason: "unparseable" }, 200);
  }

  const event = parseDeliveryEvent(payload);
  if (!event) {
    // An event type we do not act on, or one carrying no email_id to join on. Both are
    // ordinary. The word goes in the response so a quiet endpoint can still be told apart
    // from a broken one.
    return json({ handled: false, reason: "not_actionable" }, 200);
  }

  const svc = serviceClient();
  const { data, error } = await svc.rpc("record_organisation_invitation_delivery_event", {
    p_provider_message_id: event.providerMessageId,
    p_event: event.event,
    p_bounce_kind: event.bounceKind,
    p_bounce_detail: event.bounceDetail,
  });

  if (error) {
    // Ours, and worth a retry: Svix will bring this event back.
    console.error(`resend-delivery-events: record failed - ${error.message}`);
    return json({ error: "record failed" }, 500);
  }

  // 'recorded' / 'already_recorded' / 'no_matching_invitation'. The last is the common case
  // and not a fault: Resend sends events for every email on the account, and most of them
  // belong to account notices rather than invitations.
  return json({ handled: true, event: event.event, outcome: data ?? null }, 200);
});

function serviceClient() {
  const url = Deno.env.get("SUPABASE_URL");
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!url || !serviceKey) {
    throw new Error("resend-delivery-events: missing SUPABASE_URL / SUPABASE_SERVICE_ROLE_KEY");
  }
  return createClient(url, serviceKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  });
}

function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), { status, headers: JSON_HEADERS });
}

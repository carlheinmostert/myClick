-- 0136_invitation_delivery_is_visible.test.sql
--
-- A48 — A FAILED INVITATION MUST BE VISIBLE, AND A BOUNCE MUST BE RECORDED.
--
-- A-T34 proved the reserved-domain guard refuses an undeliverable address before a request
-- is shaped. It proved nothing about the rows that get PAST that guard and fail afterwards,
-- because list_organisation_member_rows had no branch on email_state at all: a failed
-- invitation fell through to 'awaiting_email_verification' and read exactly like a healthy
-- one, while the reason sat in email_last_error reachable by no RPC.
--
-- Contract under test:
--   A. THE SEND'S PROVIDER ID IS STORED, because it is the only join a bounce webhook has
--      back to an invitation. A retry's NULL must never erase a real one.
--   B. A BOUNCE IS STAMPED AND email_state IS LEFT ALONE. The send happened; a bounce is a
--      fact about what came back, not a claim that we never sent it.
--   C. A BOUNCE WRITES EXACTLY ONE AUDIT ROW, at audience 'organisation' (Carl's overrule:
--      an audit log records facts people later rely on, and a failed delivery of a document
--      that creates an obligation is one).
--   D. AN AT-LEAST-ONCE REDELIVERY DOES NOT WRITE A SECOND. Svix retries; a school must not
--      read that its parent bounced twice when they bounced once.
--   E. THE AUDIT DETAIL CARRIES NEITHER THE TOKEN NOR THE ADDRESS. The invitation id IS the
--      redemption token, and A29 leaves exactly one writer allowed to log an address.
--   F. AN UNKNOWN PROVIDER ID IS AN ANSWER, NOT A FAILURE, and writes nothing. Resend sends
--      events for every email on the account.
--   G. A DELIVERY CONFIRMATION IS RECORDED AND IS NOT AUDITED. This is the evidence A58's
--      fail-closed billing rule needs; 'sent' only ever meant Resend's API took the request.
--   H. THE MEMBERS TABLE SAYS SO. delivery_status is 'not_delivered' for a bounce AND for a
--      send that never got out, 'accepted' for a healthy one, and NULL on a member row.
--   I. A SUCCESSFUL RE-SEND CLEARS THE PREVIOUS ATTEMPT'S BOUNCE, or an administrator who
--      corrects an address has no way to tell the console they did.
--   J. THE GRANTS SURVIVED THE DROP-AND-RECREATE, asserted from pg_proc. This is the
--      fourteen-migration scar (0018 lost a grant this way and left create_account
--      ANON-EXECUTABLE), and 0136 drops TWO functions.
--   K. THE BOUNCE COLUMNS CANNOT BE HALF-WRITTEN, asserted against the table constraint.
--   L. THE RETENTION SWEEP FORGETS THE BOUNCE TEXT WITH THE ADDRESS, or A48 would have
--      quietly defeated the ADR-0058 promise its own column comments cite.
--
-- NOTE ON THE CLOCK: now() is transaction_timestamp() and is frozen for this transaction,
-- so "before" and "after" are established by backdating rather than by waiting.

begin;

create or replace function pg_temp.become(p uuid) returns void
language sql as $$
    select set_config('request.jwt.claim.sub', p::text, true);
    select set_config('request.jwt.claims', json_build_object('sub', p::text)::text, true);
$$;

do $$
declare
    v_admin    uuid := gen_random_uuid();
    v_org      uuid;
    v_inv_ok   uuid;   -- healthy: sent, no bounce
    v_inv_b    uuid;   -- bounces
    v_inv_f    uuid;   -- send never got out
    v_inv_d    uuid;   -- delivery confirmed
    v_state    text;
    v_word     text;
    v_detail   text;
    v_outcome  text;
    v_prov     text;
    v_n        int;
    v_row      record;
    v_raised   boolean;
    v_acl      text;
begin
    insert into auth.users (id, email, email_confirmed_at)
    values (v_admin, 'a48-admin@test.local', now());
    perform pg_temp.become(v_admin);
    perform public.create_account('a48-admin@test.local');

    v_org := public.create_organisation('Greenfield Preparatory', 'billing@a48.test');
    perform public.sync_organisation_subscription(v_org, 'a48-001', 0, 20, 'org', null);

    select i.invitation_id into v_inv_ok
      from public.invite_organisation_members_by_email(
               v_org, array['a48-ok@test.local'], 'member',
               now() + interval '14 days', 'streaming') i;
    select i.invitation_id into v_inv_b
      from public.invite_organisation_members_by_email(
               v_org, array['a48-bounce@test.local'], 'member',
               now() + interval '14 days', 'streaming') i;
    select i.invitation_id into v_inv_f
      from public.invite_organisation_members_by_email(
               v_org, array['a48-failed@test.local'], 'member',
               now() + interval '14 days', 'streaming') i;
    select i.invitation_id into v_inv_d
      from public.invite_organisation_members_by_email(
               v_org, array['a48-delivered@test.local'], 'member',
               now() + interval '14 days', 'streaming') i;

    -- ==================================================================
    -- A. THE PROVIDER ID IS STORED ON A SUCCESSFUL SEND.
    --
    --    Resend's send response carries exactly one field, `{ "id": "<uuid>" }`, and the
    --    bounce webhook carries that same uuid as data.email_id. Before A48 the transport
    --    discarded the whole body, so there was NO KEY AT ALL and a bounce had nothing to
    --    attach to. The claim is what moves a row to 'sending', which the mark requires.
    -- ==================================================================
    perform public.claim_organisation_invitation_emails(50);

    v_state := public.mark_organisation_invitation_email(v_inv_ok, 'sent', null, 'resend-ok-1');
    assert v_state = 'sent', 'A: the healthy row did not mark sent, got ' || coalesce(v_state, '<null>');

    select i.email_provider_message_id into v_prov
      from public.organisation_invitation i where i.id = v_inv_ok;
    assert v_prov = 'resend-ok-1',
        'A: the provider id was not stored, got ' || coalesce(v_prov, '<null>');

    v_state := public.mark_organisation_invitation_email(v_inv_b, 'sent', null, 'resend-bounce-1');
    assert v_state = 'sent', 'A: the bounce row did not mark sent';
    v_state := public.mark_organisation_invitation_email(v_inv_d, 'sent', null, 'resend-delivered-1');
    assert v_state = 'sent', 'A: the delivered row did not mark sent';

    -- THE SEND THAT NEVER GOT OUT. status 0 from the builder's reserved-name refusal is the
    -- shape A-T34 shipped; this row is what the console could never see.
    v_state := public.mark_organisation_invitation_email(
        v_inv_f, 'failed',
        'refusing to send to a48-failed@test.local - .test is a reserved name (RFC 2606 / RFC 6761)',
        null);
    assert v_state = 'failed', 'A: the refused row did not mark failed';

    -- A RETRY'S NULL MUST NOT ERASE A REAL ID. Re-arm the healthy row and mark it pending
    -- the way a retryable Resend failure would.
    update public.organisation_invitation set email_state = 'sending' where id = v_inv_ok;
    perform public.mark_organisation_invitation_email(v_inv_ok, 'pending', 'Resend 429: slow down', null);
    select i.email_provider_message_id into v_prov
      from public.organisation_invitation i where i.id = v_inv_ok;
    assert v_prov = 'resend-ok-1',
        'A: a retry erased the id of an attempt that DID reach Resend, got ' || coalesce(v_prov, '<null>');

    -- Put it back to sent for the rest of the file.
    update public.organisation_invitation set email_state = 'sending' where id = v_inv_ok;
    perform public.mark_organisation_invitation_email(v_inv_ok, 'sent', null, 'resend-ok-1');

    -- ==================================================================
    -- B / C / E. THE BOUNCE.
    -- ==================================================================
    v_outcome := public.record_organisation_invitation_delivery_event(
        'resend-bounce-1', 'bounced', 'Permanent',
        'The recipient''s mailbox does not exist.');
    assert v_outcome = 'recorded',
        'B: the bounce was not recorded, got ' || coalesce(v_outcome, '<null>');

    select i.email_state, i.email_bounce_kind, i.email_bounce_detail
      into v_state, v_word, v_detail
      from public.organisation_invitation i where i.id = v_inv_b;

    -- email_state IS DELIBERATELY UNTOUCHED. The send happened -- Resend accepted it -- and
    -- writing 'failed' here would claim we never sent something we did send. It is also
    -- what keeps a re-send available: a bounce WARNS, it does not block (Carl, A48).
    assert v_state = 'sent',
        'B: the bounce moved email_state to ' || coalesce(v_state, '<null>') || '; the send did happen';
    assert v_word = 'permanent',
        'B: Resend''s capitalisation was not normalised, got ' || coalesce(v_word, '<null>');
    assert v_detail like '%mailbox does not exist%', 'B: the receiving server''s reason was lost';

    select count(*) into v_n
      from public.audit_log l
     where l.organisation_id = v_org
       and l.action = 'organisation.invitation_email_bounced';
    assert v_n = 1, 'C: expected exactly one bounce audit row, got ' || v_n;

    select l.audience::text, l.target_kind, l.target_id, l.detail
      into v_row
      from public.audit_log l
     where l.organisation_id = v_org
       and l.action = 'organisation.invitation_email_bounced';
    assert v_row.audience = 'organisation',
        'C: the school cannot read its own bounce; audience is ' || coalesce(v_row.audience, '<null>');
    assert v_row.target_id = v_org, 'C: target_id does not name the Organisation';

    -- E. NEITHER THE TOKEN NOR THE ADDRESS.
    --    The invitation id IS the redemption token -- the emailed link is
    --    /org-invite?invite=<id> and peek_organisation_invitation is anon-executable -- so
    --    revoke_organisation_invitation already refuses to log it. And A29 leaves exactly
    --    ONE writer allowed to store a subject's address on an audit row, because audit_log
    --    is not erasable through any RPC and an address written here would outlive the
    --    retention sweep that forgets addressee_email thirty days after a dead invitation.
    --    The provider message id is carried instead: it resolves in Resend's own dashboard,
    --    which is a stronger evidence trail and puts no new copy of a parent's address in a
    --    log nothing erases.
    assert v_row.detail::text not like '%' || v_inv_b::text || '%',
        'E: the audit detail carries the invitation id, which is the redemption token';
    assert v_row.detail::text not like '%a48-bounce@test.local%',
        'E: the audit detail carries the addressee address, making this log a second address book';
    assert v_row.detail->>'bounce_kind' = 'permanent', 'E: the audit detail lost the bounce kind';
    assert v_row.detail->>'provider_message_id' = 'resend-bounce-1',
        'E: the audit detail lost the evidence trail back to Resend';

    -- ==================================================================
    -- D. AN AT-LEAST-ONCE REDELIVERY WRITES NOTHING FURTHER.
    --
    --    Svix redelivers on any non-2xx and sometimes on a 2xx it did not hear. Without the
    --    `where email_bounced_at is null` gate a school would read that its parent bounced
    --    twice when they bounced once.
    -- ==================================================================
    v_outcome := public.record_organisation_invitation_delivery_event(
        'resend-bounce-1', 'bounced', 'Permanent', 'The recipient''s mailbox does not exist.');
    assert v_outcome = 'already_recorded',
        'D: a redelivery was not recognised, got ' || coalesce(v_outcome, '<null>');

    select count(*) into v_n
      from public.audit_log l
     where l.organisation_id = v_org
       and l.action = 'organisation.invitation_email_bounced';
    assert v_n = 1, 'D: a redelivered webhook wrote a second audit row; got ' || v_n;

    -- ==================================================================
    -- F. AN ID THAT IS NOT OURS IS AN ANSWER, NOT A FAILURE.
    --
    --    Resend sends events for EVERY email on the account -- account notices, sponsorship
    --    withdrawals -- and for invitations sent before A48, which have no id stored. None
    --    of those are defects. Raising would make Resend retry a well-formed event forever
    --    and eventually disable the endpoint, taking the bounces we DO care about with it.
    -- ==================================================================
    v_outcome := public.record_organisation_invitation_delivery_event(
        'an-account-notice-not-an-invitation', 'bounced', 'Permanent', 'nobody here');
    assert v_outcome = 'no_matching_invitation',
        'F: an unknown id did not answer plainly, got ' || coalesce(v_outcome, '<null>');

    select count(*) into v_n
      from public.audit_log l
     where l.organisation_id = v_org
       and l.action = 'organisation.invitation_email_bounced';
    assert v_n = 1, 'F: an unmatched event wrote an audit row; got ' || v_n;

    -- ==================================================================
    -- G. A DELIVERY CONFIRMATION IS EVIDENCE, AND IS NOT AUDITED.
    --
    --    email_sent_at only ever meant Resend's API accepted the request. A58's billing rule
    --    is fail-closed on delivery and cannot stand on that. A row per successful delivery
    --    would also drown the audit room, and Carl's rule was about a FAILED delivery.
    -- ==================================================================
    v_outcome := public.record_organisation_invitation_delivery_event(
        'resend-delivered-1', 'delivered', null, null);
    assert v_outcome = 'recorded', 'G: the delivery confirmation was not recorded';

    select count(*) into v_n from public.organisation_invitation i
     where i.id = v_inv_d and i.email_delivered_at is not null;
    assert v_n = 1, 'G: email_delivered_at was not stamped, so A58 has no evidence to read';

    select count(*) into v_n from public.audit_log l
     where l.organisation_id = v_org and l.action like 'organisation.invitation_email%';
    assert v_n = 1, 'G: a successful delivery wrote an audit row; got ' || v_n || ' in total';

    -- An unsupported event word raises: that is a caller defect, not a fact about mail.
    v_raised := false;
    begin
        perform public.record_organisation_invitation_delivery_event('resend-ok-1', 'opened', null, null);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'G: an unsupported event word was accepted';

    -- ==================================================================
    -- H. THE MEMBERS TABLE SAYS SO. This is the whole point of the wave.
    -- ==================================================================
    select r.delivery_status, r.delivery_detail into v_word, v_detail
      from public.list_organisation_member_rows(v_org) r
     where r.invitation_id = v_inv_b;
    assert v_word = 'not_delivered',
        'H: a BOUNCED invitation reads ' || coalesce(v_word, '<null>') || ' on the Members table';
    assert v_detail like '%mailbox does not exist%',
        'H: the bounce reason did not reach the Members table';

    select r.delivery_status, r.delivery_detail into v_word, v_detail
      from public.list_organisation_member_rows(v_org) r
     where r.invitation_id = v_inv_f;
    assert v_word = 'not_delivered',
        'H: a send that never got out reads ' || coalesce(v_word, '<null>');
    assert v_detail like '%reserved name%',
        'H: email_last_error did not reach the Members table, which is where it was invisible before';

    select r.delivery_status into v_word
      from public.list_organisation_member_rows(v_org) r
     where r.invitation_id = v_inv_ok;
    assert v_word = 'accepted',
        'H: a healthy invitation reads ' || coalesce(v_word, '<null>') || ' rather than accepted';

    select r.delivery_status into v_word
      from public.list_organisation_member_rows(v_org) r
     where r.invitation_id = v_inv_d;
    assert v_word = 'delivered',
        'H: a confirmed delivery reads ' || coalesce(v_word, '<null>');

    -- AND THE STANDING IS UNCHANGED. The delivery word is a SECOND fact beside
    -- member_status, not a replacement for it: the invitation is still live, still
    -- cancellable and still re-sendable, which is what "a bounce warns and does not block"
    -- means on the server side.
    select r.member_status into v_word
      from public.list_organisation_member_rows(v_org) r
     where r.invitation_id = v_inv_b;
    assert v_word = 'awaiting_email_verification',
        'H: the bounce changed the standing to ' || coalesce(v_word, '<null>') || ', which blocks the re-send';

    -- NULL ON A MEMBER ROW. The column does not apply rather than a state going unnamed.
    select count(*) into v_n
      from public.list_organisation_member_rows(v_org) r
     where r.row_kind = 'member' and (r.delivery_status is not null or r.delivery_detail is not null);
    assert v_n = 0, 'H: a member row carried a delivery state; got ' || v_n;

    -- ==================================================================
    -- I. A SUCCESSFUL RE-SEND CLEARS THE PREVIOUS ATTEMPT'S BOUNCE.
    --
    --    Without this, an administrator who corrects a mistyped address re-sends
    --    successfully and the row goes on reading "not delivered" off the bounce of the
    --    address that was wrong, with no way to tell the console they fixed it.
    -- ==================================================================
    update public.organisation_invitation set email_state = 'sending' where id = v_inv_b;
    perform public.mark_organisation_invitation_email(v_inv_b, 'sent', null, 'resend-bounce-2');

    select i.email_bounced_at, i.email_bounce_kind, i.email_bounce_detail into v_row
      from public.organisation_invitation i where i.id = v_inv_b;
    assert v_row.email_bounced_at is null and v_row.email_bounce_kind is null
       and v_row.email_bounce_detail is null,
        'I: a successful re-send left the previous attempt''s bounce on the row';

    select r.delivery_status into v_word
      from public.list_organisation_member_rows(v_org) r
     where r.invitation_id = v_inv_b;
    assert v_word = 'accepted',
        'I: after a clean re-send the row still reads ' || coalesce(v_word, '<null>');

    -- The audit row for the bounce that DID happen stays, because it did happen.
    select count(*) into v_n from public.audit_log l
     where l.organisation_id = v_org and l.action = 'organisation.invitation_email_bounced';
    assert v_n = 1, 'I: the re-send erased the history of a bounce that happened';

    -- And the gate re-opens: a genuinely new bounce on the new attempt records.
    v_outcome := public.record_organisation_invitation_delivery_event(
        'resend-bounce-2', 'bounced', 'Transient', 'Mailbox full.');
    assert v_outcome = 'recorded', 'I: a new bounce on a new attempt was swallowed as a repeat';
    select count(*) into v_n from public.audit_log l
     where l.organisation_id = v_org and l.action = 'organisation.invitation_email_bounced';
    assert v_n = 2, 'I: the second, genuinely different bounce was not audited; got ' || v_n;

    -- ==================================================================
    -- K. THE BOUNCE COLUMNS CANNOT BE HALF-WRITTEN.
    -- ==================================================================
    v_raised := false;
    begin
        update public.organisation_invitation
           set email_bounced_at = now(), email_bounce_kind = null where id = v_inv_ok;
    exception when check_violation then v_raised := true;
    end;
    assert v_raised, 'K: a bounce with no kind was accepted, and the console would render a state nobody chose';

    v_raised := false;
    begin
        update public.organisation_invitation
           set email_bounced_at = now(), email_bounce_kind = 'Permanent' where id = v_inv_ok;
    exception when check_violation then v_raised := true;
    end;
    assert v_raised, 'K: a non-lowercase bounce kind was accepted into a closed vocabulary';

    -- ==================================================================
    -- L. THE RETENTION SWEEP FORGETS THE BOUNCE TEXT WITH THE ADDRESS.
    --
    --    A48 would otherwise have quietly defeated the promise its own column comments
    --    cite. email_bounce_detail is a receiving mail server's free-text verdict stored
    --    exactly as worded, and mail servers routinely quote the mailbox they rejected;
    --    email_provider_message_id resolves to the recipient in Resend's dashboard. Nulling
    --    addressee_email alone would forget the address from the column an administrator
    --    reads and keep it in two nobody looks at.
    -- ==================================================================
    update public.organisation_invitation
       set email_bounce_detail = '550 5.1.1 <a48-bounce@test.local>: Recipient address rejected',
           expiry = now() - interval '31 days'
     where id = v_inv_b;

    perform public._sweep_dead_organisation_invitation_addresses();

    select i.addressee_email, i.email_bounce_detail, i.email_provider_message_id,
           i.email_bounced_at, i.email_bounce_kind
      into v_row
      from public.organisation_invitation i where i.id = v_inv_b;

    assert v_row.addressee_email is null, 'L: the sweep did not forget the address at all';
    assert v_row.email_bounce_detail is null,
        'L: the mail server''s verdict survived the sweep and still quotes the address: '
        || coalesce(v_row.email_bounce_detail, '<null>');
    assert v_row.email_provider_message_id is null,
        'L: the Resend id survived the sweep, and it resolves to the recipient in their dashboard';

    -- The dates and the closed vocabulary are KEPT: they name nobody, and they are what
    -- still answer "did this invitation ever arrive" about a row we have properly forgotten.
    assert v_row.email_bounced_at is not null and v_row.email_bounce_kind = 'transient',
        'L: the sweep threw away the fact that it bounced, not just the words';
end $$;

-- ==================================================================
-- J. THE GRANTS SURVIVED THE DROP-AND-RECREATE.
--
--    0136 drops TWO functions -- mark_organisation_invitation_email gains a fourth argument
--    (replace would leave a second, ambiguous three-argument copy standing) and
--    list_organisation_member_rows gains two columns on its RETURNS TABLE, which cannot be
--    replaced at all. A DROP DISCARDS THE ACL and the CREATE restores Postgres' default of
--    EXECUTE TO PUBLIC. 0018 lost a grant exactly that way and left create_account
--    ANON-EXECUTABLE for fourteen migrations, so this is asserted from pg_proc rather than
--    trusted, exactly as 0130's test does.
-- ==================================================================
do $$
declare
    v_acl text;
begin
    -- The mark is SERVICE-ROLE ONLY: it writes delivery state for anybody's invitation.
    select coalesce(array_to_string(p.proacl, ','), '<default: EXECUTE TO PUBLIC>') into v_acl
      from pg_proc p join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public' and p.proname = 'mark_organisation_invitation_email';
    assert v_acl not like '%=X/%' or v_acl like '%service_role=X%',
        'J: mark_organisation_invitation_email ACL is ' || v_acl;
    assert v_acl not like '%anon=X%', 'J: mark_organisation_invitation_email is ANON-executable: ' || v_acl;
    assert v_acl not like '%authenticated=X%',
        'J: mark_organisation_invitation_email is executable by any signed-in account: ' || v_acl;
    assert v_acl <> '<default: EXECUTE TO PUBLIC>',
        'J: mark_organisation_invitation_email lost its ACL in the drop and is EXECUTE TO PUBLIC';

    -- The new sink is service-role only for the same reason.
    select coalesce(array_to_string(p.proacl, ','), '<default: EXECUTE TO PUBLIC>') into v_acl
      from pg_proc p join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public' and p.proname = 'record_organisation_invitation_delivery_event';
    assert v_acl not like '%anon=X%', 'J: the delivery sink is ANON-executable: ' || v_acl;
    assert v_acl not like '%authenticated=X%', 'J: the delivery sink is executable by any account: ' || v_acl;
    assert v_acl like '%service_role=X%', 'J: the delivery sink is not executable by service_role: ' || v_acl;

    -- The Members read is AUTHENTICATED (admin-gated inside the query), never anon.
    select coalesce(array_to_string(p.proacl, ','), '<default: EXECUTE TO PUBLIC>') into v_acl
      from pg_proc p join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public' and p.proname = 'list_organisation_member_rows';
    assert v_acl like '%authenticated=X%',
        'J: list_organisation_member_rows lost its grant in the drop: ' || v_acl;
    assert v_acl not like '%anon=X%',
        'J: list_organisation_member_rows became ANON-executable in the drop: ' || v_acl;
end $$;

-- THE OLD THREE-ARGUMENT MARK IS GONE, not standing beside the new one. Two candidates
-- would make a three-argument call ambiguous inside the dispatcher, after a real email had
-- already gone out.
do $$
declare
    v_n int;
begin
    select count(*) into v_n
      from pg_proc p join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public' and p.proname = 'mark_organisation_invitation_email';
    assert v_n = 1,
        'J: there are ' || v_n || ' copies of mark_organisation_invitation_email; a 3-arg call is ambiguous';

    select count(*) into v_n
      from pg_proc p join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public' and p.proname = 'list_organisation_member_rows';
    assert v_n = 1, 'J: there are ' || v_n || ' copies of list_organisation_member_rows';
end $$;

-- THE UNIQUE INDEX IS WHAT MAKES THE JOIN SOUND. Two rows claiming one Resend id is a
-- defect, and a unique index is how that fails loud instead of the webhook picking one.
do $$
declare
    v_n int;
begin
    select count(*) into v_n from pg_indexes
     where schemaname = 'public'
       and indexname = 'organisation_invitation_email_provider_message_id_idx'
       and indexdef like '%UNIQUE%';
    assert v_n = 1, 'the provider message id is not uniquely indexed, so a bounce could match two rows';
end $$;

rollback;

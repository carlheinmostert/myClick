-- 0125_organisation_invite_no_account.test.sql
--
-- A20 — invitation starts the journey.
--
--   A. An address with no myClick account is invited (no_account_yet is gone).
--   B. The Members row stands as awaiting_email_verification.
--   C. email_state is pending on the invitation row (hung there, not account_notice).
--   D. claim_organisation_invitation_emails returns the addressee and org name.
--   E. mark_organisation_invitation_email sent clears the queue.
--   F. Accept after create_account binds membership and clears the Members invite row.

begin;

create or replace function pg_temp.become(p uuid) returns void
language sql as $$
    select set_config('request.jwt.claim.sub', p::text, true);
    select set_config('request.jwt.claims', json_build_object('sub', p::text)::text, true);
$$;

do $$
declare
    v_admin  uuid := gen_random_uuid();
    v_joiner uuid := gen_random_uuid();
    v_org    uuid;
    v_inv    uuid;
    v_outcome text;
    v_status text;
    v_email_state text;
    v_addr   text;
    v_claim_id uuid;
    v_claim_email text;
    v_claim_org text;
    v_claim_reason text;
    v_mark   text;
    v_n      integer;
begin
    insert into auth.users (id, email, email_confirmed_at) values
        (v_admin, 'a20-admin@test.local', now());
    perform pg_temp.become(v_admin);
    perform public.create_account('a20-admin@test.local');
    v_org := public.create_organisation('A20 School', 'billing@a20.test');

    -- A. Mint for a bare address (no auth.users row yet).
    select i.invitation_id, i.outcome into v_inv, v_outcome
      from public.invite_organisation_members_by_email(
               v_org, array['a20-new@test.local']) i;
    assert v_outcome = 'invited', 'A: bare address was not invited, got ' || coalesce(v_outcome, '<null>');
    assert v_inv is not null, 'A: invited row has no invitation id';

    -- B + C.
    select r.member_status into v_status
      from public.list_organisation_member_rows(v_org) r
     where r.invitation_id = v_inv;
    assert v_status = 'awaiting_email_verification',
        'B: standing is not awaiting_email_verification, got ' || coalesce(v_status, '<null>');

    select i.email_state, i.addressee_email into v_email_state, v_addr
      from public.organisation_invitation i where i.id = v_inv;
    assert v_email_state = 'pending', 'C: email_state is not pending, got ' || coalesce(v_email_state, '<null>');
    assert v_addr = 'a20-new@test.local', 'C: addressee_email wrong';

    -- No account_notice row for this invite (email hung on the invitation).
    select count(*) into v_n from public.account_notice_delivery d
     where d.organisation_id = v_org;
    assert v_n = 0, 'C: invitation email was queued on account_notice_delivery';

    -- D.
    select c.invitation_id, c.recipient_email, c.organisation_name, c.undeliverable_reason
      into v_claim_id, v_claim_email, v_claim_org, v_claim_reason
      from public.claim_organisation_invitation_emails(10) c
     where c.invitation_id = v_inv;
    assert v_claim_id = v_inv, 'D: claim did not return the invitation';
    assert v_claim_email = 'a20-new@test.local', 'D: claim recipient wrong';
    assert v_claim_org = 'A20 School', 'D: claim org name wrong';
    assert v_claim_reason is null, 'D: claim marked deliverable as undeliverable';

    -- E.
    v_mark := public.mark_organisation_invitation_email(v_inv, 'sent', null);
    assert v_mark = 'sent', 'E: mark did not land on sent, got ' || coalesce(v_mark, '<null>');
    select i.email_state into v_email_state from public.organisation_invitation i where i.id = v_inv;
    assert v_email_state = 'sent', 'E: row email_state is not sent';

    -- F.
    insert into auth.users (id, email, email_confirmed_at) values
        (v_joiner, 'a20-new@test.local', now());
    perform pg_temp.become(v_joiner);
    perform public.create_account('a20-new@test.local');
    perform public.accept_organisation_invitation(v_inv::text);

    select count(*) into v_n
      from public.organisation_membership m
     where m.organisation_id = v_org and m.account_id = v_joiner and m.state = 'active';
    assert v_n = 1, 'F: joiner is not an active member after accept';

    perform pg_temp.become(v_admin);
    select count(*) into v_n
      from public.list_organisation_member_rows(v_org) r
     where r.invitation_id = v_inv;
    assert v_n = 0, 'F: redeemed invitation still listed on Members';
end;
$$;

rollback;

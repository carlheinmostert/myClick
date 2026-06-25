-- streaming-ui-staging-demo.sql
--
-- The minimal, LABELLED __ui_demo__ scenario used to verify the live streaming control
-- plane on the Supabase STAGING branch (ref gjwsgizrruxhviuffhqj). Everything it creates
-- carries the 'dde0' id prefix and the '__ui_demo__' name marker, so it is trivial to find
-- and remove. NEVER run this against production (wmfunnzchykqkkeuqmev).
--
-- Account:  __ui_demo__@myclick.dev  /  uiDemoPass!2026   (id dde0…0001)
-- Click:    __ui_demo__ Click (family, streaming_enabled, ttl 30)  (id dde0…00c1)
-- GKV:      v1                                                      (id dde0…00a1)
-- Person:   __ui_demo__ child (the account guards it)              (id dde0…00b1)
-- Membership: active, can_capture, is_admin, receive_scope='mine'
--
-- ============================== SEED ==============================
-- (run once; idempotent on ids)

do $$
declare
  v_uid   uuid := 'dde00000-0000-4000-a000-000000000001';
  v_click uuid := 'dde00000-0000-4000-a000-0000000000c1';
  v_gkv   uuid := 'dde00000-0000-4000-a000-0000000000a1';
  v_person uuid := 'dde00000-0000-4000-a000-0000000000b1';
  v_mem   uuid := 'dde00000-0000-4000-a000-0000000000d1';
begin
  insert into auth.users (
    instance_id, id, aud, role, email, encrypted_password,
    email_confirmed_at, created_at, updated_at,
    raw_app_meta_data, raw_user_meta_data, is_sso_user, is_anonymous,
    confirmation_token, recovery_token, email_change_token_new, email_change,
    email_change_token_current, phone_change, phone_change_token, reauthentication_token
  ) values (
    '00000000-0000-0000-0000-000000000000', v_uid, 'authenticated', 'authenticated',
    '__ui_demo__@myclick.dev', crypt('uiDemoPass!2026', gen_salt('bf')),
    now(), now(), now(),
    '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, false, false,
    '', '', '', '', '', '', '', ''
  ) on conflict (id) do update set encrypted_password = excluded.encrypted_password,
                                    email_confirmed_at = excluded.email_confirmed_at;

  insert into auth.identities (
    id, user_id, provider_id, identity_data, provider, last_sign_in_at, created_at, updated_at
  ) values (
    gen_random_uuid(), v_uid, v_uid::text,
    jsonb_build_object('sub', v_uid::text, 'email', '__ui_demo__@myclick.dev', 'email_verified', true),
    'email', now(), now(), now()
  ) on conflict (provider, provider_id) do nothing;

  insert into public.account (id, auth_provider, auth_ref, created_at)
  values (v_uid, 'email', v_uid::text, now()) on conflict (id) do nothing;

  insert into public.click (id, name, category, created_at, needs_rotation, streaming_enabled, stream_ttl_days)
  values (v_click, '__ui_demo__ Click', 'family', now(), false, true, 30)
  on conflict (id) do update set streaming_enabled = true, stream_ttl_days = 30;

  insert into public.group_key_version (id, click_id, version, created_at)
  values (v_gkv, v_click, 1, now()) on conflict (id) do nothing;

  insert into public.membership (id, account_id, click_id, can_capture, is_admin, state, created_at, receive_scope)
  values (v_mem, v_uid, v_click, true, true, 'active', now(), 'mine')
  on conflict (id) do update set can_capture=true, state='active', receive_scope='mine';

  insert into public.person (id, display_name, is_self, age_band, created_at)
  values (v_person, '__ui_demo__ child', false, 'child', now()) on conflict (id) do nothing;

  insert into public.guardianship (id, account_id, person_id, role, created_at)
  values (gen_random_uuid(), v_uid, v_person, 'primary', now()) on conflict do nothing;

  insert into public.optin (id, person_id, click_id, state, distribute, opted_in_at, created_at, consent_ref)
  values (gen_random_uuid(), v_person, v_click, 'approved', true, now(), now(), '__ui_demo__')
  on conflict do nothing;
end $$;

-- ============================== TEARDOWN ==============================
-- Uncomment and run to fully remove the demo scenario.
--
-- delete from public.stream_blob_subject
--   where blob_id in (select id from public.stream_blob where click_id='dde00000-0000-4000-a000-0000000000c1');
-- delete from public.stream_blob where click_id='dde00000-0000-4000-a000-0000000000c1';
-- delete from public.distribution_revocation where click_id='dde00000-0000-4000-a000-0000000000c1';
-- delete from public.click_distribution_epoch where click_id='dde00000-0000-4000-a000-0000000000c1';
-- delete from public.optin where person_id='dde00000-0000-4000-a000-0000000000b1';
-- delete from public.guardianship where person_id='dde00000-0000-4000-a000-0000000000b1';
-- delete from public.person where id='dde00000-0000-4000-a000-0000000000b1';
-- delete from public.membership where click_id='dde00000-0000-4000-a000-0000000000c1';
-- delete from public.group_key_version where click_id='dde00000-0000-4000-a000-0000000000c1';
-- delete from public.click where id='dde00000-0000-4000-a000-0000000000c1';
-- delete from public.account where id='dde00000-0000-4000-a000-000000000001';
-- delete from auth.identities where user_id='dde00000-0000-4000-a000-000000000001';
-- delete from auth.users where id='dde00000-0000-4000-a000-000000000001';

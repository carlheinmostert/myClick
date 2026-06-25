-- Streaming relay. Applied via Supabase MCP on the staging branch (2026-06-25); exported to the repo for the audit trail.
-- Original MCP name: 0038_withdrawal_and_reblur_rpcs_revoke_anon. Reflects the schema live on the Supabase staging branch.

-- Follow-up to 0038: explicitly revoke EXECUTE from anon on the four withdrawal/
-- re-blur RPCs (Supabase grants anon EXECUTE by default on new functions; the
-- privacy RPCs must be authenticated-only, matching the Slice D convention for
-- publish_stream_blob / fetch_stream_blob_ciphertext / list_stream). They fail
-- closed for anon regardless (auth.uid() is null -> raise), this is defence-in-depth.
revoke execute on function public.withdraw_distribution(uuid, uuid) from anon;
revoke execute on function public.set_distribution(uuid, uuid, boolean) from anon;
revoke execute on function public.fetch_for_reblur(uuid) from anon;
revoke execute on function public.republish_stream_blob(uuid, text, text, text, uuid[], integer) from anon;

-- RV / Analytics write permissions repair.
--
-- Fixes the consent banner error:
--   Supabase analytics (503): Droit SQL manquant ...
--
-- The rv-analytics Edge Function writes with the server secret key
-- (service_role). If that role lost its table privileges, or if RLS is
-- enforced for every role, each consented visit fails with SQLSTATE 42501
-- (permission denied for table analytics_events).
--
-- Run this whole file in Supabase Dashboard > SQL Editor as project owner.
-- It is idempotent, only touches analytics permissions, and ends with a
-- diagnostic row: every boolean should be true.

-- 1. Schema access for the server role.
grant usage on schema public to service_role;

-- 2. The Edge Function inserts at consent time, then updates the same event
--    with the final active duration on page exit (PostgREST upsert on id).
grant select, insert, update on public.analytics_events to service_role;

-- 3. GeoIP quota function used by the same Edge Function (if it exists).
do $$ begin
  if exists (
    select 1 from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public' and p.proname = 'consume_geoip_limit'
  ) then
    execute 'grant execute on function public.consume_geoip_limit(inet) to service_role';
  end if;
end $$;

-- 4. Explicit RLS policies for service_role. Harmless when service_role
--    already bypasses RLS, and unblocks the upsert when it does not.
drop policy if exists "Service role can read analytics" on public.analytics_events;
create policy "Service role can read analytics"
  on public.analytics_events for select to service_role using (true);

drop policy if exists "Service role can insert analytics" on public.analytics_events;
create policy "Service role can insert analytics"
  on public.analytics_events for insert to service_role with check (true);

drop policy if exists "Service role can update analytics" on public.analytics_events;
create policy "Service role can update analytics"
  on public.analytics_events for update to service_role using (true) with check (true);

-- 5. Diagnostics. Expected: every column true (bypass_rls may be true or false).
select
  has_schema_privilege('service_role', 'public', 'USAGE') as schema_usage,
  has_table_privilege('service_role', 'public.analytics_events', 'SELECT') as can_select,
  has_table_privilege('service_role', 'public.analytics_events', 'INSERT') as can_insert,
  has_table_privilege('service_role', 'public.analytics_events', 'UPDATE') as can_update,
  (select rolbypassrls from pg_roles where rolname = 'service_role') as bypass_rls;

-- If the diagnostics are all true and the banner still reports a 503, the
-- Edge Function is not using a service_role secret. Check
-- Supabase > Edge Functions > Secrets:
--   * RV_ANALYTICS_SECRET_KEY must be a secret key (sb_secret_...) or the
--     legacy service_role JWT (eyJ...), never sb_publishable_...
--   * SITE_ORIGINS must contain the exact public site origin.
-- Then redeploy the function:
--   npx supabase functions deploy rv-analytics --no-verify-jwt --project-ref gkshnhdegrfscficfjye

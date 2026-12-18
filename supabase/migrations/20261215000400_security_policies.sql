-- Remove default client privileges, then grant only what the app needs
revoke all on all tables in schema public from anon, authenticated;
revoke all on all functions in schema public from public, anon, authenticated;
revoke all on all sequences in schema public from anon, authenticated;
alter default privileges in schema public revoke all on tables from anon, authenticated;
alter default privileges in schema public revoke all on sequences from anon, authenticated;
alter default privileges in schema public revoke execute on functions from anon, authenticated;
-- PostgreSQL opens new functions to everyone; that default can only be removed for all schemas
alter default privileges revoke execute on functions from public;
alter default privileges in schema public grant execute on functions to service_role;

-- Owners can read their own rows
do $$
declare t text;
begin
  foreach t in array array[
    'user_preferences', 'consent_records', 'categories', 'tags', 'tasks', 'task_tags', 'criteria_versions',
    'acceptance_criteria', 'evidence', 'evidence_hashes', 'verification_jobs', 'verification_job_evidence',
    'verification_attempts', 'criterion_verification_results', 'challenges', 'challenge_responses',
    'appeals', 'linked_accounts', 'notifications', 'audit_logs', 'user_sync_state', 'sync_tombstones',
    'client_operations', 'device_tokens', 'usage_counters'
  ] loop
    execute format('alter table public.%I enable row level security', t);
    execute format(
      'create policy "owner can read" on public.%I for select to authenticated using (user_id = (select auth.uid()))',
      t
    );
    if t <> 'linked_accounts' then
      execute format('grant select on public.%I to authenticated', t);
    end if;
  end loop;
end $$;

-- Stored provider tokens stay hidden from clients
grant select (id, user_id, provider, provider_account_id, login, scopes, linked_at)
  on public.linked_accounts to authenticated;

-- Clients may only edit their own profile, preferences and read markers
alter table public.profiles enable row level security;
create policy "owner can read" on public.profiles
  for select to authenticated using (id = (select auth.uid()));
create policy "owner can update" on public.profiles
  for update to authenticated using (id = (select auth.uid())) with check (id = (select auth.uid()));
grant select on public.profiles to authenticated;
grant update (display_name, timezone, onboarding_completed_at) on public.profiles to authenticated;

create policy "owner can update" on public.user_preferences
  for update to authenticated using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));
grant update (feedback_style, theme_mode, notifications_enabled, reminder_lead_minutes, evidence_retention_days)
  on public.user_preferences to authenticated;

create policy "owner can update" on public.notifications
  for update to authenticated using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));
grant update (read_at) on public.notifications to authenticated;

grant all on all tables in schema public to service_role;
grant usage, select on all sequences in schema public to service_role;
grant execute on all functions in schema public to service_role;

-- Private evidence bucket; uploads go through the backend
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'evidence', 'evidence', false, 10485760,
  array['image/jpeg', 'image/png', 'image/webp', 'application/pdf', 'text/plain', 'text/markdown']
)
on conflict (id) do update set
  public = excluded.public,
  file_size_limit = excluded.file_size_limit,
  allowed_mime_types = excluded.allowed_mime_types;

create policy "owner can read evidence files" on storage.objects
  for select to authenticated
  using (bucket_id = 'evidence' and (storage.foldername(name))[1] = (select auth.uid())::text);

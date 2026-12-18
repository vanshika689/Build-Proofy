-- Tasks: a reminder chosen by the user, and one follow-up per recurring task
alter table public.tasks add column remind_at timestamptz;
drop index public.tasks_recurrence_source_idx;
create unique index tasks_recurrence_source_key on public.tasks (recurrence_source_id)
  where recurrence_source_id is not null;

-- Criteria: suggestions and optional automatic checks
alter table public.criteria_versions
  add column suggested_subtasks jsonb not null default '[]'
    check (jsonb_typeof(suggested_subtasks) = 'array');
alter table public.acceptance_criteria
  add column evidence_hint text not null default '' check (char_length(evidence_hint) <= 300),
  add column check_spec jsonb check (jsonb_typeof(check_spec) = 'object'),
  add constraint acceptance_criteria_check_method
    check (verification_method <> 'deterministic' or check_spec is not null);

-- Evidence: repositories, permission to test a website, and deletion that keeps history
alter type public.evidence_type add value 'github_repository';
alter table public.evidence
  add column deleted_at timestamptz,
  add column testing_authorized boolean not null default false,
  add column storage_bytes integer not null default 0 check (storage_bytes >= 0),
  alter column content_hash drop not null;
alter table public.evidence drop constraint evidence_check;
alter table public.evidence add constraint evidence_content_present check (
  case
    when deleted_at is not null then
      storage_path is null and external_url is null and text_content is null
      and original_filename is null and content_hash is null and storage_bytes = 0
    when type::text in ('screenshot', 'photo', 'document') then
      storage_path is not null and content_hash is not null
    when type::text in ('website', 'github_commit', 'github_repository') then
      external_url is not null and content_hash is not null
    else text_content is not null and content_hash is not null
  end
);
create index evidence_retention_idx on public.evidence (submitted_at) where deleted_at is null;

-- Jobs: appeals, saved partial work and the day the quota was charged
alter table public.verification_jobs
  add column kind text not null default 'verification' check (kind in ('verification', 'appeal')),
  add column checkpoint jsonb not null default '{}',
  add column usage_period date,
  add column started_at timestamptz;
alter table public.verification_attempts
  add column kind text not null default 'verification' check (kind in ('verification', 'appeal')),
  add column report jsonb not null default '{}',
  add column reduced_mode boolean not null default false;
alter table public.appeals add column job_id uuid;
alter table public.appeals add constraint appeals_job_fkey
  foreign key (job_id, task_id) references public.verification_jobs (id, task_id)
  on delete set null (job_id);

alter table public.notifications drop constraint notifications_kind_check;
alter table public.notifications add constraint notifications_kind_check check (
  kind in ('verification_finished', 'evidence_needed', 'challenge_ready', 'appeal_resolved', 'deadline')
);
alter table public.notifications add column dedupe_key text;
create unique index notifications_dedupe_key on public.notifications (user_id, dedupe_key)
  where dedupe_key is not null;

alter table public.user_preferences
  add column challenges_enabled boolean not null default true,
  add column notify_verification boolean not null default true,
  add column notify_appeals boolean not null default true,
  add column notify_reminders boolean not null default true;
grant update (challenges_enabled, notify_verification, notify_appeals, notify_reminders)
  on public.user_preferences to authenticated;

-- Files to remove later: uploads that never finished, and deleted evidence.
-- There is no link to the account, so files are still removed after the account is gone
create table public.file_cleanup (
  storage_path text primary key,
  user_id uuid not null,
  reason text not null check (reason in ('upload', 'delete')),
  size_bytes integer not null default 0 check (size_bytes >= 0),
  run_after timestamptz not null default now(),
  attempts integer not null default 0,
  created_at timestamptz not null default now()
);
create index file_cleanup_due_idx on public.file_cleanup (run_after);
create index file_cleanup_user_idx on public.file_cleanup (user_id) where reason = 'upload';
alter table public.file_cleanup enable row level security;

create table public.oauth_states (
  state_hash text primary key check (state_hash ~ '^[0-9a-f]{64}$'),
  user_id uuid not null references public.profiles (id) on delete cascade,
  code_verifier text not null,
  scopes text[] not null default '{}',
  expires_at timestamptz not null
);
create index oauth_states_user_idx on public.oauth_states (user_id);
alter table public.oauth_states enable row level security;

revoke all on public.file_cleanup, public.oauth_states from anon, authenticated;
grant all on public.file_cleanup, public.oauth_states to service_role;

create function public.queue_file_cleanup() returns trigger
language plpgsql set search_path = '' as $$
begin
  if old.storage_path is not null
    and (tg_op = 'DELETE' or new.storage_path is distinct from old.storage_path) then
    insert into public.file_cleanup (storage_path, user_id, reason)
    values (old.storage_path, old.user_id, 'delete')
    on conflict (storage_path) do update set reason = 'delete', run_after = now();
  end if;
  return null;
end $$;
create trigger queue_file_cleanup after update of storage_path or delete on public.evidence
  for each row execute function public.queue_file_cleanup();

-- Submitted evidence keeps its content; it can only be erased
create function public.protect_evidence() returns trigger
language plpgsql set search_path = '' as $$
begin
  if old.deleted_at is not null and new.deleted_at is distinct from old.deleted_at then
    raise exception 'deleted evidence cannot be restored' using errcode = 'check_violation';
  end if;
  if (new.id, new.task_id, new.user_id, new.type) is distinct from (old.id, old.task_id, old.user_id, old.type)
    or (new.deleted_at is null and
      (new.storage_path, new.external_url, new.text_content, new.content_hash)
      is distinct from (old.storage_path, old.external_url, old.text_content, old.content_hash)) then
    raise exception 'submitted evidence cannot be changed' using errcode = 'check_violation';
  end if;
  if new.deleted_at is not null and old.deleted_at is null and exists (
    select 1 from public.verification_job_evidence l
    join public.verification_jobs j on j.id = l.job_id
    where l.evidence_id = old.id and j.status in ('queued', 'running')
  ) then
    raise exception 'evidence is being verified' using errcode = 'check_violation';
  end if;
  return new;
end $$;
create trigger protect_evidence before update on public.evidence
  for each row execute function public.protect_evidence();

-- Space used by stored files and uploads in progress
create function public.storage_used(p_user_id uuid) returns bigint
language sql stable set search_path = '' as $$
  select coalesce((select sum(storage_bytes) from public.evidence where user_id = p_user_id), 0)::bigint
    + coalesce((select sum(size_bytes) from public.file_cleanup
                where user_id = p_user_id and reason = 'upload'), 0)::bigint
$$;

-- Next date of a recurring task, at the same local time
create function public.next_due(p_due timestamptz, p_recurrence text, p_timezone text)
returns timestamptz language plpgsql stable set search_path = '' as $$
declare
  local_due timestamp;
  step interval;
  candidate timestamp;
  n integer := 1;
begin
  if not exists (select 1 from pg_catalog.pg_timezone_names where name = p_timezone) then
    p_timezone := 'UTC';
  end if;
  local_due := p_due at time zone p_timezone;
  step := case p_recurrence
    when 'weekly' then interval '7 days' when 'monthly' then interval '1 month' else interval '1 day' end;
  -- Missed dates are skipped, so a late completion does not create overdue copies
  loop
    candidate := local_due + step * n;
    exit when candidate at time zone p_timezone > now()
      and (p_recurrence <> 'weekdays' or extract(isodow from candidate) < 6);
    n := n + 1;
  end loop;
  return candidate at time zone p_timezone;
end $$;
revoke all on function public.queue_file_cleanup(), public.protect_evidence(),
  public.storage_used(uuid), public.next_due(timestamptz, text, text) from public, anon, authenticated;

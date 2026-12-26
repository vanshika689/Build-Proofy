-- Everyday tasks can be ticked off; only tasks that ask for proof are verified.
-- 'done' is never counted as proven, so it has its own time column
alter type public.task_status add value 'done';

alter table public.tasks
  add column requires_proof boolean not null default false,
  add column done_at timestamptz;

-- Tasks that already have proof work keep the proof path
update public.tasks t set requires_proof = true
where exists (select 1 from public.criteria_versions v where v.task_id = t.id)
  or exists (select 1 from public.evidence e where e.task_id = t.id)
  or exists (select 1 from public.verification_jobs j where j.task_id = t.id);

alter table public.tasks
  add constraint tasks_done_without_proof check (status::text <> 'done' or not requires_proof),
  add constraint tasks_done_time check ((status::text = 'done') = (done_at is not null)
    or (status::text = 'archived' and status_before_archive::text = 'done' and done_at is not null));

create index tasks_user_done_idx on public.tasks (user_id, done_at) where done_at is not null;

create or replace function public.is_valid_task_transition(old_status public.task_status, new_status public.task_status)
returns boolean language sql immutable set search_path = '' as $$
  select case old_status::text
    when 'pending' then new_status::text in
      ('in_progress', 'awaiting_evidence', 'verification_queued', 'archived', 'done')
    when 'in_progress' then new_status::text in
      ('pending', 'awaiting_evidence', 'verification_queued', 'archived', 'done')
    when 'awaiting_evidence' then new_status::text in
      ('in_progress', 'verification_queued', 'archived', 'done', 'pending')
    when 'verification_queued' then new_status::text in
      ('verifying', 'in_progress', 'awaiting_evidence', 'archived')
    when 'verifying' then new_status::text in
      ('completed', 'partially_completed', 'uncertain', 'rejected', 'awaiting_evidence', 'verification_queued')
    when 'partially_completed' then new_status::text in
      ('awaiting_evidence', 'verification_queued', 'challenge_pending', 'archived', 'done', 'pending')
    -- Uncertainty never leads to a challenge
    when 'uncertain' then new_status::text in
      ('in_progress', 'awaiting_evidence', 'verification_queued', 'archived', 'done', 'pending')
    when 'rejected' then new_status::text in
      ('awaiting_evidence', 'verification_queued', 'challenge_pending', 'archived', 'done', 'pending')
    when 'challenge_pending' then new_status::text in
      ('in_progress', 'awaiting_evidence', 'verification_queued', 'archived', 'done', 'pending')
    when 'completed' then new_status::text in ('archived', 'pending')
    when 'done' then new_status::text in ('pending', 'archived')
    else false
  end
$$;

create or replace function public.enforce_task_state() returns trigger
language plpgsql set search_path = '' as $$
begin
  if tg_op = 'INSERT' then
    if new.status <> 'pending' or new.verified_progress <> 0 or new.completed_at is not null
      or new.done_at is not null then
      raise exception 'new tasks must start as pending' using errcode = 'check_violation';
    end if;
    if new.active_criteria_version_id is not null then
      raise exception 'new tasks have no confirmed criteria yet' using errcode = 'check_violation';
    end if;
    return new;
  end if;

  if new.user_id <> old.user_id then
    raise exception 'task owner cannot change' using errcode = 'check_violation';
  end if;

  new.status_before_archive := old.status_before_archive;
  new.completed_at := old.completed_at;
  new.done_at := old.done_at;
  new.archived_at := old.archived_at;

  if new.active_criteria_version_id is distinct from old.active_criteria_version_id then
    if old.status = 'completed' or old.status_before_archive = 'completed' then
      raise exception 'criteria of a completed task cannot be changed' using errcode = 'check_violation';
    end if;
    if new.active_criteria_version_id is not null and not exists (
      select 1 from public.criteria_versions
      where id = new.active_criteria_version_id and task_id = new.id and status = 'confirmed'
    ) then
      raise exception 'a task can only use confirmed criteria' using errcode = 'check_violation';
    end if;
  end if;
  -- Progress always comes from recorded results, never from the caller
  new.verified_progress := public.verified_weight(new.id, new.active_criteria_version_id);

  if new.status = old.status then
    return new;
  end if;

  if old.status = 'archived' then
    if new.status is distinct from old.status_before_archive then
      raise exception 'archived task can only return to its previous status' using errcode = 'check_violation';
    end if;
    new.status_before_archive := null;
    new.archived_at := null;
    return new;
  end if;

  if not public.is_valid_task_transition(old.status, new.status) then
    raise exception 'invalid task transition: % to %', old.status, new.status using errcode = 'check_violation';
  end if;

  if new.status = 'completed' then
    -- The lock stops the criteria being replaced at the same moment
    perform 1 from public.criteria_versions where id = new.active_criteria_version_id for share;
    if new.active_criteria_version_id is null
      or not public.has_passing_attempt(new.id, new.active_criteria_version_id) then
      raise exception 'task cannot be completed without a passing verification' using errcode = 'check_violation';
    end if;
    new.completed_at := now();
  elsif new.status = 'done' then
    new.done_at := now();
  elsif new.status = 'archived' then
    new.status_before_archive := old.status;
    new.archived_at := now();
  elsif old.status in ('done', 'completed') then
    -- Reopened: earlier results stay in the history, but the task no longer counts as finished
    new.completed_at := null;
    new.done_at := null;
  end if;
  return new;
end $$;

-- Planning challenges are no longer part of the main flow; they can still be switched on
alter table public.user_preferences alter column challenges_enabled set default false;
update public.user_preferences set challenges_enabled = false where challenges_enabled;

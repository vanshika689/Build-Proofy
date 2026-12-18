create function public.set_updated_at() returns trigger
language plpgsql set search_path = '' as $$
begin
  new.updated_at := now();
  return new;
end $$;

create trigger set_updated_at before update on public.profiles
  for each row execute function public.set_updated_at();
create trigger set_updated_at before update on public.user_preferences
  for each row execute function public.set_updated_at();
create trigger set_updated_at before update on public.categories
  for each row execute function public.set_updated_at();
create trigger set_updated_at before update on public.tasks
  for each row execute function public.set_updated_at();
create trigger set_updated_at before update on public.verification_jobs
  for each row execute function public.set_updated_at();

-- Create profile rows on signup
create function public.handle_new_user() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  insert into public.profiles (id, display_name)
  values (new.id, nullif(left(btrim(coalesce(new.raw_user_meta_data ->> 'display_name', '')), 80), ''));
  insert into public.user_preferences (user_id) values (new.id);
  return new;
end $$;
create trigger on_auth_user_created after insert on auth.users
  for each row execute function public.handle_new_user();

-- Allowed task transitions, excluding restore from archive
create function public.is_valid_task_transition(old_status public.task_status, new_status public.task_status)
returns boolean language sql immutable set search_path = '' as $$
  select case old_status::text
    when 'pending' then new_status::text in
      ('in_progress', 'awaiting_evidence', 'verification_queued', 'archived')
    when 'in_progress' then new_status::text in
      ('pending', 'awaiting_evidence', 'verification_queued', 'archived')
    when 'awaiting_evidence' then new_status::text in
      ('in_progress', 'verification_queued', 'archived')
    when 'verification_queued' then new_status::text in
      ('verifying', 'in_progress', 'awaiting_evidence', 'archived')
    when 'verifying' then new_status::text in
      ('completed', 'partially_completed', 'uncertain', 'rejected', 'awaiting_evidence', 'verification_queued')
    when 'partially_completed' then new_status::text in
      ('awaiting_evidence', 'verification_queued', 'challenge_pending', 'archived')
    -- Uncertainty never leads to a challenge
    when 'uncertain' then new_status::text in
      ('in_progress', 'awaiting_evidence', 'verification_queued', 'archived')
    when 'rejected' then new_status::text in
      ('awaiting_evidence', 'verification_queued', 'challenge_pending', 'archived')
    when 'challenge_pending' then new_status::text in
      ('in_progress', 'awaiting_evidence', 'verification_queued', 'archived')
    when 'completed' then new_status::text = 'archived'
    else false
  end
$$;

-- Completion needs a recorded attempt where every mandatory criterion passed
create function public.has_passing_attempt(p_task_id uuid, p_version_id uuid)
returns boolean language sql stable set search_path = '' as $$
  select exists (
    select 1
    from public.verification_attempts a
    join public.criteria_versions v on v.id = a.criteria_version_id and v.status = 'confirmed'
    where a.task_id = p_task_id
      and a.criteria_version_id = p_version_id
      and a.outcome = 'accepted'
      and a.attempt_number = (
        select max(latest.attempt_number) from public.verification_attempts latest
        where latest.task_id = p_task_id
      )
      and exists (select 1 from public.acceptance_criteria c where c.criteria_version_id = p_version_id)
      and not exists (
        select 1
        from public.acceptance_criteria c
        left join public.criterion_verification_results r
          on r.criterion_id = c.id and r.attempt_id = a.id
        where c.criteria_version_id = p_version_id
          and c.is_mandatory
          and r.verdict is distinct from 'passed'
      )
  )
$$;

-- Weight of the criteria that passed in the latest attempt; service failures do not count
create function public.verified_weight(p_task_id uuid, p_version_id uuid)
returns smallint language sql stable set search_path = '' as $$
  select coalesce(sum(c.weight), 0)::smallint
  from public.acceptance_criteria c
  join public.criterion_verification_results r on r.criterion_id = c.id and r.verdict = 'passed'
  where c.criteria_version_id = p_version_id
    and r.attempt_id = (
      select a.id from public.verification_attempts a
      where a.task_id = p_task_id
        and a.criteria_version_id = p_version_id
        and a.outcome <> 'infrastructure_error'
      order by a.attempt_number desc limit 1
    )
$$;

create function public.enforce_task_state() returns trigger
language plpgsql set search_path = '' as $$
begin
  if tg_op = 'INSERT' then
    if new.status <> 'pending' or new.verified_progress <> 0 or new.completed_at is not null then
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
  elsif new.status = 'archived' then
    new.status_before_archive := old.status;
    new.archived_at := now();
  end if;
  return new;
end $$;
create trigger enforce_task_state before insert or update on public.tasks
  for each row execute function public.enforce_task_state();

-- Confirmed versions are frozen and must total 100
create function public.enforce_criteria_version() returns trigger
language plpgsql set search_path = '' as $$
declare total integer;
begin
  if tg_op = 'INSERT' then
    if new.status <> 'draft' then
      raise exception 'criteria versions must start as draft' using errcode = 'check_violation';
    end if;
    return new;
  end if;

  if old.status = 'draft' and new.status = 'confirmed' then
    select coalesce(sum(weight), 0) into total
    from public.acceptance_criteria where criteria_version_id = new.id;
    if total <> 100 then
      raise exception 'criterion weights must total 100, got %', total using errcode = 'check_violation';
    end if;
    if not exists (
      select 1 from public.acceptance_criteria where criteria_version_id = new.id and is_mandatory
    ) then
      raise exception 'at least one criterion must be mandatory' using errcode = 'check_violation';
    end if;
  elsif old.status = 'confirmed' and new.status = 'superseded' then
    if (to_jsonb(new) - 'status') <> (to_jsonb(old) - 'status') then
      raise exception 'confirmed criteria cannot be changed' using errcode = 'check_violation';
    end if;
    if exists (
      select 1 from public.tasks
      where active_criteria_version_id = old.id
        and (status = 'completed' or status_before_archive = 'completed')
    ) then
      raise exception 'criteria of a completed task cannot be changed' using errcode = 'check_violation';
    end if;
  elsif not (old.status = 'draft' and new.status = 'draft') then
    raise exception 'confirmed criteria cannot be changed' using errcode = 'check_violation';
  end if;
  return new;
end $$;
create trigger enforce_criteria_version before insert or update on public.criteria_versions
  for each row execute function public.enforce_criteria_version();

create function public.freeze_confirmed_criteria() returns trigger
language plpgsql set search_path = '' as $$
declare
  version_ids uuid[];
  version_id uuid;
  version_status text;
begin
  if tg_op = 'INSERT' then
    version_ids := array[new.criteria_version_id];
  elsif tg_op = 'DELETE' then
    version_ids := array[old.criteria_version_id];
  else
    version_ids := array[old.criteria_version_id, new.criteria_version_id];
  end if;

  -- The lock stops edits racing with confirmation; a missing row means a cascade delete
  foreach version_id in array version_ids loop
    select status into version_status
    from public.criteria_versions where id = version_id for update;
    if found and version_status <> 'draft' then
      raise exception 'confirmed criteria cannot be changed' using errcode = 'check_violation';
    end if;
  end loop;

  if tg_op = 'DELETE' then
    return old;
  end if;
  return new;
end $$;
create trigger freeze_confirmed_criteria before insert or update or delete on public.acceptance_criteria
  for each row execute function public.freeze_confirmed_criteria();

-- Runs after stamp_change, whose counter lock makes one user's changes take turns
create function public.reject_subtask_loop() returns trigger
language plpgsql set search_path = '' as $$
begin
  if exists (
    with recursive ancestors (id) as (
      select new.parent_task_id
      union
      select t.parent_task_id from public.tasks t join ancestors a on t.id = a.id
      where t.parent_task_id is not null
    )
    select 1 from ancestors where id = new.id
  ) then
    raise exception 'a task cannot be placed under its own subtask' using errcode = 'check_violation';
  end if;
  return new;
end $$;
create trigger subtask_loop_check before insert or update of parent_task_id on public.tasks
  for each row when (new.parent_task_id is not null)
  execute function public.reject_subtask_loop();

-- Only confirmed criteria can be verified, and a job keeps the criteria it started with
create function public.enforce_job_criteria() returns trigger
language plpgsql set search_path = '' as $$
begin
  if tg_op = 'UPDATE' then
    if (new.task_id, new.criteria_version_id) is distinct from (old.task_id, old.criteria_version_id) then
      raise exception 'the criteria of a job cannot be changed' using errcode = 'check_violation';
    end if;
    return new;
  end if;
  perform 1 from public.criteria_versions
  where id = new.criteria_version_id and status = 'confirmed' for share;
  if not found then
    raise exception 'verification needs confirmed criteria' using errcode = 'check_violation';
  end if;
  return new;
end $$;
create trigger enforce_job_criteria before insert or update on public.verification_jobs
  for each row execute function public.enforce_job_criteria();

create function public.enforce_attempt() returns trigger
language plpgsql set search_path = '' as $$
begin
  if not exists (
    select 1 from public.verification_jobs
    where id = new.job_id and criteria_version_id = new.criteria_version_id
  ) then
    raise exception 'an attempt must use the criteria of its job' using errcode = 'check_violation';
  end if;
  if new.attempt_number <> 1 + (
    select coalesce(max(attempt_number), 0) from public.verification_attempts where task_id = new.task_id
  ) then
    raise exception 'attempt % is not the next attempt', new.attempt_number using errcode = 'check_violation';
  end if;
  new.recorded_in := pg_current_xact_id();
  return new;
end $$;
create trigger enforce_attempt before insert on public.verification_attempts
  for each row execute function public.enforce_attempt();

create function public.seal_attempt_results() returns trigger
language plpgsql set search_path = '' as $$
begin
  if not exists (
    select 1 from public.verification_attempts
    where id = new.attempt_id and recorded_in = pg_current_xact_id()
  ) then
    raise exception 'results of a recorded attempt cannot be modified' using errcode = 'check_violation';
  end if;
  return new;
end $$;
create trigger seal_attempt_results before insert on public.criterion_verification_results
  for each row execute function public.seal_attempt_results();

-- History tables are append-only
create function public.reject_update() returns trigger
language plpgsql set search_path = '' as $$
begin
  raise exception '% records cannot be modified', tg_table_name using errcode = 'check_violation';
end $$;
create trigger reject_update before update on public.audit_logs
  for each row execute function public.reject_update();
create trigger reject_update before update on public.consent_records
  for each row execute function public.reject_update();

create trigger reject_update before update on public.verification_attempts
  for each row execute function public.reject_update();
create trigger reject_update before update on public.criterion_verification_results
  for each row execute function public.reject_update();

-- History disappears only together with the task or account it belongs to
create function public.protect_history() returns trigger
language plpgsql set search_path = '' as $$
declare kept boolean;
begin
  if tg_table_name in ('audit_logs', 'consent_records') then
    kept := old.user_id is null or exists (select 1 from public.profiles where id = old.user_id);
  elsif tg_table_name = 'criterion_verification_results' then
    kept := exists (
      select 1 from public.verification_attempts a join public.tasks t on t.id = a.task_id
      where a.id = old.attempt_id
    );
  else
    kept := exists (select 1 from public.tasks where id = old.task_id);
  end if;
  if kept then
    raise exception '% records cannot be deleted', tg_table_name using errcode = 'check_violation';
  end if;
  return old;
end $$;
create trigger protect_history before delete on public.audit_logs
  for each row execute function public.protect_history();
create trigger protect_history before delete on public.consent_records
  for each row execute function public.protect_history();
create trigger protect_history before delete on public.verification_attempts
  for each row execute function public.protect_history();
create trigger protect_history before delete on public.criterion_verification_results
  for each row execute function public.protect_history();
create trigger protect_history before delete on public.criteria_versions
  for each row when (old.status <> 'draft') execute function public.protect_history();

-- Emptying a table skips the row rules above
create function public.reject_truncate() returns trigger
language plpgsql set search_path = '' as $$
begin
  raise exception '% cannot be emptied', tg_table_name using errcode = 'check_violation';
end $$;
create trigger reject_truncate before truncate on public.audit_logs
  for each statement execute function public.reject_truncate();
create trigger reject_truncate before truncate on public.consent_records
  for each statement execute function public.reject_truncate();
create trigger reject_truncate before truncate on public.criteria_versions
  for each statement execute function public.reject_truncate();
create trigger reject_truncate before truncate on public.verification_attempts
  for each statement execute function public.reject_truncate();
create trigger reject_truncate before truncate on public.criterion_verification_results
  for each statement execute function public.reject_truncate();

-- Give every changed row the next number in its owner's change counter
create function public.next_change(p_user_id uuid) returns bigint
language sql set search_path = '' as $$
  insert into public.user_sync_state as s (user_id, last_change) values (p_user_id, 1)
  on conflict (user_id) do update set last_change = s.last_change + 1
  returning last_change
$$;

create function public.stamp_change() returns trigger
language plpgsql set search_path = '' as $$
begin
  -- The profile is already gone while an account is being deleted
  if not exists (select 1 from public.profiles where id = new.user_id) then
    return new;
  end if;
  new.change_seq := public.next_change(new.user_id);
  if tg_table_name = 'tasks' and tg_op = 'UPDATE' then
    new.version := old.version + 1;
  end if;
  return new;
end $$;
create trigger stamp_change before insert or update on public.tasks
  for each row execute function public.stamp_change();
create trigger stamp_change before insert or update on public.categories
  for each row execute function public.stamp_change();
create trigger stamp_change before insert or update on public.tags
  for each row execute function public.stamp_change();

create function public.record_tombstone() returns trigger
language plpgsql set search_path = '' as $$
begin
  if exists (select 1 from public.profiles where id = old.user_id) then
    insert into public.sync_tombstones (user_id, entity_type, entity_id, change_seq)
    values (old.user_id, tg_table_name, old.id, public.next_change(old.user_id))
    on conflict (user_id, entity_type, entity_id)
      do update set change_seq = excluded.change_seq, deleted_at = now();
  end if;
  return null;
end $$;
create trigger record_tombstone after delete on public.tasks
  for each row execute function public.record_tombstone();
create trigger record_tombstone after delete on public.categories
  for each row execute function public.record_tombstone();
create trigger record_tombstone after delete on public.tags
  for each row execute function public.record_tombstone();

-- A tag change counts as a change to its task
create function public.touch_tagged_task() returns trigger
language plpgsql set search_path = '' as $$
begin
  update public.tasks set updated_at = now()
  where id = case when tg_op = 'DELETE' then old.task_id else new.task_id end;
  return null;
end $$;
create trigger touch_tagged_task after insert or delete on public.task_tags
  for each row execute function public.touch_tagged_task();

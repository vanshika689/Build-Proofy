create table public.evidence (
  id uuid primary key default gen_random_uuid(),
  task_id uuid not null,
  user_id uuid not null,
  type public.evidence_type not null,
  status text not null default 'submitted'
    check (status in ('submitted', 'processing', 'accepted', 'uncertain', 'rejected', 'failed')),
  storage_path text,
  external_url text check (char_length(external_url) <= 2048),
  text_content text check (char_length(text_content) <= 20000),
  original_filename text check (char_length(original_filename) <= 255),
  mime_type text,
  size_bytes integer check (size_bytes > 0),
  content_hash text not null check (content_hash ~ '^[0-9a-f]{64}$'),
  metadata jsonb not null default '{}',
  submitted_at timestamptz not null default now(),
  file_deleted_at timestamptz,
  unique (id, user_id),
  unique (id, task_id),
  check (
    (type in ('screenshot', 'photo', 'document') and (storage_path is not null or file_deleted_at is not null))
    or (type in ('website', 'github_commit') and external_url is not null)
    or (type = 'text' and text_content is not null)
  ),
  check (storage_path is null or storage_path like user_id::text || '/%'),
  foreign key (task_id, user_id) references public.tasks (id, user_id) on delete cascade
);
create index evidence_task_idx on public.evidence (task_id, submitted_at desc);
create index evidence_user_hash_idx on public.evidence (user_id, content_hash);

create table public.evidence_hashes (
  id uuid primary key default gen_random_uuid(),
  evidence_id uuid not null,
  user_id uuid not null,
  algorithm text not null check (algorithm in ('sha256', 'phash64', 'git_commit')),
  value text not null check (char_length(value) between 16 and 128),
  created_at timestamptz not null default now(),
  unique (evidence_id, algorithm),
  foreign key (evidence_id, user_id) references public.evidence (id, user_id) on delete cascade
);
create index evidence_hashes_lookup_idx on public.evidence_hashes (user_id, algorithm, value);

-- Background job queue
create table public.verification_jobs (
  id uuid primary key default gen_random_uuid(),
  task_id uuid not null,
  user_id uuid not null,
  criteria_version_id uuid not null,
  status text not null default 'queued'
    check (status in ('queued', 'running', 'succeeded', 'failed', 'cancelled')),
  stage text not null default 'queued'
    check (stage in ('queued', 'validation', 'authenticity', 'semantic', 'decision', 'done')),
  idempotency_key text not null check (char_length(idempotency_key) between 8 and 128),
  attempt_count smallint not null default 0 check (attempt_count >= 0),
  max_attempts smallint not null default 3 check (max_attempts between 1 and 10),
  run_after timestamptz not null default now(),
  locked_by text,
  locked_until timestamptz,
  cancel_requested boolean not null default false,
  waiting_reason text check (waiting_reason in ('quota', 'provider_unavailable', 'server_busy')),
  last_error text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  finished_at timestamptz,
  unique (user_id, idempotency_key),
  unique (id, task_id),
  check ((status = 'running') = (locked_until is not null)),
  foreign key (task_id, user_id) references public.tasks (id, user_id) on delete cascade,
  foreign key (criteria_version_id, task_id) references public.criteria_versions (id, task_id) on delete cascade
);
create unique index verification_jobs_one_active on public.verification_jobs (task_id)
  where status in ('queued', 'running');
create index verification_jobs_queue_idx on public.verification_jobs (run_after)
  where status in ('queued', 'running');

create table public.verification_job_evidence (
  job_id uuid not null,
  evidence_id uuid not null,
  task_id uuid not null,
  user_id uuid not null,
  primary key (job_id, evidence_id),
  foreign key (job_id, task_id) references public.verification_jobs (id, task_id) on delete cascade,
  foreign key (evidence_id, task_id) references public.evidence (id, task_id) on delete cascade,
  foreign key (evidence_id, user_id) references public.evidence (id, user_id) on delete cascade
);
create index verification_job_evidence_evidence_idx on public.verification_job_evidence (evidence_id);

create table public.verification_attempts (
  id uuid primary key default gen_random_uuid(),
  job_id uuid not null unique,
  task_id uuid not null,
  user_id uuid not null,
  criteria_version_id uuid not null,
  attempt_number integer not null check (attempt_number > 0),
  outcome text not null
    check (outcome in (
      'accepted', 'partially_completed', 'rejected', 'uncertain',
      'additional_evidence_required', 'infrastructure_error'
    )),
  progress smallint not null check (progress between 0 and 100),
  summary text not null default '',
  authenticity_signals jsonb not null default '[]' check (jsonb_typeof(authenticity_signals) = 'array'),
  model_provider text,
  model_name text,
  started_at timestamptz not null,
  finished_at timestamptz not null default now(),
  -- Transaction that saved the attempt; its results must arrive in the same one
  recorded_in xid8 not null default pg_current_xact_id(),
  unique (task_id, attempt_number),
  unique (id, task_id),
  unique (id, user_id),
  unique (id, criteria_version_id),
  check (finished_at >= started_at),
  foreign key (job_id, task_id) references public.verification_jobs (id, task_id) on delete cascade,
  foreign key (task_id, user_id) references public.tasks (id, user_id) on delete cascade,
  foreign key (criteria_version_id, task_id) references public.criteria_versions (id, task_id) on delete cascade
);
create index verification_attempts_user_idx on public.verification_attempts (user_id, finished_at desc);

create table public.criterion_verification_results (
  attempt_id uuid not null,
  criterion_id uuid not null,
  criteria_version_id uuid not null,
  user_id uuid not null,
  verdict text not null check (verdict in ('passed', 'failed', 'uncertain')),
  basis text not null
    check (basis in ('verified_fact', 'model_assessment', 'combined', 'carried_over', 'no_evidence')),
  confidence numeric(4, 3) check (confidence between 0 and 1),
  reasoning text not null default '',
  missing_information jsonb not null default '[]' check (jsonb_typeof(missing_information) = 'array'),
  evidence_ids uuid[] not null default '{}',
  primary key (attempt_id, criterion_id),
  foreign key (attempt_id, criteria_version_id)
    references public.verification_attempts (id, criteria_version_id) on delete cascade,
  foreign key (attempt_id, user_id) references public.verification_attempts (id, user_id) on delete cascade,
  foreign key (criterion_id, criteria_version_id)
    references public.acceptance_criteria (id, criteria_version_id) on delete cascade
);
create index criterion_results_criterion_idx on public.criterion_verification_results (criterion_id);

create table public.challenges (
  id uuid primary key default gen_random_uuid(),
  task_id uuid not null,
  user_id uuid not null,
  attempt_id uuid not null unique,
  kind text not null
    check (kind in ('identify_gaps', 'explain_blocker', 'completion_plan', 'concept_question', 'extra_evidence')),
  style public.feedback_style not null,
  feedback text not null check (char_length(feedback) between 1 and 1000),
  prompt text not null check (char_length(prompt) between 1 and 1000),
  status text not null default 'open' check (status in ('open', 'completed', 'cancelled')),
  created_at timestamptz not null default now(),
  completed_at timestamptz,
  unique (id, user_id),
  check ((status = 'completed') = (completed_at is not null)),
  foreign key (attempt_id, task_id) references public.verification_attempts (id, task_id) on delete cascade,
  foreign key (task_id, user_id) references public.tasks (id, user_id) on delete cascade
);
create unique index challenges_one_open on public.challenges (task_id) where status = 'open';

create table public.challenge_responses (
  id uuid primary key default gen_random_uuid(),
  challenge_id uuid not null,
  user_id uuid not null,
  response text not null check (char_length(btrim(response)) between 1 and 4000),
  accepted boolean not null,
  review_note text not null default '',
  created_at timestamptz not null default now(),
  foreign key (challenge_id, user_id) references public.challenges (id, user_id) on delete cascade
);
create index challenge_responses_challenge_idx on public.challenge_responses (challenge_id, created_at);

create table public.appeals (
  id uuid primary key default gen_random_uuid(),
  task_id uuid not null,
  user_id uuid not null,
  attempt_id uuid not null unique,
  reason text not null check (char_length(btrim(reason)) between 1 and 2000),
  status text not null default 'open' check (status in ('open', 'upheld', 'overturned', 'cancelled')),
  result_attempt_id uuid,
  created_at timestamptz not null default now(),
  resolved_at timestamptz,
  check ((status = 'open') = (resolved_at is null)),
  foreign key (attempt_id, task_id) references public.verification_attempts (id, task_id) on delete cascade,
  foreign key (result_attempt_id, task_id)
    references public.verification_attempts (id, task_id) on delete set null (result_attempt_id),
  foreign key (task_id, user_id) references public.tasks (id, user_id) on delete cascade
);
create unique index appeals_one_open on public.appeals (task_id) where status = 'open';

create table public.linked_accounts (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles (id) on delete cascade,
  provider text not null check (provider = 'github'),
  provider_account_id text not null,
  login text not null,
  access_token_encrypted text,
  scopes text[] not null default '{}',
  linked_at timestamptz not null default now(),
  unique (user_id, provider),
  unique (provider, provider_account_id)
);

create table public.notifications (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles (id) on delete cascade,
  task_id uuid,
  kind text not null check (kind in ('verification_finished', 'challenge_ready', 'appeal_resolved', 'deadline')),
  title text not null check (char_length(title) <= 160),
  body text not null default '' check (char_length(body) <= 500),
  read_at timestamptz,
  created_at timestamptz not null default now(),
  foreign key (task_id, user_id) references public.tasks (id, user_id) on delete cascade
);
create index notifications_user_idx on public.notifications (user_id, created_at desc);

create table public.audit_logs (
  id bigint generated always as identity primary key,
  user_id uuid references public.profiles (id) on delete cascade,
  entity_type text not null,
  entity_id uuid,
  action text not null,
  details jsonb not null default '{}',
  created_at timestamptz not null default now()
);
create index audit_logs_user_idx on public.audit_logs (user_id, created_at desc);
create index audit_logs_entity_idx on public.audit_logs (entity_type, entity_id);

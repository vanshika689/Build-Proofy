-- Shared enum types
create type public.task_status as enum (
  'pending', 'in_progress', 'awaiting_evidence', 'verification_queued', 'verifying',
  'partially_completed', 'uncertain', 'rejected', 'challenge_pending', 'completed', 'archived'
);
create type public.task_priority as enum ('low', 'medium', 'high', 'urgent');
create type public.feedback_style as enum ('supportive', 'direct', 'humorous', 'professional');
create type public.evidence_type as enum ('screenshot', 'photo', 'text', 'website', 'github_commit', 'document');
create type public.verification_method as enum ('deterministic', 'model', 'hybrid');

create table public.profiles (
  id uuid primary key references auth.users (id) on delete cascade,
  display_name text check (char_length(display_name) between 1 and 80),
  timezone text not null default 'UTC' check (char_length(timezone) <= 64),
  onboarding_completed_at timestamptz,
  analysis_consent_at timestamptz,
  analysis_consent_version text check (char_length(analysis_consent_version) <= 20),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table public.user_preferences (
  user_id uuid primary key references public.profiles (id) on delete cascade,
  feedback_style public.feedback_style not null default 'supportive',
  theme_mode text not null default 'system' check (theme_mode in ('system', 'light', 'dark')),
  notifications_enabled boolean not null default true,
  reminder_lead_minutes integer not null default 60 check (reminder_lead_minutes between 0 and 10080),
  evidence_retention_days integer default 90 check (evidence_retention_days between 1 and 3650),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

-- Full consent history; the profile columns hold only the current state
create table public.consent_records (
  id bigint generated always as identity primary key,
  user_id uuid not null references public.profiles (id) on delete cascade,
  purpose text not null default 'evidence_analysis' check (purpose = 'evidence_analysis'),
  action text not null check (action in ('granted', 'withdrawn')),
  policy_version text not null check (char_length(btrim(policy_version)) between 1 and 20),
  created_at timestamptz not null default now()
);
create index consent_records_user_idx on public.consent_records (user_id, created_at desc);

create table public.categories (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles (id) on delete cascade,
  name text not null check (char_length(btrim(name)) between 1 and 40),
  color text not null default '#3D5A80' check (color ~ '^#[0-9A-Fa-f]{6}$'),
  change_seq bigint not null default 0,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (id, user_id)
);
create unique index categories_user_name_key on public.categories (user_id, lower(btrim(name)));

create table public.tags (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles (id) on delete cascade,
  name text not null check (char_length(btrim(name)) between 1 and 30),
  change_seq bigint not null default 0,
  created_at timestamptz not null default now(),
  unique (id, user_id)
);
create unique index tags_user_name_key on public.tags (user_id, lower(btrim(name)));

-- Composite foreign keys keep every related row under the same owner
create table public.tasks (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles (id) on delete cascade,
  parent_task_id uuid,
  category_id uuid,
  title text not null check (char_length(btrim(title)) between 1 and 160),
  description text not null default '' check (char_length(description) <= 5000),
  priority public.task_priority not null default 'medium',
  status public.task_status not null default 'pending',
  status_before_archive public.task_status,
  due_at timestamptz,
  recurrence text check (recurrence in ('daily', 'weekdays', 'weekly', 'monthly')),
  recurrence_source_id uuid,
  active_criteria_version_id uuid,
  verified_progress smallint not null default 0 check (verified_progress between 0 and 100),
  version integer not null default 1,
  change_seq bigint not null default 0,
  completed_at timestamptz,
  archived_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (id, user_id),
  check (parent_task_id is null or parent_task_id <> id),
  check (recurrence is null or due_at is not null),
  check ((status = 'archived') = (archived_at is not null)),
  foreign key (parent_task_id, user_id) references public.tasks (id, user_id) on delete cascade,
  foreign key (category_id, user_id) references public.categories (id, user_id) on delete set null (category_id),
  foreign key (recurrence_source_id, user_id) references public.tasks (id, user_id)
    on delete set null (recurrence_source_id)
);
create index tasks_user_status_idx on public.tasks (user_id, status);
create index tasks_user_due_idx on public.tasks (user_id, due_at) where due_at is not null;
create index tasks_user_completed_idx on public.tasks (user_id, completed_at) where completed_at is not null;
create index tasks_parent_idx on public.tasks (parent_task_id) where parent_task_id is not null;
create index tasks_category_idx on public.tasks (category_id) where category_id is not null;
create index tasks_recurrence_source_idx on public.tasks (recurrence_source_id) where recurrence_source_id is not null;

create table public.task_tags (
  task_id uuid not null,
  tag_id uuid not null,
  user_id uuid not null,
  primary key (task_id, tag_id),
  foreign key (task_id, user_id) references public.tasks (id, user_id) on delete cascade,
  foreign key (tag_id, user_id) references public.tags (id, user_id) on delete cascade
);
create index task_tags_tag_idx on public.task_tags (tag_id);

create table public.criteria_versions (
  id uuid primary key default gen_random_uuid(),
  task_id uuid not null,
  user_id uuid not null,
  version_number integer not null check (version_number > 0),
  status text not null default 'draft' check (status in ('draft', 'confirmed', 'superseded')),
  source text not null check (source in ('generated', 'manual', 'edited')),
  clarifying_questions jsonb not null default '[]' check (jsonb_typeof(clarifying_questions) = 'array'),
  suggested_rewrite text,
  confirmed_at timestamptz,
  created_at timestamptz not null default now(),
  unique (task_id, version_number),
  unique (id, task_id),
  unique (id, user_id),
  check ((status = 'draft') = (confirmed_at is null)),
  foreign key (task_id, user_id) references public.tasks (id, user_id) on delete cascade
);
create unique index criteria_versions_one_draft on public.criteria_versions (task_id) where status = 'draft';
create unique index criteria_versions_one_confirmed on public.criteria_versions (task_id) where status = 'confirmed';

alter table public.tasks
  add constraint tasks_active_criteria_fkey foreign key (active_criteria_version_id, id)
  references public.criteria_versions (id, task_id) on delete set null (active_criteria_version_id)
  deferrable initially deferred;

create table public.acceptance_criteria (
  id uuid primary key default gen_random_uuid(),
  criteria_version_id uuid not null,
  user_id uuid not null,
  position smallint not null check (position between 1 and 20),
  description text not null check (char_length(btrim(description)) between 3 and 500),
  weight smallint not null check (weight between 1 and 100),
  is_mandatory boolean not null default true,
  evidence_types public.evidence_type[] not null check (cardinality(evidence_types) > 0),
  verification_method public.verification_method not null default 'hybrid',
  unique (criteria_version_id, position),
  unique (id, criteria_version_id),
  foreign key (criteria_version_id, user_id)
    references public.criteria_versions (id, user_id) on delete cascade
);

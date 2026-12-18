-- Per-user change counter for incremental sync
create table public.user_sync_state (
  user_id uuid primary key references public.profiles (id) on delete cascade,
  last_change bigint not null default 0
);

create table public.sync_tombstones (
  user_id uuid not null references public.profiles (id) on delete cascade,
  entity_type text not null check (entity_type in ('tasks', 'categories', 'tags')),
  entity_id uuid not null,
  change_seq bigint not null,
  deleted_at timestamptz not null default now(),
  primary key (user_id, entity_type, entity_id)
);
create index sync_tombstones_change_idx on public.sync_tombstones (user_id, change_seq);
create index tasks_change_idx on public.tasks (user_id, change_seq);
create index categories_change_idx on public.categories (user_id, change_seq);
create index tags_change_idx on public.tags (user_id, change_seq);

-- Processed client operations, so a replayed request has no second effect
create table public.client_operations (
  user_id uuid not null references public.profiles (id) on delete cascade,
  operation_id uuid not null,
  request_hash text not null check (request_hash ~ '^[0-9a-f]{64}$'),
  response_status smallint not null,
  response_body jsonb not null default '{}',
  created_at timestamptz not null default now(),
  primary key (user_id, operation_id)
);
create index client_operations_created_idx on public.client_operations (created_at);

create table public.device_tokens (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles (id) on delete cascade,
  token text not null unique check (char_length(token) between 1 and 4096),
  platform text not null default 'android' check (platform = 'android'),
  created_at timestamptz not null default now(),
  last_seen_at timestamptz not null default now()
);
create index device_tokens_user_idx on public.device_tokens (user_id);

-- Daily usage; a null user_id is the global counter
create table public.usage_counters (
  id bigint generated always as identity primary key,
  user_id uuid references public.profiles (id) on delete cascade,
  metric text not null check (char_length(metric) between 1 and 60),
  period date not null,
  used bigint not null default 0 check (used >= 0),
  unique nulls not distinct (user_id, metric, period)
);
create index usage_counters_period_idx on public.usage_counters (period);

-- Returns the reserved period, or null when the limit would be exceeded
create function public.reserve_usage(p_user_id uuid, p_metric text, p_amount bigint, p_limit bigint)
returns date language plpgsql set search_path = '' as $$
declare
  current_period date := (now() at time zone 'utc')::date;
  reserved date;
begin
  if p_amount <= 0 or p_limit < 0 then
    raise exception 'invalid usage reservation' using errcode = 'check_violation';
  end if;
  if p_amount > p_limit then
    return null;
  end if;
  insert into public.usage_counters as c (user_id, metric, period, used)
  values (p_user_id, p_metric, current_period, p_amount)
  on conflict (user_id, metric, period) do update
    set used = c.used + excluded.used
    where c.used + excluded.used <= p_limit
  returning c.period into reserved;
  return reserved;
end $$;

-- Replaces a reservation with the amount actually used
create function public.settle_usage(
  p_user_id uuid, p_metric text, p_period date, p_reserved bigint, p_actual bigint
) returns void language sql set search_path = '' as $$
  update public.usage_counters
  set used = greatest(0, used - p_reserved + greatest(0, p_actual))
  where user_id is not distinct from p_user_id and metric = p_metric and period = p_period
$$;

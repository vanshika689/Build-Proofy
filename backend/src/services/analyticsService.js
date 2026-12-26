// Every figure is counted from stored rows, in the user's own time zone
export function createAnalyticsService({ database }) {
  return {
    async summary(userId) {
      const zone = await database.query(
        `select case when exists (select 1 from pg_timezone_names n where n.name = p.timezone)
           then p.timezone else 'UTC' end as zone from profiles p where id = $1`,
        [userId],
      );
      const timezone = zone.rows[0].zone;

      const totals = await database.query(
        `select count(*)::int as total,
           count(*) filter (where status = 'completed')::int as completed,
           count(*) filter (where status = 'done')::int as done,
           count(*) filter (where status in ('pending', 'in_progress'))::int as pending,
           count(*) filter (where status = 'awaiting_evidence')::int as "awaitingEvidence",
           count(*) filter (where status in ('verification_queued', 'verifying'))::int as "awaitingVerification",
           count(*) filter (where status in ('partially_completed', 'challenge_pending'))::int as "partiallyCompleted",
           count(*) filter (where status in ('rejected', 'uncertain'))::int as "needsAttention",
           count(*) filter (where due_at < now() and status not in ('completed', 'done'))::int as overdue
         from tasks where user_id = $1 and status <> 'archived'`,
        [userId],
      );

      // Archived tasks still count as completed on the day they were verified
      const days = await database.query(
        `with days as (
           select generate_series((now() at time zone $2)::date - 29, (now() at time zone $2)::date, '1 day')::date as day
         ) select to_char(day, 'YYYY-MM-DD') as date,
             (select count(*)::int from tasks t where t.user_id = $1
               and (t.completed_at at time zone $2)::date = day) as completed,
             (select count(*)::int from tasks t where t.user_id = $1
               and (t.done_at at time zone $2)::date = day) as done,
             (select count(*)::int from tasks t where t.user_id = $1
               and (t.created_at at time zone $2)::date = day) as created
           from days order by day`,
        [userId, timezone],
      );

      const period = async (unit) => {
        const { rows } = await database.query(
          `with bounds as (
             select date_trunc($3, now() at time zone $2) as this_start,
               date_trunc($3, now() at time zone $2) - ('1 ' || $3)::interval as last_start
           ), done as (
             select completed_at at time zone $2 as at from tasks where user_id = $1 and completed_at is not null
           ), ticked as (
             select done_at at time zone $2 as at from tasks where user_id = $1 and done_at is not null
           ), tried as (
             select finished_at at time zone $2 as at, outcome from verification_attempts
             where user_id = $1 and outcome <> 'infrastructure_error'
           ) select
             (select count(*)::int from done where at >= this_start) as completed,
             (select count(*)::int from done where at >= last_start and at < this_start) as "completedBefore",
             (select count(*)::int from ticked where at >= this_start) as done,
             (select count(*)::int from tried where at >= this_start) as verifications,
             (select count(*)::int from tried where at >= this_start and outcome = 'accepted') as accepted
           from bounds`,
          [userId, timezone, unit],
        );
        return rows[0];
      };

      const outcomes = await database.query(
        `select outcome, count(*)::int as count from verification_attempts
         where user_id = $1 and outcome <> 'infrastructure_error' group by outcome`,
        [userId],
      );
      const categories = await database.query(
        `select c.id, coalesce(c.name, 'No category') as name, c.color, count(*)::int as total,
           count(*) filter (where t.completed_at is not null)::int as completed,
           count(*) filter (where t.done_at is not null)::int as done,
           round(avg(t.verified_progress))::int as progress
         from tasks t left join categories c on c.id = t.category_id
         where t.user_id = $1 and (t.status <> 'archived' or t.completed_at is not null or t.done_at is not null)
         group by c.id, c.name, c.color order by count(*) desc, 2 limit 12`,
        [userId],
      );
      const recent = await database.query(
        `select a.action, a.details, a.created_at as "createdAt", t.id as "taskId", t.title as "taskTitle"
         from audit_logs a join tasks t on t.id = a.entity_id
         where a.user_id = $1 and a.entity_type = 'task'
           and a.action in ('created', 'criteria_confirmed', 'verification_finished', 'challenge_completed')
         order by a.created_at desc limit 12`,
        [userId],
      );
      return {
        timezone,
        totals: totals.rows[0],
        days: days.rows,
        week: await period('week'),
        month: await period('month'),
        outcomes: Object.fromEntries(outcomes.rows.map((row) => [row.outcome, row.count])),
        categories: categories.rows,
        recent: recent.rows,
        generatedAt: new Date().toISOString(),
      };
    },
  };
}

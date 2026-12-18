import { randomUUID } from 'node:crypto';

// Users are created through the signup trigger, as in production
export async function createUser(db, name = 'Asha') {
  const { rows } = await db.query(
    'insert into auth.users (email, raw_user_meta_data) values ($1, $2) returning id',
    [`${randomUUID()}@example.com`, { display_name: name }],
  );
  return rows[0].id;
}

export async function createTask(db, userId, fields = {}) {
  const { rows } = await db.query(
    'insert into tasks (user_id, title, category_id, parent_task_id) values ($1, $2, $3, $4) returning *',
    [userId, fields.title ?? 'Build login', fields.categoryId ?? null, fields.parentTaskId ?? null],
  );
  return rows[0];
}

export async function createCriteria(db, task, weights = [60, 40], mandatory = [true, false]) {
  const { rows } = await db.query(
    `insert into criteria_versions (task_id, user_id, version_number, source)
     values ($1, $2, (select count(*) + 1 from criteria_versions where task_id = $1), 'manual')
     returning id`,
    [task.id, task.user_id],
  );
  const versionId = rows[0].id;
  const criterionIds = [];
  for (const [index, weight] of weights.entries()) {
    const result = await db.query(
      `insert into acceptance_criteria
         (criteria_version_id, user_id, position, description, weight, is_mandatory, evidence_types)
       values ($1, $2, $3, $4, $5, $6, array['text']::evidence_type[]) returning id`,
      [
        versionId,
        task.user_id,
        index + 1,
        `Requirement ${index + 1}`,
        weight,
        mandatory[index] ?? true,
      ],
    );
    criterionIds.push(result.rows[0].id);
  }
  return { versionId, criterionIds };
}

export async function confirmCriteria(db, task, versionId) {
  await db.query(
    "update criteria_versions set status = 'confirmed', confirmed_at = now() where id = $1",
    [versionId],
  );
  await db.query('update tasks set active_criteria_version_id = $1 where id = $2', [
    versionId,
    task.id,
  ]);
}

export async function createJob(db, task, versionId, key = randomUUID()) {
  const { rows } = await db.query(
    `insert into verification_jobs (task_id, user_id, criteria_version_id, idempotency_key)
     values ($1, $2, $3, $4) returning *`,
    [task.id, task.user_id, versionId, key],
  );
  return rows[0];
}

// An attempt and its results are saved together, as the server does
export function recordAttempt(db, task, criteria, attempt) {
  return db.transaction((tx) => saveAttempt(tx, task, criteria, attempt));
}

async function saveAttempt(db, task, criteria, { outcome, verdicts, number = 1 }) {
  const job = await createJob(db, task, criteria.versionId);
  const { rows } = await db.query(
    `insert into verification_attempts
       (job_id, task_id, user_id, criteria_version_id, attempt_number, outcome, progress, started_at)
     values ($1, $2, $3, $4, $5, $6, 100, now()) returning id`,
    [job.id, task.id, task.user_id, criteria.versionId, number, outcome],
  );
  for (const [index, verdict] of verdicts.entries()) {
    await db.query(
      `insert into criterion_verification_results
         (attempt_id, criterion_id, criteria_version_id, user_id, verdict, basis)
       values ($1, $2, $3, $4, $5, 'combined')`,
      [rows[0].id, criteria.criterionIds[index], criteria.versionId, task.user_id, verdict],
    );
  }
  await db.query(
    "update verification_jobs set status = 'succeeded', finished_at = now() where id = $1",
    [job.id],
  );
  return rows[0].id;
}

export async function moveTask(db, taskId, ...statuses) {
  for (const status of statuses) {
    await db.query('update tasks set status = $1 where id = $2', [status, taskId]);
  }
}

// Runs a query with the same role and claims a signed-in client would have
export async function asUser(db, userId, text, params = [], role = 'authenticated') {
  return db.transaction(async (tx) => {
    await tx.query("select set_config('request.jwt.claims', $1, true)", [
      JSON.stringify(userId ? { sub: userId } : {}),
    ]);
    await tx.exec(`set local role ${role}`);
    return tx.query(text, params);
  });
}

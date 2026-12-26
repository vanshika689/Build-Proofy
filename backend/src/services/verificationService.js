import { findTask, toTask } from '../db/taskRows.js';
import { AppError, nextUtcDay, notConfigured, notFoundError } from '../utils/errors.js';
import { requireConsent } from './accountService.js';
import { recordAudit } from './auditService.js';
import { readVersions, toCriterion } from './criteriaService.js';
import { toEvidence } from './evidenceService.js';
import { metrics } from './usageService.js';

const startable = new Set([
  'pending',
  'in_progress',
  'awaiting_evidence',
  'partially_completed',
  'uncertain',
  'rejected',
  'challenge_pending',
]);

export const toJob = (row) => ({
  id: row.id,
  taskId: row.task_id,
  kind: row.kind,
  status: row.status,
  stage: row.stage,
  waitingReason: row.waiting_reason,
  // An estimate only: work continues when the server is awake
  expectedAfter: row.status === 'queued' && row.waiting_reason ? row.run_after : null,
  createdAt: row.created_at,
  finishedAt: row.finished_at,
});

const toAttempt = (row) => ({
  id: row.id,
  taskId: row.task_id,
  number: row.attempt_number,
  kind: row.kind,
  outcome: row.outcome,
  progress: row.progress,
  summary: row.summary,
  reducedMode: row.reduced_mode,
  startedAt: row.started_at,
  finishedAt: row.finished_at,
});

const toAppeal = (row) =>
  row && {
    id: row.id,
    attemptId: row.attempt_id,
    reason: row.reason,
    status: row.status,
    resultAttemptId: row.result_attempt_id,
    createdAt: row.created_at,
    resolvedAt: row.resolved_at,
  };

export const toChallenge = (row) =>
  row && {
    id: row.id,
    attemptId: row.attempt_id,
    kind: row.kind,
    feedback: row.feedback,
    prompt: row.prompt,
    status: row.status,
    createdAt: row.created_at,
  };

export function createVerificationService({ database, env, usage, engine, inference, onQueued }) {
  async function startJob(client, userId, task, { key, evidenceIds, kind }) {
    const [version] = await readVersions(client, userId, task.id, ['confirmed']);
    if (!version) {
      throw new AppError(409, 'criteria_needed', 'Confirm the criteria of this task first.');
    }
    if (engine.needsModel(version.criteria) && !inference.available) {
      throw notConfigured('Evidence analysis');
    }
    const period = await usage.reserve(
      userId,
      metrics.verification,
      1,
      env.LIMIT_VERIFICATIONS_PER_DAY,
      client,
    );
    if (!period) {
      throw new AppError(
        429,
        'daily_limit',
        `You can start ${env.LIMIT_VERIFICATIONS_PER_DAY} verifications a day. Your evidence is saved, so you can verify it tomorrow.`,
        { retryAt: nextUtcDay().toISOString() },
      );
    }
    const { rows } = await client.query(
      `insert into verification_jobs (task_id, user_id, criteria_version_id, idempotency_key, kind, usage_period)
       values ($1, $2, $3, $4, $5, $6) returning *`,
      [task.id, userId, version.id, key, kind, period],
    );
    await client.query(
      `insert into verification_job_evidence (job_id, evidence_id, task_id, user_id)
       select $1, id, task_id, user_id from evidence where id = any($2::uuid[])`,
      [rows[0].id, evidenceIds],
    );
    await client.query(
      "update evidence set status = 'processing' where id = any($1::uuid[]) and deleted_at is null",
      [evidenceIds],
    );
    await client.query(
      "update challenges set status = 'cancelled' where task_id = $1 and status = 'open'",
      [task.id],
    );
    await client.query("update tasks set status = 'verification_queued' where id = $1", [task.id]);
    return rows[0];
  }

  async function findRepeat(client, userId, taskId, key) {
    const { rows } = await client.query(
      'select * from verification_jobs where user_id = $1 and idempotency_key = $2',
      [userId, key],
    );
    if (rows.length && rows[0].task_id !== taskId) {
      throw new AppError(409, 'key_reused', 'This request was already used for another task.');
    }
    return rows[0];
  }

  async function lockStartable(client, userId, taskId) {
    const task = await findTask(client, userId, taskId, { lock: true });
    if (!task) throw notFoundError('This task');
    return task;
  }

  function requireStartable(task) {
    if (startable.has(task.status)) return;
    const busy = task.status === 'verification_queued' || task.status === 'verifying';
    throw new AppError(
      409,
      busy ? 'already_verifying' : 'task_closed',
      busy ? 'This task is already being verified.' : 'This task is already closed.',
    );
  }

  // Ends waiting work and gives the daily allowance back. The caller holds the task lock
  async function cancelQueued(client, userId, taskId) {
    const { rows } = await client.query(
      `update verification_jobs set status = 'cancelled', stage = 'done', finished_at = now(), waiting_reason = null
       where task_id = $1 and status = 'queued' returning id, usage_period::text as period`,
      [taskId],
    );
    for (const job of rows) {
      if (job.period) {
        await usage.settle(userId, metrics.verification, job.period, 1, 0, client);
      }
      await client.query(
        `update evidence set status = 'submitted' where deleted_at is null and id in
           (select evidence_id from verification_job_evidence where job_id = $1)`,
        [job.id],
      );
      await client.query(
        "update appeals set status = 'cancelled', resolved_at = now() where job_id = $1 and status = 'open'",
        [job.id],
      );
    }
    await client.query(
      "update tasks set status = 'awaiting_evidence' where id = $1 and status = 'verification_queued'",
      [taskId],
    );
    return rows.length > 0;
  }

  // Fixed checks run without the hosted model, so they need no consent
  async function usesModel(client, task) {
    const { rows } = await client.query(
      "select 1 from acceptance_criteria where criteria_version_id = $1 and verification_method <> 'deterministic' limit 1",
      [task.active_criteria_version_id],
    );
    return rows.length > 0;
  }

  return {
    cancelQueued,

    async submit(userId, taskId, { key, evidenceIds }) {
      const job = await database.transaction(async (client) => {
        const task = await lockStartable(client, userId, taskId);
        const repeat = await findRepeat(client, userId, taskId, key);
        if (repeat) return repeat;
        requireStartable(task);
        if (await usesModel(client, task)) await requireConsent(client, userId);
        const ids = [...new Set(evidenceIds)];
        const { rows } = await client.query(
          `select id from evidence
           where task_id = $1 and user_id = $2 and deleted_at is null and id = any($3::uuid[]) for update`,
          [taskId, userId, ids],
        );
        if (!rows.length || rows.length !== ids.length) {
          throw new AppError(409, 'evidence_missing', 'Some of this evidence no longer exists.');
        }
        const created = await startJob(client, userId, task, {
          key,
          evidenceIds: ids,
          kind: 'verification',
        });
        await recordAudit(client, userId, 'task', taskId, 'verification_requested', {
          evidence: ids.length,
        });
        return created;
      });
      onQueued();
      return toJob(job);
    },

    async appeal(userId, attemptId, { key, reason }) {
      const result = await database.transaction(async (client) => {
        const found = await client.query(
          'select * from verification_attempts where id = $1 and user_id = $2',
          [attemptId, userId],
        );
        if (!found.rows.length) throw notFoundError('This result');
        const [attempt] = found.rows;
        const task = await lockStartable(client, userId, attempt.task_id);
        const repeat = await findRepeat(client, userId, task.id, key);
        if (repeat) return repeat;
        requireStartable(task);
        if (await usesModel(client, task)) await requireConsent(client, userId);
        const { rows: newer } = await client.query(
          'select 1 from verification_attempts where task_id = $1 and attempt_number > $2 limit 1',
          [task.id, attempt.attempt_number],
        );
        if (newer.length || ['accepted', 'infrastructure_error'].includes(attempt.outcome)) {
          throw new AppError(409, 'cannot_appeal', 'Only the latest decision can be appealed.');
        }
        if (task.active_criteria_version_id !== attempt.criteria_version_id) {
          throw new AppError(
            409,
            'criteria_changed',
            'The criteria changed since this decision. Start a new verification instead.',
          );
        }
        const previous = await client.query('select status from appeals where attempt_id = $1', [
          attemptId,
        ]);
        if (previous.rows.length && previous.rows[0].status !== 'cancelled') {
          throw new AppError(409, 'already_appealed', 'This decision was already appealed.');
        }
        const { rows: evidence } = await client.query(
          `select e.id from verification_job_evidence l join evidence e on e.id = l.evidence_id
           where l.job_id = $1 and e.deleted_at is null for update of e`,
          [attempt.job_id],
        );
        if (!evidence.length) {
          throw new AppError(409, 'evidence_missing', 'The evidence for this result was deleted.');
        }
        const job = await startJob(client, userId, task, {
          key,
          evidenceIds: evidence.map((row) => row.id),
          kind: 'appeal',
        });
        await client.query(
          `insert into appeals (task_id, user_id, attempt_id, reason, job_id) values ($1, $2, $3, $4, $5)
           on conflict (attempt_id) do update set reason = excluded.reason, job_id = excluded.job_id,
             status = 'open', resolved_at = null, created_at = now()`,
          [task.id, userId, attemptId, reason, job.id],
        );
        await recordAudit(client, userId, 'verification_attempt', attemptId, 'appealed');
        return job;
      });
      onQueued();
      return toJob(result);
    },

    async cancel(userId, jobId) {
      return database.transaction(async (client) => {
        const { rows } = await client.query(
          'select task_id from verification_jobs where id = $1 and user_id = $2',
          [jobId, userId],
        );
        if (!rows.length) throw notFoundError('This verification');
        const taskId = rows[0].task_id;
        await findTask(client, userId, taskId, { lock: true });
        const current = await client.query(
          'select * from verification_jobs where id = $1 for update',
          [jobId],
        );
        if (current.rows[0].status === 'queued') {
          await cancelQueued(client, userId, taskId);
          await recordAudit(client, userId, 'task', taskId, 'verification_cancelled');
        } else if (current.rows[0].status === 'running') {
          // The worker stops at its next step
          await client.query('update verification_jobs set cancel_requested = true where id = $1', [
            jobId,
          ]);
        }
        const after = await client.query('select * from verification_jobs where id = $1', [jobId]);
        return toJob(after.rows[0]);
      });
    },

    async job(userId, jobId) {
      const { rows } = await database.query(
        `select j.*, a.id as attempt_id from verification_jobs j
         left join verification_attempts a on a.job_id = j.id
         where j.id = $1 and j.user_id = $2`,
        [jobId, userId],
      );
      if (!rows.length) throw notFoundError('This verification');
      return { ...toJob(rows[0]), attemptId: rows[0].attempt_id };
    },

    // Everything the task screen shows, in one request
    async overview(userId, taskId) {
      const task = await findTask(database, userId, taskId);
      if (!task) throw notFoundError('This task');
      const [draft, active] = await Promise.all([
        readVersions(database, userId, taskId, ['draft']),
        readVersions(database, userId, taskId, ['confirmed']),
      ]);
      const evidence = await database.query(
        'select * from evidence where task_id = $1 order by submitted_at desc limit 100',
        [taskId],
      );
      const jobs = await database.query(
        "select * from verification_jobs where task_id = $1 and status in ('queued', 'running')",
        [taskId],
      );
      const attempts = await database.query(
        'select * from verification_attempts where task_id = $1 order by attempt_number desc limit 50',
        [taskId],
      );
      const results = await database.query(
        `select r.criterion_id, r.verdict, r.basis from criterion_verification_results r
         where r.attempt_id = (select id from verification_attempts
           where task_id = $1 and outcome <> 'infrastructure_error' and criteria_version_id = $2
           order by attempt_number desc limit 1)`,
        [taskId, task.active_criteria_version_id],
      );
      const challenge = await database.query(
        "select * from challenges where task_id = $1 and status = 'open'",
        [taskId],
      );
      return {
        task: toTask(task),
        criteria: active[0] ?? null,
        draft: draft[0] ?? null,
        verdicts: Object.fromEntries(results.rows.map((row) => [row.criterion_id, row.verdict])),
        evidence: evidence.rows.map(toEvidence),
        job: jobs.rows[0] ? toJob(jobs.rows[0]) : null,
        attempts: attempts.rows.map(toAttempt),
        challenge: toChallenge(challenge.rows[0]) ?? null,
      };
    },

    async attempt(userId, attemptId) {
      const { rows } = await database.query(
        `select a.*, t.title as task_title, t.active_criteria_version_id, v.version_number,
           (select max(attempt_number) from verification_attempts l where l.task_id = a.task_id) as latest
         from verification_attempts a
         join tasks t on t.id = a.task_id join criteria_versions v on v.id = a.criteria_version_id
         where a.id = $1 and a.user_id = $2`,
        [attemptId, userId],
      );
      if (!rows.length) throw notFoundError('This result');
      const [row] = rows;
      const results = await database.query(
        `select c.*, r.verdict, r.basis, r.confidence, r.reasoning, r.missing_information, r.evidence_ids
         from acceptance_criteria c
         left join criterion_verification_results r on r.criterion_id = c.id and r.attempt_id = $1
         where c.criteria_version_id = $2 order by c.position`,
        [attemptId, row.criteria_version_id],
      );
      const evidence = await database.query(
        `select e.* from verification_job_evidence l join evidence e on e.id = l.evidence_id
         where l.job_id = $1 order by e.submitted_at`,
        [row.job_id],
      );
      const appeal = await database.query('select * from appeals where attempt_id = $1', [
        attemptId,
      ]);
      const appealRow = appeal.rows[0];
      const open = !['accepted', 'infrastructure_error'].includes(row.outcome);
      return {
        ...toAttempt(row),
        taskTitle: row.task_title,
        criteriaVersion: row.version_number,
        signals: row.authenticity_signals,
        report: row.report,
        usedModel: row.model_name !== null,
        results: results.rows.map((result) => ({
          criterion: toCriterion(result),
          verdict: result.verdict ?? 'uncertain',
          basis: result.basis ?? 'no_evidence',
          confidence: result.confidence === null ? null : Number(result.confidence),
          reasoning: result.reasoning ?? '',
          missing: result.missing_information ?? [],
          evidenceIds: result.evidence_ids ?? [],
        })),
        evidence: evidence.rows.map(toEvidence),
        appeal: toAppeal(appealRow) ?? null,
        canAppeal:
          open &&
          row.attempt_number === row.latest &&
          row.criteria_version_id === row.active_criteria_version_id &&
          (!appealRow || appealRow.status === 'cancelled'),
      };
    },

    async history(userId, before) {
      const { rows } = await database.query(
        `select a.*, t.title as task_title from verification_attempts a join tasks t on t.id = a.task_id
         where a.user_id = $1 and ($2::timestamptz is null or a.finished_at < $2)
         order by a.finished_at desc limit 50`,
        [userId, before ?? null],
      );
      return rows.map((row) => ({ ...toAttempt(row), taskTitle: row.task_title }));
    },

    async audit(userId, taskId) {
      const { rows } = await database.query(
        `select action, details, created_at as "createdAt" from audit_logs
         where user_id = $1 and (entity_id = $2
           or entity_id in (select id from verification_attempts where task_id = $2)
           or entity_id in (select id from evidence where task_id = $2))
         order by created_at desc limit 100`,
        [userId, taskId],
      );
      return rows;
    },
  };
}

import { randomUUID } from 'node:crypto';
import { hasConsent } from '../services/accountService.js';
import { recordAudit } from '../services/auditService.js';
import { writeChallenge } from '../services/challengeTexts.js';
import { readVersions } from '../services/criteriaService.js';
import { createRecurrence } from '../services/recurrence.js';
import { metrics } from '../services/usageService.js';
import { ServiceUnavailable } from '../utils/errors.js';
import { taskStatusFor } from '../verification/decision.js';

const leaseSeconds = 120;
const renewEveryMs = 30_000;
const longestWaitHours = 72;
// Growing waits for a service that fails for a while: about 30 s, 1, 2, 4 and 8 min, then 10 min
const firstWaitMs = 30_000;
const longestRetryMs = 10 * 60_000;
// A service that keeps failing ends the job, so the evidence can be sent again
const mostWaits = 10;
// A used-up allowance resets at midnight UTC; waiting jobs are spread over a few minutes after it
const resetSpreadMs = 5 * 60_000;

class Cancelled extends Error {}
class LeaseLost extends Error {}

const summaries = {
  accepted: 'Every required criterion is met.',
  partially_completed: 'Part of the task is verified. The rest is still open.',
  rejected: 'The evidence does not meet the requirements yet.',
  uncertain: 'The evidence does not settle whether the task is done.',
  additional_evidence_required: 'Suitable evidence is missing.',
  infrastructure_error:
    'The verification could not be finished because a service failed. This says nothing about your task. Your evidence is kept, so you can verify it again.',
};

// Two criteria are the same only if everything that affects the check is the same
const signature = (criterion) =>
  JSON.stringify([
    criterion.description.replace(/\s+/g, ' ').trim().toLowerCase(),
    criterion.method,
    criterion.check,
    [...criterion.evidenceTypes].sort(),
  ]);

export function createVerificationWorker({
  database,
  engine,
  criteriaService,
  verification,
  notifications,
  usage,
  logger,
  pollMs = 15_000,
  random = Math.random,
}) {
  let timer;
  let running;
  let stopped = true;
  let wokenUp = false;
  const createNextOccurrence = createRecurrence({ criteriaService });

  async function claim() {
    const { rows: waiting } = await database.query(
      `select id, task_id from verification_jobs
       where (status = 'queued' and run_after <= now()) or (status = 'running' and locked_until < now())
       order by run_after limit 5`,
    );
    for (const { id, task_id: taskId } of waiting) {
      const job = await database.transaction(async (client) => {
        // The task is always locked before its job, so workers and requests cannot block each other
        const task = await client.query(
          'select id from tasks where id = $1 for update skip locked',
          [taskId],
        );
        if (!task.rows.length) return null;
        const { rows } = await client.query(
          `update verification_jobs set status = 'running', stage = 'validation', waiting_reason = null,
             locked_by = $2, locked_until = now() + make_interval(secs => $3),
             attempt_count = attempt_count + 1, started_at = coalesce(started_at, now())
           where id = (
             select id from verification_jobs where id = $1
               and ((status = 'queued' and run_after <= now()) or (status = 'running' and locked_until < now()))
             for update skip locked
           ) returning *, usage_period::text as period`,
          [id, randomUUID(), leaseSeconds],
        );
        if (!rows.length) return null;
        await client.query(
          "update tasks set status = 'verifying' where id = $1 and status = 'verification_queued'",
          [taskId],
        );
        return rows[0];
      });
      if (job) return job;
    }
    return null;
  }

  // Extends the lease. Finding it gone means another worker took over
  async function renew(job, stage) {
    const { rows } = await database.query(
      `update verification_jobs set locked_until = now() + make_interval(secs => $3), stage = coalesce($4, stage)
       where id = $1 and locked_by = $2 and status = 'running' returning cancel_requested`,
      [job.id, job.locked_by, leaseSeconds, stage ?? null],
    );
    if (!rows.length) throw new LeaseLost();
    if (rows[0].cancel_requested) throw new Cancelled();
  }

  // Locks the task and the job, and checks that this worker still owns the job
  async function withOwnership(job, work) {
    return database.transaction(async (client) => {
      const { rows: tasks } = await client.query(
        'select t.* from tasks t where id = $1 for update',
        [job.task_id],
      );
      const { rows: jobs } = await client.query(
        "select 1 from verification_jobs where id = $1 and locked_by = $2 and status = 'running' for update",
        [job.id, job.locked_by],
      );
      if (!tasks.length || !jobs.length) throw new LeaseLost();
      return work(client, tasks[0]);
    });
  }

  async function load(job) {
    const { rows: tasks } = await database.query('select * from tasks where id = $1', [
      job.task_id,
    ]);
    if (!tasks.length) throw new LeaseLost();
    const versions = await readVersions(database, job.user_id, job.task_id, [
      'confirmed',
      'superseded',
    ]);
    const version = versions.find((item) => item.id === job.criteria_version_id);
    const { rows: evidence } = await database.query(
      `select e.* from verification_job_evidence l join evidence e on e.id = l.evidence_id
       where l.job_id = $1 and e.deleted_at is null order by e.submitted_at, e.id`,
      [job.id],
    );
    const appeal = await database.query('select reason from appeals where job_id = $1', [job.id]);
    return {
      task: tasks[0],
      version,
      evidence,
      earlier: await earlierPasses(job, version, versions),
      appealReason: appeal.rows[0]?.reason,
    };
  }

  // Progress verified before still counts while its criterion and its evidence are unchanged
  async function earlierPasses(job, version, versions) {
    const { rows } = await database.query(
      `select r.criterion_id, r.evidence_ids, a.criteria_version_id from criterion_verification_results r
       join verification_attempts a on a.id = r.attempt_id
       where r.verdict = 'passed' and a.id = (select id from verification_attempts
         where task_id = $1 and outcome <> 'infrastructure_error' order by attempt_number desc limit 1)
         and not exists (select 1 from unnest(r.evidence_ids) as used (id)
           left join evidence e on e.id = used.id where e.id is null or e.deleted_at is not null)`,
      [job.task_id],
    );
    const passes = new Map();
    for (const row of rows) {
      const old = versions
        .find((item) => item.id === row.criteria_version_id)
        ?.criteria.find((criterion) => criterion.id === row.criterion_id);
      const same = old && version.criteria.find((item) => signature(item) === signature(old));
      if (same) passes.set(same.id, { evidenceIds: row.evidence_ids });
    }
    return passes;
  }

  async function saveAttempt(client, job, result) {
    const { rows } = await client.query(
      `insert into verification_attempts (job_id, task_id, user_id, criteria_version_id, attempt_number,
         kind, outcome, progress, summary, authenticity_signals, report, reduced_mode, model_provider,
         model_name, started_at)
       values ($1, $2, $3, $4,
         (select coalesce(max(attempt_number), 0) + 1 from verification_attempts where task_id = $2),
         $5, $6, $7, $8, $9, $10, $11, $12, $13, least($14::timestamptz, now())) returning *`,
      [
        job.id,
        job.task_id,
        job.user_id,
        job.criteria_version_id,
        job.kind,
        result.outcome,
        result.progress,
        summaries[result.outcome],
        JSON.stringify(result.signals ?? []),
        JSON.stringify(result.report ?? {}),
        result.reducedMode ?? false,
        result.usedModel ? engine.provider : null,
        result.usedModel ? engine.model : null,
        job.started_at,
      ],
    );
    for (const item of result.results ?? []) {
      await client.query(
        `insert into criterion_verification_results (attempt_id, criterion_id, criteria_version_id, user_id,
           verdict, basis, confidence, reasoning, missing_information, evidence_ids)
         values ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10)`,
        [
          rows[0].id,
          item.criterionId,
          job.criteria_version_id,
          job.user_id,
          item.verdict,
          item.basis,
          item.confidence,
          item.reasoning,
          JSON.stringify(item.missing),
          item.evidenceIds,
        ],
      );
    }
    await client.query(
      `update verification_jobs set status = $2, stage = 'done', locked_by = null, locked_until = null,
         finished_at = now(), checkpoint = '{}' where id = $1`,
      [job.id, result.outcome === 'infrastructure_error' ? 'failed' : 'succeeded'],
    );
    return rows[0];
  }

  async function saveEvidenceStatus(client, job, result) {
    const supports = new Set(
      (result.results ?? [])
        .filter((item) => item.verdict === 'passed')
        .flatMap((item) => item.evidenceIds),
    );
    const against = new Set(
      (result.results ?? [])
        .filter((item) => item.verdict === 'failed')
        .flatMap((item) => item.evidenceIds),
    );
    await client.query(
      `update evidence set status = case
           when $4 then 'submitted'
           when id = any($2::uuid[]) then 'accepted'
           when id = any($3::uuid[]) then 'rejected' else 'uncertain' end
       where deleted_at is null and id in (select evidence_id from verification_job_evidence where job_id = $1)`,
      [job.id, [...supports], [...against], result.outcome === 'infrastructure_error'],
    );
  }

  async function createChallenge(client, job, attempt, result, version) {
    if (job.kind === 'appeal') return false;
    if (!['rejected', 'partially_completed'].includes(result.outcome)) return false;
    const failed = new Set(
      result.results.filter((item) => item.verdict === 'failed').map((item) => item.criterionId),
    );
    const open = version.criteria.filter((item) => item.mandatory && failed.has(item.id));
    if (!open.length) return false;
    const { rows } = await client.query(
      'select feedback_style, challenges_enabled from user_preferences where user_id = $1',
      [job.user_id],
    );
    if (!rows[0]?.challenges_enabled) return false;
    const style = rows[0].feedback_style;
    const text = writeChallenge({ style, open, attemptNumber: attempt.attempt_number });
    await client.query(
      `insert into challenges (task_id, user_id, attempt_id, kind, style, feedback, prompt)
       values ($1, $2, $3, $4, $5, $6, $7)`,
      [job.task_id, job.user_id, attempt.id, text.kind, style, text.feedback, text.prompt],
    );
    return true;
  }

  async function resolveAppeal(client, job, attempt, result, previousProgress) {
    const failed = result.outcome === 'infrastructure_error';
    const improved = result.outcome === 'accepted' || result.progress > previousProgress;
    await client.query(
      "update appeals set status = $2, result_attempt_id = $3, resolved_at = now() where job_id = $1 and status = 'open'",
      [
        job.id,
        failed ? 'cancelled' : improved ? 'overturned' : 'upheld',
        failed ? null : attempt.id,
      ],
    );
  }

  async function finish(job, result, version) {
    const notification = await withOwnership(job, async (client, task) => {
      const cancelled = await client.query(
        'select cancel_requested from verification_jobs where id = $1',
        [job.id],
      );
      if (cancelled.rows[0].cancel_requested) throw new Cancelled();
      const infrastructure = result.outcome === 'infrastructure_error';
      const progress = infrastructure ? task.verified_progress : result.progress;
      const attempt = await saveAttempt(client, job, { ...result, progress });
      await saveEvidenceStatus(client, job, result);
      if (infrastructure && job.period) {
        await usage.settle(job.user_id, metrics.verification, job.period, 1, 0, client);
      }
      await client.query('update tasks set status = $2 where id = $1', [
        job.task_id,
        taskStatusFor[result.outcome],
      ]);
      await recordAudit(client, job.user_id, 'task', job.task_id, 'verification_finished', {
        outcome: result.outcome,
        progress,
        kind: job.kind,
      });
      if (job.kind === 'appeal') {
        await resolveAppeal(client, job, attempt, result, task.verified_progress);
      }
      const challenged = await createChallenge(client, job, attempt, result, version);
      if (result.outcome === 'accepted' && task.recurrence) {
        await createNextOccurrence(client, task.id);
      }
      const needsEvidence = result.outcome === 'additional_evidence_required';
      const kind =
        job.kind === 'appeal'
          ? 'appeal_resolved'
          : needsEvidence
            ? 'evidence_needed'
            : challenged
              ? 'challenge_ready'
              : 'verification_finished';
      return notifications.create(client, {
        userId: job.user_id,
        taskId: job.task_id,
        kind,
        title: task.title,
        body: summaries[result.outcome].slice(0, 500),
      });
    });
    // Not awaited by the job: a failed message must not repeat the verification
    notifications
      .deliver(notification)
      .catch((error) => logger.warn({ err: error }, 'push message was not sent'));
  }

  function nextTry(error, waits) {
    if (error.reason === 'quota' && error.retryAt) {
      return new Date(error.retryAt.getTime() + random() * resetSpreadMs);
    }
    if (error.retryAt) return error.retryAt;
    const delay = Math.min(longestRetryMs, firstWaitMs * 2 ** Math.min(waits - 1, 10));
    return new Date(Date.now() + delay * (0.8 + random() * 0.4));
  }

  // Puts the job back without counting it as a failed try
  async function postpone(job, error) {
    const waits = (job.checkpoint.waits ?? 0) + 1;
    const retryAt = nextTry(error, waits);
    await withOwnership(job, async (client) => {
      await client.query(
        `update verification_jobs set status = 'queued', stage = 'queued', locked_by = null, locked_until = null,
           waiting_reason = $2, run_after = $3, attempt_count = greatest(0, attempt_count - 1),
           last_error = $4, checkpoint = $5 where id = $1`,
        [
          job.id,
          error.reason,
          retryAt,
          error.message.slice(0, 300),
          JSON.stringify({ ...job.checkpoint, waits }),
        ],
      );
      await client.query(
        "update tasks set status = 'verification_queued' where id = $1 and status = 'verifying'",
        [job.task_id],
      );
    });
  }

  async function retryLater(job, error) {
    await withOwnership(job, async (client) => {
      await client.query(
        `update verification_jobs set status = 'queued', stage = 'queued', locked_by = null, locked_until = null,
           waiting_reason = 'server_busy', run_after = now() + make_interval(secs => $2), last_error = $3
         where id = $1`,
        [job.id, 15 * 2 ** job.attempt_count, `${error.name}: ${error.message}`.slice(0, 300)],
      );
      await client.query(
        "update tasks set status = 'verification_queued' where id = $1 and status = 'verifying'",
        [job.task_id],
      );
    });
  }

  async function cancel(job) {
    await withOwnership(job, async (client) => {
      await client.query(
        `update verification_jobs set status = 'queued', locked_by = null, locked_until = null, cancel_requested = false
         where id = $1`,
        [job.id],
      );
      await client.query(
        "update tasks set status = 'verification_queued' where id = $1 and status = 'verifying'",
        [job.task_id],
      );
      await verification.cancelQueued(client, job.user_id, job.task_id);
      await recordAudit(client, job.user_id, 'task', job.task_id, 'verification_cancelled');
    });
  }

  async function process(job) {
    const log = logger.child({ job: job.id });
    const heartbeat = setInterval(() => {
      // A problem found here surfaces at the next stage change
      renew(job).catch(() => {});
    }, renewEveryMs);
    heartbeat.unref();
    const giveUp = async (reason) => {
      log.error({ reason }, 'verification given up');
      await finish(job, { outcome: 'infrastructure_error', results: [] }, null);
    };
    try {
      if (job.attempt_count > job.max_attempts) return await giveUp('too many failures');
      const context = await load(job);
      // Consent can be withdrawn while the job is waiting
      const allowed =
        !engine.needsModel(context.version.criteria) || (await hasConsent(database, job.user_id));
      if (!allowed || !context.evidence.length) throw new Cancelled();
      const result = await engine.analyze({
        task: context.task,
        criteria: context.version.criteria,
        evidence: context.evidence,
        earlier: context.earlier,
        appealReason: context.appealReason,
        checkpoint: job.checkpoint,
        enterStage: (stage) => renew(job, stage),
        saveCheckpoint: async (checkpoint) => {
          await database.query(
            'update verification_jobs set checkpoint = $3 where id = $1 and locked_by = $2',
            [job.id, job.locked_by, JSON.stringify(checkpoint)],
          );
        },
      });
      await finish(job, result, context.version);
      log.info({ outcome: result.outcome, progress: result.progress }, 'verification finished');
    } catch (error) {
      if (error instanceof LeaseLost) {
        log.warn('verification continues elsewhere or its task was deleted');
      } else if (error instanceof Cancelled) await cancel(job);
      else if (error instanceof ServiceUnavailable) {
        log.warn({ reason: error.reason, detail: error.message }, 'verification is waiting');
        const tooLong = Date.now() - new Date(job.created_at) > longestWaitHours * 3_600_000;
        // Only a used-up allowance may wait for its reset; other failures are retried a few times
        const tooMany = error.reason !== 'quota' && (job.checkpoint.waits ?? 0) >= mostWaits;
        if (tooLong) await giveUp('waited too long');
        else if (tooMany) await giveUp('the service kept failing');
        else await postpone(job, error);
      } else {
        log.error({ err: error }, 'verification failed');
        await (job.attempt_count >= job.max_attempts
          ? giveUp('too many failures')
          : retryLater(job, error));
      }
    } finally {
      clearInterval(heartbeat);
    }
  }

  async function drain({ always = false } = {}) {
    let count = 0;
    while (always || !stopped) {
      const job = await claim();
      if (!job) break;
      await process(job);
      count += 1;
    }
    return count;
  }

  function schedule(delay) {
    clearTimeout(timer);
    if (stopped) return;
    timer = setTimeout(tick, delay);
    timer.unref?.();
  }

  function tick() {
    wokenUp = false;
    running = drain()
      .catch((error) => logger.warn({ err: error }, 'verification queue is not reachable'))
      .finally(() => {
        running = undefined;
        schedule(wokenUp ? 0 : pollMs);
      });
  }

  return {
    start() {
      stopped = false;
      schedule(0);
    },
    // Called when new work arrives
    wake() {
      wokenUp = true;
      if (!running) schedule(0);
    },
    // A job interrupted here is continued after its lease ends
    async stop({ waitMs = 8000 } = {}) {
      stopped = true;
      clearTimeout(timer);
      let limit;
      await Promise.race([
        running,
        new Promise((resolve) => {
          limit = setTimeout(resolve, waitMs);
        }),
      ]);
      clearTimeout(limit);
    },
    // Processes everything that is due, for tests
    runOnce: () => drain({ always: true }),
  };
}

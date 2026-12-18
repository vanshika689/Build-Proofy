import { afterAll, beforeAll, beforeEach, describe, expect, it } from 'vitest';
import { createEmbeddedDatabase } from '../helpers/embeddedDatabase.js';
import {
  confirmCriteria,
  createCriteria,
  createJob,
  createTask,
  createUser,
  moveTask,
  recordAttempt,
} from '../helpers/fixtures.js';

let db;
let user;
let task;
let criteria;

const passed = { outcome: 'accepted', verdicts: ['passed', 'passed'] };
const failed = { outcome: 'rejected', verdicts: ['failed', 'failed'] };

beforeAll(async () => {
  db = await createEmbeddedDatabase();
});
beforeEach(async () => {
  user = await createUser(db);
  task = await createTask(db, user);
  criteria = await createCriteria(db, task);
});
afterAll(() => db.close());

async function readTask() {
  return (await db.query('select * from tasks where id = $1', [task.id])).rows[0];
}

function useCriteria(versionId) {
  return db.query('update tasks set active_criteria_version_id = $1 where id = $2', [
    versionId,
    task.id,
  ]);
}

async function startVerification() {
  await confirmCriteria(db, task, criteria.versionId);
  await moveTask(db, task.id, 'verification_queued', 'verifying');
}

async function completeTask() {
  await startVerification();
  const attemptId = await recordAttempt(db, task, criteria, passed);
  await moveTask(db, task.id, 'completed');
  return attemptId;
}

describe('criteria used for completion', () => {
  it('must be confirmed before a task can use them', async () => {
    await expect(useCriteria(criteria.versionId)).rejects.toThrow(/confirmed criteria/);
  });

  it('must be confirmed before a verification can start', async () => {
    await expect(createJob(db, task, criteria.versionId)).rejects.toThrow(/confirmed criteria/);
  });

  it('cannot be completed with draft criteria', async () => {
    const complete = async () => {
      await useCriteria(criteria.versionId);
      await moveTask(db, task.id, 'verification_queued', 'verifying');
      await recordAttempt(db, task, criteria, passed);
      await moveTask(db, task.id, 'completed');
    };
    await expect(complete()).rejects.toThrow(/confirmed criteria/);
    expect((await readTask()).status).not.toBe('completed');
  });

  it('cannot be completed with superseded criteria', async () => {
    await startVerification();
    await recordAttempt(db, task, criteria, passed);
    await db.query("update criteria_versions set status = 'superseded' where id = $1", [
      criteria.versionId,
    ]);
    await expect(moveTask(db, task.id, 'completed')).rejects.toThrow(
      /without a passing verification/,
    );
  });

  it.each(['completed', 'archived'])('cannot be swapped while a task is %s', async (status) => {
    await completeTask();
    if (status === 'archived') await moveTask(db, task.id, 'archived');
    await expect(useCriteria(null)).rejects.toThrow(/completed task/);
    const draft = await createCriteria(db, task);
    await expect(useCriteria(draft.versionId)).rejects.toThrow();
    expect((await readTask()).active_criteria_version_id).toBe(criteria.versionId);
  });

  it.each(['completed', 'archived'])('cannot be replaced while a task is %s', async (status) => {
    await completeTask();
    if (status === 'archived') await moveTask(db, task.id, 'archived');
    const replace = db.query("update criteria_versions set status = 'superseded' where id = $1", [
      criteria.versionId,
    ]);
    await expect(replace).rejects.toThrow(/completed task/);
  });

  it('cannot be deleted once confirmed, but drafts can', async () => {
    await completeTask();
    const remove = (id) => db.query('delete from criteria_versions where id = $1', [id]);
    await expect(remove(criteria.versionId)).rejects.toThrow(/cannot be deleted/);
    const draft = await createCriteria(db, task);
    await remove(draft.versionId);
    expect(await readTask()).toMatchObject({
      status: 'completed',
      active_criteria_version_id: criteria.versionId,
    });
  });

  it('can be replaced and verified again before completion', async () => {
    await startVerification();
    await recordAttempt(db, task, criteria, failed);
    await moveTask(db, task.id, 'rejected');
    await db.query("update criteria_versions set status = 'superseded' where id = $1", [
      criteria.versionId,
    ]);
    const next = await createCriteria(db, task);
    await confirmCriteria(db, task, next.versionId);
    await moveTask(db, task.id, 'verification_queued', 'verifying');
    await recordAttempt(db, task, next, { ...passed, number: 2 });
    await moveTask(db, task.id, 'completed', 'archived', 'completed');
    expect((await readTask()).verified_progress).toBe(100);
  });
});

describe('verification history', () => {
  it('cannot lose a failed attempt to reach completion', async () => {
    await startVerification();
    await recordAttempt(db, task, criteria, passed);
    const latest = await recordAttempt(db, task, criteria, { ...failed, number: 2 });
    const remove = db.query('delete from verification_attempts where id = $1', [latest]);
    await expect(remove).rejects.toThrow(/cannot be deleted/);
    await expect(moveTask(db, task.id, 'completed')).rejects.toThrow(
      /without a passing verification/,
    );
  });

  it.each(['verification_attempts', 'criterion_verification_results', 'verification_jobs'])(
    'cannot be deleted from %s',
    async (table) => {
      await startVerification();
      await recordAttempt(db, task, criteria, failed);
      const remove = db.query(`delete from ${table} where user_id = $1`, [user]);
      await expect(remove).rejects.toThrow(/cannot be deleted/);
    },
  );

  it('does not accept results after an attempt was recorded', async () => {
    await startVerification();
    const attemptId = await recordAttempt(db, task, criteria, {
      outcome: 'accepted',
      verdicts: [],
    });
    const add = db.query(
      `insert into criterion_verification_results
         (attempt_id, criterion_id, criteria_version_id, user_id, verdict, basis)
       values ($1, $2, $3, $4, 'passed', 'combined')`,
      [attemptId, criteria.criterionIds[0], criteria.versionId, user],
    );
    await expect(add).rejects.toThrow(/cannot be modified/);
  });

  it('does not accept attempts out of order or for other criteria', async () => {
    await startVerification();
    await recordAttempt(db, task, criteria, passed);
    for (const number of [1, 3]) {
      await expect(
        recordAttempt(db, task, criteria, { ...failed, number }),
        `attempt ${number}`,
      ).rejects.toThrow(/next attempt/);
    }
    const job = await createJob(db, task, criteria.versionId);
    const draft = await createCriteria(db, task);
    const mismatch = db.query(
      `insert into verification_attempts
         (job_id, task_id, user_id, criteria_version_id, attempt_number, outcome, progress, started_at)
       values ($1, $2, $3, $4, 2, 'accepted', 100, now())`,
      [job.id, task.id, user, draft.versionId],
    );
    await expect(mismatch).rejects.toThrow(/criteria of its job/);
  });

  it('cannot move a job to other criteria', async () => {
    await startVerification();
    const job = await createJob(db, task, criteria.versionId);
    const draft = await createCriteria(db, task);
    const move = db.query('update verification_jobs set criteria_version_id = $1 where id = $2', [
      draft.versionId,
      job.id,
    ]);
    await expect(move).rejects.toThrow(/criteria of a job/);
  });

  it('keeps audit records, with or without a user', async () => {
    await db.query(
      "insert into audit_logs (user_id, entity_type, action) values ($1, 'task', 'created'), (null, 'system', 'started')",
      [user],
    );
    const removeOwn = db.query('delete from audit_logs where user_id = $1', [user]);
    await expect(removeOwn).rejects.toThrow(/cannot be deleted/);
    const removeSystem = db.query('delete from audit_logs where user_id is null');
    await expect(removeSystem).rejects.toThrow(/cannot be deleted/);
  });

  it.each(['audit_logs', 'consent_records', 'verification_attempts', 'tasks', 'profiles'])(
    'cannot be emptied through %s',
    async (table) => {
      await expect(db.query(`truncate ${table} cascade`)).rejects.toThrow(/cannot be emptied/);
    },
  );

  it('is removed together with its task', async () => {
    await completeTask();
    await db.query('delete from tasks where id = $1', [task.id]);
    const { rows } = await db.query('select 1 from verification_attempts where task_id = $1', [
      task.id,
    ]);
    expect(rows).toEqual([]);
  });
});

describe('task progress', () => {
  const setProgress = (value) =>
    db.query('update tasks set verified_progress = $1 where id = $2', [value, task.id]);

  it('stays at zero until something is verified', async () => {
    await setProgress(100);
    expect((await readTask()).verified_progress).toBe(0);
  });

  it('follows the latest results for the active criteria', async () => {
    await startVerification();
    await recordAttempt(db, task, criteria, {
      outcome: 'partially_completed',
      verdicts: ['failed', 'passed'],
    });
    await moveTask(db, task.id, 'partially_completed');
    expect((await readTask()).verified_progress).toBe(40);
    await setProgress(90);
    expect((await readTask()).verified_progress).toBe(40);
  });

  it('is not lost when the service fails', async () => {
    await startVerification();
    await recordAttempt(db, task, criteria, {
      outcome: 'partially_completed',
      verdicts: ['failed', 'passed'],
    });
    await recordAttempt(db, task, criteria, {
      outcome: 'infrastructure_error',
      verdicts: [],
      number: 2,
    });
    await moveTask(db, task.id, 'verification_queued');
    expect((await readTask()).verified_progress).toBe(40);
  });

  it('restarts when the criteria change', async () => {
    await startVerification();
    await recordAttempt(db, task, criteria, {
      outcome: 'partially_completed',
      verdicts: ['passed', 'failed'],
    });
    await moveTask(db, task.id, 'partially_completed');
    await db.query("update criteria_versions set status = 'superseded' where id = $1", [
      criteria.versionId,
    ]);
    const next = await createCriteria(db, task);
    await confirmCriteria(db, task, next.versionId);
    expect((await readTask()).verified_progress).toBe(0);
  });

  it('is complete for a completed task', async () => {
    await completeTask();
    expect((await readTask()).verified_progress).toBe(100);
  });
});

describe('subtasks', () => {
  const setParent = (id, parentId) =>
    db.query('update tasks set parent_task_id = $1 where id = $2', [parentId, id]);

  it('cannot form a loop', async () => {
    const child = await createTask(db, user, { parentTaskId: task.id });
    const grandchild = await createTask(db, user, { parentTaskId: child.id });
    await expect(setParent(task.id, child.id)).rejects.toThrow(/its own subtask/);
    await expect(setParent(task.id, grandchild.id)).rejects.toThrow(/its own subtask/);
  });

  it('cannot form a loop within one statement', async () => {
    const other = await createTask(db, user);
    const swap = db.query(
      `update tasks set parent_task_id = case when id = $1 then $2::uuid else $1 end
       where id in ($1, $2)`,
      [task.id, other.id],
    );
    await expect(swap).rejects.toThrow(/its own subtask/);
  });

  it('can still be moved to another parent', async () => {
    const other = await createTask(db, user);
    const child = await createTask(db, user, { parentTaskId: task.id });
    await setParent(child.id, other.id);
    await setParent(task.id, child.id);
    await setParent(child.id, null);
  });
});

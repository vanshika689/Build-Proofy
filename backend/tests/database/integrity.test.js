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

beforeAll(async () => {
  db = await createEmbeddedDatabase();
});
beforeEach(async () => {
  user = await createUser(db);
  task = await createTask(db, user);
});
afterAll(() => db.close());

async function readTask(id = task.id) {
  return (await db.query('select * from tasks where id = $1', [id])).rows[0];
}

async function insertNamed(table, userId, name) {
  const query = `insert into ${table} (user_id, name) values ($1, $2) returning *`;
  return (await db.query(query, [userId, name])).rows[0];
}

function recordConsent(action, version = '1') {
  return db.query(
    'insert into consent_records (user_id, action, policy_version) values ($1, $2, $3)',
    [user, action, version],
  );
}

describe('consent history', () => {
  it('keeps every decision and refuses changes and deletions', async () => {
    await recordConsent('granted');
    await recordConsent('withdrawn');
    const change = db.query(
      "update consent_records set action = 'granted' where user_id = $1 and action = 'withdrawn'",
      [user],
    );
    await expect(change).rejects.toThrow(/cannot be modified/);
    const removal = db.query('delete from consent_records where user_id = $1', [user]);
    await expect(removal).rejects.toThrow(/cannot be deleted/);
    const { rows } = await db.query(
      'select action from consent_records where user_id = $1 order by id',
      [user],
    );
    expect(rows.map((row) => row.action)).toEqual(['granted', 'withdrawn']);
  });

  it('needs a known action and a policy version', async () => {
    await expect(recordConsent('maybe')).rejects.toThrow(/check constraint/);
    await expect(recordConsent('granted', ' ')).rejects.toThrow(/check constraint/);
  });
});

describe('accounts', () => {
  it('creates a profile and default preferences on signup', async () => {
    const { rows } = await db.query(
      `select display_name, feedback_style, evidence_retention_days, analysis_consent_at
       from profiles join user_preferences on user_id = id where id = $1`,
      [user],
    );
    expect(rows[0]).toEqual({
      display_name: 'Asha',
      feedback_style: 'supportive',
      evidence_retention_days: 90,
      analysis_consent_at: null,
    });
  });

  it('removes all related data when an account is deleted', async () => {
    const category = await insertNamed('categories', user, 'Study');
    const tag = await insertNamed('tags', user, 'exam');
    const parent = await createTask(db, user, { categoryId: category.id });
    await createTask(db, user, { parentTaskId: parent.id });
    await db.query('insert into task_tags (task_id, tag_id, user_id) values ($1, $2, $3)', [
      parent.id,
      tag.id,
      user,
    ]);
    const criteria = await createCriteria(db, parent);
    await confirmCriteria(db, parent, criteria.versionId);
    await recordAttempt(db, parent, criteria, {
      outcome: 'accepted',
      verdicts: ['passed', 'passed'],
    });
    await recordConsent('granted');

    await db.query('delete from auth.users where id = $1', [user]);
    const { rows: tables } = await db.query(
      `select table_name from information_schema.columns
       where table_schema = 'public' and column_name = 'user_id'`,
    );
    expect(tables.length).toBeGreaterThan(20);
    for (const { table_name: table } of tables) {
      const { rows } = await db.query(`select 1 from ${table} where user_id = $1`, [user]);
      expect(rows, table).toEqual([]);
    }
  });

  it('rejects links between rows of different users', async () => {
    const other = await createUser(db);
    const category = await insertNamed('categories', other, 'Theirs');
    const theirTask = await createTask(db, other);
    await expect(createTask(db, user, { categoryId: category.id })).rejects.toThrow(/foreign key/);
    await expect(createTask(db, user, { parentTaskId: theirTask.id })).rejects.toThrow(
      /foreign key/,
    );
  });
});

describe('task states', () => {
  const allowed = {
    pending: ['in_progress', 'awaiting_evidence', 'verification_queued', 'archived', 'done'],
    in_progress: ['pending', 'awaiting_evidence', 'verification_queued', 'archived', 'done'],
    awaiting_evidence: ['in_progress', 'verification_queued', 'archived', 'done', 'pending'],
    verification_queued: ['verifying', 'in_progress', 'awaiting_evidence', 'archived'],
    verifying: [
      'completed',
      'partially_completed',
      'uncertain',
      'rejected',
      'awaiting_evidence',
      'verification_queued',
    ],
    partially_completed: [
      'awaiting_evidence',
      'verification_queued',
      'challenge_pending',
      'archived',
      'done',
      'pending',
    ],
    uncertain: [
      'in_progress',
      'awaiting_evidence',
      'verification_queued',
      'archived',
      'done',
      'pending',
    ],
    rejected: [
      'awaiting_evidence',
      'verification_queued',
      'challenge_pending',
      'archived',
      'done',
      'pending',
    ],
    challenge_pending: [
      'in_progress',
      'awaiting_evidence',
      'verification_queued',
      'archived',
      'done',
      'pending',
    ],
    // Reopening a finished task
    completed: ['archived', 'pending'],
    done: ['pending', 'archived'],
    archived: [],
  };

  it('covers every state in the database', async () => {
    const { rows } = await db.query('select unnest(enum_range(null::task_status))::text as status');
    expect(rows.map((row) => row.status).sort()).toEqual(Object.keys(allowed).sort());
  });

  it('keeps ticked-off tasks apart from proof and clears times when reopened', async () => {
    const task = await createTask(db, user);
    const set = (sql) => db.query(`update tasks set ${sql} where id = $1`, [task.id]);
    await set("status = 'done'");
    let { rows } = await db.query('select done_at, completed_at from tasks where id = $1', [
      task.id,
    ]);
    expect(rows[0].done_at).not.toBeNull();
    expect(rows[0].completed_at).toBeNull();
    await expect(set('requires_proof = true')).rejects.toThrow();
    await expect(set('done_at = null')).resolves.toBeDefined();
    ({ rows } = await db.query('select done_at from tasks where id = $1', [task.id]));
    expect(rows[0].done_at).not.toBeNull();
    await set("status = 'pending'");
    ({ rows } = await db.query('select done_at from tasks where id = $1', [task.id]));
    expect(rows[0].done_at).toBeNull();
    await set('requires_proof = true');
    await expect(set("status = 'done'")).rejects.toThrow();
  });

  it('allows exactly the documented transitions', async () => {
    for (const from of Object.keys(allowed)) {
      for (const to of Object.keys(allowed)) {
        const { rows } = await db.query('select is_valid_task_transition($1, $2) as valid', [
          from,
          to,
        ]);
        expect(rows[0].valid, `${from} to ${to}`).toBe(allowed[from].includes(to));
      }
    }
  });

  it('refuses new tasks that are already complete', async () => {
    const insert = db.query(
      "insert into tasks (user_id, title, status) values ($1, 'x', 'completed')",
      [user],
    );
    await expect(insert).rejects.toThrow(/must start as pending/);
  });

  it('refuses to skip verification', async () => {
    await expect(moveTask(db, task.id, 'completed')).rejects.toThrow(/invalid task transition/);
  });

  it('restores an archived task only to its previous state', async () => {
    await moveTask(db, task.id, 'in_progress', 'archived');
    await expect(moveTask(db, task.id, 'completed')).rejects.toThrow(/previous status/);
    await db.query("update tasks set status_before_archive = 'completed' where id = $1", [task.id]);
    await expect(moveTask(db, task.id, 'completed')).rejects.toThrow(/previous status/);
    await moveTask(db, task.id, 'in_progress');
    expect(await readTask()).toMatchObject({
      status: 'in_progress',
      archived_at: null,
      status_before_archive: null,
    });
  });
});

describe('completion', () => {
  let criteria;
  const refused = /without a passing verification/;

  beforeEach(async () => {
    criteria = await createCriteria(db, task);
    await confirmCriteria(db, task, criteria.versionId);
    await moveTask(db, task.id, 'awaiting_evidence', 'verification_queued', 'verifying');
  });

  it('stays open when more evidence is required', async () => {
    await recordAttempt(db, task, criteria, {
      outcome: 'additional_evidence_required',
      verdicts: ['uncertain', 'passed'],
    });
    await expect(moveTask(db, task.id, 'completed')).rejects.toThrow(refused);
    await moveTask(db, task.id, 'awaiting_evidence', 'verification_queued');
  });

  it('is refused without a recorded attempt', async () => {
    await expect(moveTask(db, task.id, 'completed')).rejects.toThrow(refused);
  });

  it.each([
    ['did not pass', ['uncertain', 'passed']],
    ['has no result', []],
  ])('is refused when a mandatory criterion %s', async (name, verdicts) => {
    await recordAttempt(db, task, criteria, { outcome: 'accepted', verdicts });
    await expect(moveTask(db, task.id, 'completed')).rejects.toThrow(refused);
  });

  it('is refused when a newer attempt failed', async () => {
    await recordAttempt(db, task, criteria, {
      outcome: 'accepted',
      verdicts: ['passed', 'passed'],
    });
    await recordAttempt(db, task, criteria, {
      outcome: 'rejected',
      verdicts: ['failed', 'failed'],
      number: 2,
    });
    await expect(moveTask(db, task.id, 'completed')).rejects.toThrow(refused);
  });

  it('succeeds when every mandatory criterion passed and survives archiving', async () => {
    await recordAttempt(db, task, criteria, {
      outcome: 'accepted',
      verdicts: ['passed', 'failed'],
    });
    await moveTask(db, task.id, 'completed');
    const completed = await readTask();
    expect(completed.completed_at).toBeInstanceOf(Date);
    await moveTask(db, task.id, 'archived', 'completed');
    expect((await readTask()).completed_at).toEqual(completed.completed_at);
  });

  it('keeps attempts and results unchanged afterwards', async () => {
    await recordAttempt(db, task, criteria, {
      outcome: 'rejected',
      verdicts: ['failed', 'failed'],
    });
    await expect(db.query("update verification_attempts set outcome = 'accepted'")).rejects.toThrow(
      /cannot be modified/,
    );
    await expect(
      db.query("update criterion_verification_results set verdict = 'passed'"),
    ).rejects.toThrow(/cannot be modified/);
  });
});

describe('acceptance criteria', () => {
  it.each([[[60, 30]], [[60, 50]], [[]]])('need a total of 100, not %j', async (weights) => {
    const { versionId } = await createCriteria(db, task, weights);
    await expect(confirmCriteria(db, task, versionId)).rejects.toThrow(/must total 100/);
  });

  it('need at least one mandatory item', async () => {
    const { versionId } = await createCriteria(db, task, [100], [false]);
    await expect(confirmCriteria(db, task, versionId)).rejects.toThrow(/must be mandatory/);
  });

  it('can change as a draft and are frozen after confirmation', async () => {
    const { versionId, criterionIds } = await createCriteria(db, task);
    const setWeight = 'update acceptance_criteria set weight = $2 where id = $1';
    await db.query(setWeight, [criterionIds[0], 55]);
    await db.query(setWeight, [criterionIds[1], 45]);
    await confirmCriteria(db, task, versionId);

    const changes = [
      ['update acceptance_criteria set weight = 1 where id = $1', criterionIds[0]],
      ['delete from acceptance_criteria where id = $1', criterionIds[0]],
      [
        "update criteria_versions set status = 'draft', confirmed_at = null where id = $1",
        versionId,
      ],
      ["update criteria_versions set source = 'generated' where id = $1", versionId],
    ];
    for (const [statement, id] of changes) {
      await expect(db.query(statement, [id]), statement).rejects.toThrow(/cannot be changed/);
    }
    await db.query("update criteria_versions set status = 'superseded' where id = $1", [versionId]);
  });
});

describe('verification jobs', () => {
  it('allow one active job per task and one use of each idempotency key', async () => {
    const { versionId } = await createCriteria(db, task);
    await confirmCriteria(db, task, versionId);
    const job = await createJob(db, task, versionId, 'request-0001');
    await expect(createJob(db, task, versionId, 'request-0002')).rejects.toThrow(/one_active/);
    await db.query("update verification_jobs set status = 'cancelled' where id = $1", [job.id]);
    await expect(createJob(db, task, versionId, 'request-0001')).rejects.toThrow(/idempotency_key/);
    await createJob(db, task, versionId, 'request-0003');
  });
});

describe('sync changes', () => {
  it('gives every change a higher number and raises the task version', async () => {
    expect(task.version).toBe(1);
    await db.query("update tasks set title = 'Renamed' where id = $1", [task.id]);
    const renamed = await readTask();
    expect(renamed.version).toBe(2);
    expect(renamed.change_seq).toBeGreaterThan(task.change_seq);

    const tag = await insertNamed('tags', user, 'exam');
    await db.query('insert into task_tags (task_id, tag_id, user_id) values ($1, $2, $3)', [
      task.id,
      tag.id,
      user,
    ]);
    expect((await readTask()).change_seq).toBeGreaterThan(tag.change_seq);
  });

  it('records deletions, including subtasks', async () => {
    const child = await createTask(db, user, { parentTaskId: task.id });
    await db.query('delete from tasks where id = $1', [task.id]);
    const { rows } = await db.query('select entity_id from sync_tombstones where user_id = $1', [
      user,
    ]);
    expect(rows.map((row) => row.entity_id).sort()).toEqual([task.id, child.id].sort());
  });
});

describe('usage limits', () => {
  async function reserve(userId, metric, amount, limit) {
    const { rows } = await db.query('select reserve_usage($1, $2, $3, $4) as period', [
      userId,
      metric,
      amount,
      limit,
    ]);
    return rows[0].period;
  }
  async function used(userId, metric) {
    const { rows } = await db.query(
      'select used from usage_counters where user_id is not distinct from $1 and metric = $2',
      [userId, metric],
    );
    return rows[0]?.used;
  }

  it('stop exactly at the limit and keep users separate', async () => {
    const results = [];
    for (let i = 0; i < 7; i += 1) results.push(await reserve(user, 'verification', 1, 5));
    expect(results.filter(Boolean)).toHaveLength(5);
    expect(await used(user, 'verification')).toBe(5);
    expect(await reserve(await createUser(db), 'verification', 1, 5)).not.toBeNull();
  });

  it('share one global counter', async () => {
    expect(await reserve(null, 'units', 60, 100)).not.toBeNull();
    expect(await reserve(null, 'units', 60, 100)).toBeNull();
    expect(await reserve(null, 'units', 101, 100)).toBeNull();
    expect(await used(null, 'units')).toBe(60);
  });

  it('replace a reservation with the actual usage', async () => {
    const period = await reserve(user, 'units', 80, 100);
    await db.query('select settle_usage($1, $2, $3, $4, $5)', [user, 'units', period, 80, 25]);
    expect(await used(user, 'units')).toBe(25);
  });
});

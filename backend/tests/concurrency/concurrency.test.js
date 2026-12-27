import { randomUUID } from 'node:crypto';
import { mkdtemp, rm } from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import EmbeddedPostgres from 'embedded-postgres';
import pg from 'pg';
import { afterAll, beforeAll, describe, expect, it } from 'vitest';
import { loadEnv } from '../../src/config/env.js';
import { createLogger } from '../../src/config/logger.js';
import { createDatabase } from '../../src/db/database.js';
import { applyMigrations, readMigrations } from '../../src/db/migrations.js';
import { createServices } from '../../src/services/index.js';
import { createHostedSchemas } from '../helpers/embeddedDatabase.js';
import { createUser } from '../helpers/fixtures.js';
import {
  createMemoryStorage,
  createScriptedModel,
  criterion,
  reviewAnswer,
} from '../helpers/testApp.js';

// A real PostgreSQL server with many connections at once, unlike the other database tests
let postgres;
let directory;
let database;
let first;
let second;
const model = createScriptedModel();
const storage = createMemoryStorage();

beforeAll(async () => {
  directory = await mkdtemp(path.join(os.tmpdir(), 'build-proof-'));
  const port = 55000 + Math.floor(Math.random() * 5000);
  postgres = new EmbeddedPostgres({
    databaseDir: path.join(directory, 'data'),
    user: 'postgres',
    password: 'postgres',
    port,
    persistent: true,
    initdbFlags: ['--encoding=UTF8', '--locale=C'],
    onLog: () => {},
    onError: () => {},
  });
  await postgres.initialise();
  await postgres.start();

  const DATABASE_URL = `postgresql://postgres:postgres@127.0.0.1:${port}/postgres`;
  const client = new pg.Client({ connectionString: DATABASE_URL });
  await client.connect();
  const connection = {
    query: (text, params) => client.query(text, params),
    exec: (text) => client.query(text),
  };
  await createHostedSchemas(connection);
  await applyMigrations(connection, await readMigrations());
  await client.end();

  const env = loadEnv({
    NODE_ENV: 'test',
    DATABASE_URL,
    DATABASE_SSL: 'disable',
    DATABASE_POOL_MAX: '15',
    OCR_ENABLED: 'false',
    LIMIT_STORAGE_MB: '1',
  });
  const logger = createLogger({ level: 'silent' });
  database = createDatabase(env, logger);
  const build = () =>
    createServices({
      env,
      logger,
      database,
      overrides: { storage, inferenceProvider: model, push: { available: false } },
    });
  // Two complete servers on the same database
  first = build();
  second = build();
}, 120_000);

afterAll(async () => {
  await database?.close();
  await postgres?.stop();
  await rm(directory, { recursive: true, force: true, maxRetries: 20, retryDelay: 250 });
});

const many = (count, work) => Promise.allSettled(Array.from({ length: count }, (_, i) => work(i)));
const succeeded = (results) => results.filter((result) => result.status === 'fulfilled');

async function prepare() {
  const userId = await createUser(database);
  await first.account.setConsent(userId, { granted: true, version: '2026-12' });
  const taskId = randomUUID();
  const operation = {
    operationId: randomUUID(),
    type: 'task.create',
    entityId: taskId,
    data: { title: 'Concurrent task' },
  };
  await first.operations.applyBatch(userId, [operation]);
  const draft = await first.criteria.saveDraft(userId, taskId, {
    criteria: [criterion('It is written down', 100, { mandatory: true })],
  });
  await first.criteria.confirm(userId, taskId, draft.id);
  const evidence = await first.evidence.addContent(userId, taskId, {
    id: randomUUID(),
    type: 'text',
    text: 'It is written down.',
  });
  return { userId, taskId, evidenceId: evidence.id };
}

describe('on a real PostgreSQL server', () => {
  it('a shared allowance is never exceeded', async () => {
    const results = await many(60, (i) =>
      (i % 2 ? first : second).usage.reserve(null, 'inference_units', 10, 250),
    );
    expect(succeeded(results).filter((result) => result.value !== null)).toHaveLength(25);
    expect(await first.usage.usedToday(null, 'inference_units')).toBe(250);
    await database.query("delete from usage_counters where metric = 'inference_units'");
  });

  it('one operation sent many times has one effect', async () => {
    const userId = await createUser(database);
    const operation = {
      operationId: randomUUID(),
      type: 'task.create',
      entityId: randomUUID(),
      data: { title: 'Only one' },
    };
    const results = await many(15, () => first.operations.applyBatch(userId, [operation]));
    const statuses = succeeded(results).map((result) => result.value[0].status);
    expect(statuses).toEqual(Array(15).fill('applied'));
    const { rows } = await database.query('select version from tasks where user_id = $1', [userId]);
    expect(rows).toEqual([{ version: 1 }]);
  });

  it('changes by one user get different, gapless numbers', async () => {
    const userId = await createUser(database);
    await many(20, () =>
      first.operations.applyBatch(userId, [
        {
          operationId: randomUUID(),
          type: 'task.create',
          entityId: randomUUID(),
          data: { title: 'Numbered' },
        },
      ]),
    );
    const { tasks, cursor } = await first.sync.changesSince(userId, 0, 500);
    expect(tasks).toHaveLength(20);
    expect(cursor).toBe(20);
  });

  it('only one of many submissions starts a verification', async () => {
    const { userId, taskId, evidenceId } = await prepare();
    const results = await many(10, () =>
      first.verification.submit(userId, taskId, { key: randomUUID(), evidenceIds: [evidenceId] }),
    );
    expect(succeeded(results)).toHaveLength(1);
    const { rows } = await database.query(
      'select count(*)::int as count from verification_jobs where task_id = $1',
      [taskId],
    );
    expect(rows[0].count).toBe(1);
    const job = succeeded(results)[0].value;
    await first.verification.cancel(userId, job.id);
  });

  it('each job is processed once by competing workers', async () => {
    model.answers = [reviewAnswer(['satisfied'])];
    model.requests.length = 0;
    const work = [];
    for (let index = 0; index < 12; index++) work.push(await prepare());
    for (const { userId, taskId, evidenceId } of work) {
      await first.verification.submit(userId, taskId, {
        key: randomUUID(),
        evidenceIds: [evidenceId],
      });
    }
    const counts = await Promise.all([
      first.worker.runOnce(),
      second.worker.runOnce(),
      first.worker.runOnce(),
      second.worker.runOnce(),
    ]);
    expect(counts.reduce((sum, count) => sum + count, 0)).toBe(12);
    expect(model.requests).toHaveLength(12);
    const { rows } = await database.query(
      'select status, count(*)::int as count from tasks where id = any($1) group by status',
      [work.map((item) => item.taskId)],
    );
    expect(rows).toEqual([{ status: 'completed', count: 12 }]);
  });

  it('cancelling and processing at the same time never leaves a task stuck', async () => {
    model.answers = [reviewAnswer(['satisfied'])];
    for (let round = 0; round < 40; round++) {
      const { userId, taskId, evidenceId } = await prepare();
      const job = await first.verification.submit(userId, taskId, {
        key: randomUUID(),
        evidenceIds: [evidenceId],
      });
      await Promise.all([first.worker.runOnce(), second.verification.cancel(userId, job.id)]);
      const { rows } = await database.query(
        `select t.status as task, j.status as job from tasks t join verification_jobs j on j.task_id = t.id
         where t.id = $1`,
        [taskId],
      );
      expect(['completed/succeeded', 'awaiting_evidence/cancelled']).toContain(
        `${rows[0].task}/${rows[0].job}`,
      );
    }
  });

  it('criteria cannot change under a verification that just started', async () => {
    for (let round = 0; round < 6; round++) {
      const { userId, taskId, evidenceId } = await prepare();
      const draft = await first.criteria.saveDraft(userId, taskId, {
        criteria: [criterion('Something different', 100, { mandatory: true })],
      });
      await Promise.allSettled([
        first.verification.submit(userId, taskId, {
          key: randomUUID(),
          evidenceIds: [evidenceId],
        }),
        second.criteria.confirm(userId, taskId, draft.id),
      ]);
      const { rows } = await database.query(
        `select 1 from verification_jobs j join tasks t on t.id = j.task_id
         where t.id = $1 and j.criteria_version_id <> t.active_criteria_version_id`,
        [taskId],
      );
      expect(rows).toEqual([]);
    }
  });

  it('parallel uploads cannot exceed the storage limit', async () => {
    const { userId, taskId } = await prepare();
    const results = await many(8, (index) =>
      first.evidence.addFile(
        userId,
        taskId,
        { id: randomUUID(), type: 'document' },
        { originalname: 'a.txt', buffer: Buffer.alloc(300 * 1024, 65 + index) },
      ),
    );
    expect(succeeded(results)).toHaveLength(3);
    const { rows } = await database.query('select storage_used($1) as used', [userId]);
    expect(Number(rows[0].used)).toBe(3 * 300 * 1024);
  });

  it('two copies of one upload end as one item', async () => {
    const { userId, taskId } = await prepare();
    const id = randomUUID();
    const results = await many(4, () =>
      first.evidence.addFile(
        userId,
        taskId,
        { id, type: 'document' },
        { originalname: 'same.txt', buffer: Buffer.from('the same text') },
      ),
    );
    expect(succeeded(results).map((result) => result.value.id)).toEqual([id, id, id, id]);
    await first.maintenance.runOnce();
    const stored = [...storage.files.keys()].filter((name) => name.includes(id));
    const { rows } = await database.query('select storage_path from evidence where id = $1', [id]);
    expect(stored).toEqual([rows[0].storage_path]);
  });
});

import { randomUUID } from 'node:crypto';
import { once } from 'node:events';
import request from 'supertest';
import { createApp } from '../../src/app.js';
import { loadEnv } from '../../src/config/env.js';
import { createLogger } from '../../src/config/logger.js';
import { createDatabase } from '../../src/db/database.js';
import { createServices } from '../../src/services/index.js';
import { AppError } from '../../src/utils/errors.js';
import { createEmbeddedDatabase } from './embeddedDatabase.js';
import { createUser } from './fixtures.js';
import { startDatabaseServer } from './testDatabaseServer.js';

// Private file storage kept in memory, which can be told to fail
export function createMemoryStorage() {
  const files = new Map();
  const storage = {
    files,
    failure: null,
    check() {
      if (storage.failure) throw storage.failure;
    },
    async upload(path, content) {
      storage.check();
      files.set(path, content);
    },
    async download(path) {
      storage.check();
      return files.get(path) ?? null;
    },
    async remove(paths) {
      storage.check();
      for (const path of paths) files.delete(path);
    },
    async signedPath(path, seconds) {
      return `/storage/v1/object/sign/evidence/${path}?token=${seconds}`;
    },
  };
  return storage;
}

// Stands in for the hosted model. Each answer is a value, an error or a function of the request
export function createScriptedModel() {
  const model = {
    name: 'scripted',
    model: 'test-model',
    requests: [],
    answers: [],
    async complete(input) {
      model.requests.push(input);
      const next = model.answers.length > 1 ? model.answers.shift() : model.answers[0];
      const value = typeof next === 'function' ? await next(input) : next;
      if (value instanceof Error) throw value;
      return {
        output: typeof value === 'string' ? value : JSON.stringify(value),
        inputTokens: 1000,
        outputTokens: 200,
      };
    },
  };
  return model;
}

export async function createTestApp({ settings = {}, overrides = {} } = {}) {
  const embedded = await createEmbeddedDatabase();
  const server = await startDatabaseServer(embedded);
  const env = loadEnv({
    NODE_ENV: 'test',
    DATABASE_URL: server.url,
    DATABASE_SSL: 'disable',
    DATABASE_POOL_MAX: '1',
    RATE_LIMIT_PER_MINUTE: '100000',
    OCR_ENABLED: 'false',
    ...settings,
  });
  const logger = createLogger({ level: process.env.TEST_LOG_LEVEL ?? 'silent' });
  const database = createDatabase(env, logger);
  const storage = createMemoryStorage();
  const model = createScriptedModel();
  const services = createServices({
    env,
    logger,
    database,
    overrides: {
      storage,
      inferenceProvider: model,
      push: { available: false },
      verifyToken: async (token) => {
        const [, sub] = token.split('.');
        if (!/^[0-9a-f-]{36}$/.test(sub)) throw new AppError(401, 'session_invalid', 'no');
        return { sub, amr: [{ method: 'password', timestamp: Date.now() / 1000 }] };
      },
      ...overrides,
    },
  });
  // One open server for all requests, as in production
  const app = createApp({ env, logger, database, version: 'test', services }).listen(
    0,
    '127.0.0.1',
  );
  await once(app, 'listening');

  const as = (userId) => {
    const send = (method, path, body) => {
      const call = request(app)[method](`/v1${path}`).set('authorization', `Bearer t.${userId}.x`);
      return body === undefined ? call : call.send(body);
    };
    const apply = async (type, entityId, extra = {}) => {
      const operation = { operationId: randomUUID(), type, entityId, ...extra };
      const { body } = await send('post', '/operations', { operations: [operation] });
      return body.results[0];
    };
    return {
      id: userId,
      get: (path) => send('get', path),
      post: (path, body = {}) => send('post', path, body),
      put: (path, body) => send('put', path, body),
      patch: (path, body) => send('patch', path, body),
      delete: (path) => send('delete', path),
      apply,
      async createTask(data = {}) {
        const id = randomUUID();
        const result = await apply('task.create', id, { data: { title: 'Build login', ...data } });
        if (result.status !== 'applied') throw new Error(JSON.stringify(result));
        return id;
      },
      consent: () => send('post', '/me/consent', { granted: true, version: '2026-12' }),
      async confirm(taskId, criteria) {
        const draft = await send('put', `/tasks/${taskId}/criteria/draft`, { criteria });
        if (draft.status !== 200) throw new Error(JSON.stringify(draft.body));
        const confirmed = await send('post', `/tasks/${taskId}/criteria/confirm`, {
          versionId: draft.body.id,
        });
        return confirmed.body;
      },
      async addText(taskId, text) {
        const id = randomUUID();
        const { status, body } = await send('post', `/tasks/${taskId}/evidence`, {
          id,
          type: 'text',
          text,
        });
        if (status !== 201) throw new Error(JSON.stringify(body));
        return id;
      },
      addFile(
        taskId,
        content,
        { type = 'screenshot', name = 'proof.png', id = randomUUID() } = {},
      ) {
        return request(app)
          .post(`/v1/tasks/${taskId}/evidence/file`)
          .set('authorization', `Bearer t.${userId}.x`)
          .field('id', id)
          .field('type', type)
          .attach('file', content, name);
      },
      submit: (taskId, evidenceIds, key = randomUUID()) =>
        send('post', `/tasks/${taskId}/verifications`, { key, evidenceIds }),
    };
  };

  return {
    app,
    env,
    database,
    storage,
    model,
    services,
    as,
    newUser: async (name) => as(await createUser(database, name)),
    status: async (taskId) =>
      (await database.query('select status from tasks where id = $1', [taskId])).rows[0]?.status,
    async close() {
      app.closeAllConnections();
      await new Promise((resolve) => app.close(resolve));
      await database.close();
      await server.stop();
      await embedded.close();
    },
  };
}

// Criterion with sensible defaults
export const criterion = (description, weight, extra = {}) => ({
  description,
  weight,
  evidenceTypes: ['text', 'screenshot', 'document'],
  ...extra,
});

// A model answer that gives the same verdict to each listed criterion
export const reviewAnswer = (verdicts, extra = {}) => ({
  criteria: verdicts.map((verdict, index) => ({
    id: `C${index + 1}`,
    verdict: verdict.verdict ?? verdict,
    confidence: verdict.confidence ?? 0.95,
    reasoning: verdict.reasoning ?? 'The evidence shows it.',
    evidence: verdict.evidence ?? ['E1'],
    missing: verdict.missing ?? [],
  })),
  evidence: [],
  contradictions: [],
  ...extra,
});

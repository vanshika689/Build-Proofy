import { Writable } from 'node:stream';
import request from 'supertest';
import { beforeEach, describe, expect, it } from 'vitest';
import { createApp } from '../../src/app.js';
import { loadEnv } from '../../src/config/env.js';
import { createLogger } from '../../src/config/logger.js';
import { startServer } from '../../src/start.js';

const DATABASE_URL = 'postgresql://u:p@localhost/db';
const working = { ping: async () => {}, close: async () => {} };
const broken = {
  ping: async () => {
    throw Object.assign(new Error('connect failed for hunter2'), { code: 'ECONNREFUSED' });
  },
};

let logs;
beforeEach(() => {
  logs = [];
});

function build({ database = working, ...settings } = {}) {
  const stream = new Writable({
    write(chunk, encoding, done) {
      logs.push(chunk.toString());
      done();
    },
  });
  return createApp({
    env: loadEnv({ DATABASE_URL, ...settings }),
    logger: createLogger({ stream }),
    database,
    version: '9.9.9',
  });
}

describe('health checks', () => {
  it('reports that the process is running without using the database', async () => {
    const response = await request(build({ database: broken })).get('/health');
    expect(response.status).toBe(200);
    expect(response.body).toEqual({ status: 'ok' });
  });

  it('reports ready with the oldest supported app build', async () => {
    const response = await request(build({ MINIMUM_APP_BUILD: '3' })).get('/health/ready');
    expect(response.status).toBe(200);
    expect(response.headers['cache-control']).toBe('no-store');
    expect(response.body).toEqual({
      status: 'ready',
      checks: { database: 'ok' },
      version: '9.9.9',
      minimumAppBuild: 3,
    });
  });

  it('reports a database outage without leaking details', async () => {
    const response = await request(build({ database: broken })).get('/health/ready');
    expect(response.status).toBe(503);
    expect(response.body).toMatchObject({
      status: 'degraded',
      checks: { database: 'unavailable' },
    });
    expect(JSON.stringify(response.body) + logs.join('')).not.toContain('hunter2');
  });
});

describe('request handling', () => {
  it('returns a consistent error with a request id', async () => {
    const response = await request(build()).get('/missing');
    expect(response.status).toBe(404);
    expect(response.body.error).toMatchObject({
      code: 'not_found',
      requestId: response.headers['x-request-id'],
    });
  });

  it('rejects invalid and oversized JSON', async () => {
    const app = build();
    const invalid = await request(app)
      .post('/x')
      .set('content-type', 'application/json')
      .send('{bad');
    expect(invalid.status).toBe(400);
    expect(invalid.body.error.code).toBe('invalid_json');
    const large = await request(app)
      .post('/x')
      .send({ text: 'a'.repeat(250_000) });
    expect(large.status).toBe(413);
  });

  it('limits repeated requests but keeps the liveness check open', async () => {
    const app = build({ RATE_LIMIT_PER_MINUTE: '2' });
    await request(app).get('/health/ready');
    await request(app).get('/health/ready');
    const response = await request(app).get('/health/ready');
    expect(response.status).toBe(429);
    expect(response.body.error.code).toBe('rate_limited');
    expect((await request(app).get('/health')).status).toBe(200);
  });

  it('sends security headers and hides the framework', async () => {
    const { headers } = await request(build()).get('/health');
    expect(headers['x-content-type-options']).toBe('nosniff');
    expect(headers['strict-transport-security']).toBeDefined();
    expect(headers['x-powered-by']).toBeUndefined();
  });

  it('keeps query strings out of the logs', async () => {
    await request(build()).get('/missing?token=private-value');
    expect(logs.join('')).toContain('/missing');
    expect(logs.join('')).not.toContain('private-value');
  });
});

describe('server', () => {
  it('starts on a free port and stops cleanly', async () => {
    let closed = 0;
    const database = {
      ...working,
      close: async () => {
        closed += 1;
      },
    };
    const env = loadEnv({ DATABASE_URL, PORT: '0', HOST: '127.0.0.1' });
    const logger = createLogger({ level: 'silent' });
    const { server, stop } = await startServer({ env, logger, database });
    const url = `http://127.0.0.1:${server.address().port}/health`;
    expect((await fetch(url)).status).toBe(200);
    await Promise.all([stop(), stop()]);
    expect(closed).toBe(1);
    await expect(fetch(url)).rejects.toThrow();
  });
});

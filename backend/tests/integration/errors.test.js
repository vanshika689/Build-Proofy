import { Writable } from 'node:stream';
import express from 'express';
import { pinoHttp } from 'pino-http';
import request from 'supertest';
import { describe, expect, it } from 'vitest';
import { createApp } from '../../src/app.js';
import { loadEnv } from '../../src/config/env.js';
import { createLogger } from '../../src/config/logger.js';
import { errorHandler } from '../../src/middleware/errorHandler.js';

function collectLogs() {
  const logs = [];
  const stream = new Writable({
    write(chunk, encoding, done) {
      logs.push(chunk.toString());
      done();
    },
  });
  return { logs, logger: createLogger({ stream }) };
}

describe('unreadable requests', () => {
  it.each([
    ['an unknown encoding', { 'content-encoding': 'foo' }, 415, 'unsupported_media_type'],
    [
      'an unknown charset',
      { 'content-type': 'application/json; charset=foo' },
      415,
      'unsupported_media_type',
    ],
    ['damaged compression', { 'content-encoding': 'gzip' }, 400, 'invalid_request'],
  ])('with %s are a client error', async (name, headers, status, code) => {
    const { logs, logger } = collectLogs();
    const app = createApp({
      env: loadEnv({ DATABASE_URL: 'postgresql://u:p@localhost/db' }),
      logger,
      database: {},
      version: '1',
    });
    const response = await request(app)
      .post('/x')
      .set({ 'content-type': 'application/json', ...headers })
      .send('{"a":1}');
    expect(response.status).toBe(status);
    expect(response.body.error).toMatchObject({
      code,
      requestId: response.headers['x-request-id'],
    });
    expect(logs.join('')).not.toContain('unhandled request error');
  });
});

describe('unexpected failures', () => {
  function failingApp(error) {
    const { logs, logger } = collectLogs();
    const app = express();
    app.use(pinoHttp({ logger, genReqId: () => 'request-1' }));
    app.get('/fail/:id', () => {
      throw error;
    });
    app.use(errorHandler);
    return { app, logs };
  }

  it('are logged but not described to the user', async () => {
    const { app, logs } = failingApp(new Error('relation "secret_table" does not exist'));
    const response = await request(app).get('/fail/1');
    expect(response.status).toBe(500);
    expect(response.body).toEqual({
      error: {
        code: 'internal_error',
        message: 'Something went wrong. Please try again.',
        requestId: 'request-1',
      },
    });
    expect(logs.join('')).toContain('secret_table');
  });

  it('of another service keep its status private', async () => {
    const error = Object.assign(new Error('Not Found: provider'), { status: 404 });
    const response = await request(failingApp(error).app).get('/fail/1');
    expect(response.status).toBe(500);
    expect(JSON.stringify(response.body)).not.toContain('provider');
  });

  it('do not include a malformed address', async () => {
    const response = await request(failingApp(new Error('unused')).app).get('/fail/%E0%A4%A');
    expect(response.status).toBe(400);
    expect(response.body.error.code).toBe('invalid_request');
  });
});

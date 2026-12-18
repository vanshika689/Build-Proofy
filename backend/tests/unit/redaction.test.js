import { Writable } from 'node:stream';
import { describe, expect, it } from 'vitest';
import { createLogger } from '../../src/config/logger.js';

function record(write) {
  const lines = [];
  const stream = new Writable({
    write(chunk, encoding, done) {
      lines.push(chunk.toString());
      done();
    },
  });
  write(createLogger({ stream }));
  expect(lines).toHaveLength(1);
  return JSON.parse(lines[0]);
}

describe('log redaction', () => {
  it.each([
    ['nested objects', { a: { b: { c: { token: 'hunter2' } } } }],
    ['arrays', { list: [{ deep: [{ password: 'hunter2' }] }] }],
    ['capitalised names', { headers: { Authorization: 'hunter2', COOKIE: 'hunter2' } }],
    [
      'other spellings',
      { 'api-key': 'hunter2', client_secret: 'hunter2', SMTP_PASSWORD: 'hunter2' },
    ],
    ['service keys', { SUPABASE_SERVICE_ROLE_KEY: 'hunter2', privateKey: 'hunter2' }],
    ['objects stored under a secret name', { credentials: { user: 'a', value: 'hunter2' } }],
    ['connection addresses', { url: 'postgresql://user:hunter2@db.example.com/app' }],
    ['passwords containing @ or /', { url: 'postgresql://user:a/b@hunter2@db.example.com/app' }],
    ['query strings', { url: 'https://example.com/cb?access_token=hunter2&x=1' }],
    ['error messages', { err: new Error('cannot reach postgresql://user:hunter2@db/app') }],
    ['error details', { err: Object.assign(new Error('x'), { config: { token: 'hunter2' } }) }],
    ['error causes', { err: new Error('x', { cause: new Error('password=hunter2') }) }],
    ['bearer tokens in text', { note: 'sent Authorization: Bearer hunter2' }],
    ['JSON inside text', { note: '{"refresh_token":"hunter2"}' }],
  ])('covers %s', (name, entry) => {
    expect(JSON.stringify(record((logger) => logger.info(entry)))).not.toContain('hunter2');
  });

  it('covers the message and child loggers', () => {
    const line = record((logger) =>
      logger.child({ session: { accessToken: 'hunter2' } }).warn('login password=hunter2 failed'),
    );
    expect(JSON.stringify(line)).not.toContain('hunter2');
    expect(line.msg).toMatch(/^login password=.* failed$/);
  });

  it('keeps ordinary details readable', () => {
    const entry = {
      path: '/health/ready',
      statusCode: 200,
      tokensUsed: 120,
      url: 'https://example.com/tasks?page=2',
      note: 'task 42 finished at 10:30',
    };
    expect(record((logger) => logger.info(entry, 'done'))).toMatchObject({ ...entry, msg: 'done' });
  });
});

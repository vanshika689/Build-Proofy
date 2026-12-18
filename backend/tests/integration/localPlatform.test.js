import { mkdtemp, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { generateKeyPair, SignJWT } from 'jose';
import pg from 'pg';
import request from 'supertest';
import { afterAll, beforeAll, beforeEach, describe, expect, it } from 'vitest';
import { createLocalPlatform, localPublicKey, localServiceKey } from '../../dev/localPlatform.js';
import { createEmbeddedDatabase } from '../helpers/embeddedDatabase.js';
import { startDatabaseServer } from '../helpers/testDatabaseServer.js';

let embedded;
let server;
let db;
let app;
let directory;
const codes = [];

beforeAll(async () => {
  // Connected over a socket as in the local environment
  embedded = await createEmbeddedDatabase();
  server = await startDatabaseServer(embedded);
  db = new pg.Pool({ connectionString: server.url, max: 1 });
  directory = await mkdtemp(path.join(tmpdir(), 'local-platform-'));
  app = await createLocalPlatform({
    database: db,
    directory,
    baseUrl: () => 'http://127.0.0.1:54321',
    onEmail: (email) => codes.push(email),
  });
});
beforeEach(() => {
  codes.length = 0;
});
afterAll(async () => {
  await db.end();
  await server.stop();
  await embedded.close();
  await rm(directory, { recursive: true, force: true });
});

const auth = (method, url) => request(app)[method](`/auth/v1${url}`).set('apikey', localPublicKey);
const lastCode = () => codes.at(-1).code;
const signIn = (email, password) =>
  auth('post', '/token?grant_type=password').send({ email, password });

let count = 0;
async function registeredAccount(password = 'first-pass-1') {
  const email = `reset-${++count}@example.com`;
  await auth('post', '/signup').send({ email, password }).expect(200);
  await auth('post', '/verify').send({ type: 'signup', email, token: lastCode() }).expect(200);
  return email;
}

async function recoverySession(email) {
  await auth('post', '/recover').send({ email }).expect(200);
  expect(codes.at(-1)).toMatchObject({ email, kind: 'recovery' });
  const response = await auth('post', '/verify').send({
    type: 'recovery',
    email,
    token: lastCode(),
  });
  expect(response.status).toBe(200);
  return response.body.access_token;
}

const changePassword = (token, password) =>
  auth('put', '/user').set('authorization', `Bearer ${token}`).send({ password });

describe('password reset', () => {
  it('sets a new password, after which only the new one works', async () => {
    const email = await registeredAccount('first-pass-1');
    const token = await recoverySession(email);

    const changed = await changePassword(token, 'second-pass-2');
    expect(changed.status).toBe(200);
    expect(changed.body.email).toBe(email);

    const old = await signIn(email, 'first-pass-1');
    expect(old.status).toBe(400);
    expect(old.body.error_code).toBe('invalid_credentials');
    expect((await signIn(email, 'second-pass-2')).status).toBe(200);
  });

  it('refuses a wrong code and keeps the old password', async () => {
    const email = await registeredAccount();
    await auth('post', '/recover').send({ email }).expect(200);
    const wrong = lastCode() === '123456' ? '654321' : '123456';
    const response = await auth('post', '/verify').send({ type: 'recovery', email, token: wrong });
    expect(response.status).toBe(403);
    expect(response.body.error_code).toBe('otp_expired');
    expect((await signIn(email, 'first-pass-1')).status).toBe(200);
  });

  it('refuses an expired code', async () => {
    const email = await registeredAccount();
    await auth('post', '/recover').send({ email }).expect(200);
    await db.query(
      `update local_auth.accounts set code_expires = now() - interval '1 minute'
       where user_id = (select id from auth.users where email = $1)`,
      [email],
    );
    const response = await auth('post', '/verify').send({
      type: 'recovery',
      email,
      token: lastCode(),
    });
    expect(response.status).toBe(403);
    expect(response.body.error_code).toBe('otp_expired');
  });

  it('uses each code once and keeps codes for one purpose', async () => {
    const email = await registeredAccount();
    await auth('post', '/recover').send({ email }).expect(200);
    const code = lastCode();
    const asSignup = await auth('post', '/verify').send({ type: 'signup', email, token: code });
    expect(asSignup.status).toBe(403);
    await auth('post', '/verify').send({ type: 'recovery', email, token: code }).expect(200);
    const again = await auth('post', '/verify').send({ type: 'recovery', email, token: code });
    expect(again.status).toBe(403);
  });

  it('refuses a short new password', async () => {
    const token = await recoverySession(await registeredAccount());
    const response = await changePassword(token, 'short');
    expect(response.status).toBe(422);
    expect(response.body.error_code).toBe('weak_password');
  });
});

describe('signed-in requests', () => {
  it('lets a signed-in user change the password', async () => {
    const email = await registeredAccount('first-pass-1');
    const { body } = await signIn(email, 'first-pass-1');
    expect((await changePassword(body.access_token, 'second-pass-2')).status).toBe(200);
    expect((await signIn(email, 'second-pass-2')).status).toBe(200);
  });

  it('refuses tokens that it did not sign', async () => {
    const email = await registeredAccount('first-pass-1');
    const { privateKey } = await generateKeyPair('ES256');
    const forged = await new SignJWT({ sub: 'someone', email })
      .setProtectedHeader({ alg: 'ES256', kid: 'local' })
      .setIssuer('http://127.0.0.1:54321/auth/v1')
      .setExpirationTime('1h')
      .sign(privateKey);
    for (const token of [forged, 'not-a-token']) {
      const response = await changePassword(token, 'second-pass-2');
      expect(response.status).toBe(401);
      expect(response.body.error_code).toBe('bad_jwt');
    }
    expect((await signIn(email, 'first-pass-1')).status).toBe(200);
  });

  it('ends the session on sign-out', async () => {
    const email = await registeredAccount();
    const { body } = await signIn(email, 'first-pass-1');
    await auth('post', '/logout?scope=local')
      .set('authorization', `Bearer ${body.access_token}`)
      .expect(204);
    const refresh = await auth('post', '/token?grant_type=refresh_token').send({
      refresh_token: body.refresh_token,
    });
    expect(refresh.status).toBe(400);
    expect(refresh.body.error_code).toBe('refresh_token_not_found');
  });

  it('serves a stored file through a signed link only', async () => {
    const service = (method, url) =>
      request(app)[method](`/storage/v1${url}`).set('apikey', localServiceKey);
    await service('post', '/object/evidence/user/a.txt')
      .set('content-type', 'text/plain')
      .send('proof')
      .expect(200);
    const { body } = await service('post', '/object/sign/evidence/user/a.txt')
      .send({ expiresIn: 60 })
      .expect(200);

    const file = await request(app).get(`/storage/v1${body.signedURL}`);
    expect(file.status).toBe(200);
    expect(file.text).toBe('proof');
    const other = body.signedURL.replace('a.txt', 'b.txt');
    expect((await request(app).get(`/storage/v1${other}`)).status).toBe(400);
  });
});

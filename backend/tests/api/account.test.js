import { randomBytes, randomUUID } from 'node:crypto';
import { exportJWK, generateKeyPair, SignJWT, createLocalJWKSet } from 'jose';
import { afterAll, beforeAll, beforeEach, describe, expect, it } from 'vitest';
import { createTokenVerifier, requireRecentSignIn } from '../../src/middleware/authenticate.js';
import { createTestApp } from '../helpers/testApp.js';

const github = {
  grant: { token: 'gho_secret', scopes: [] },
  profile: { id: 42, login: 'asha' },
  revoked: [],
  revokeFails: false,
  async exchangeCode(input) {
    github.exchanged = input;
    return input.code === 'good' ? github.grant : null;
  },
  get: async () => ({ status: 200, data: github.profile }),
  async revoke(token) {
    if (github.revokeFails) throw new Error('GitHub is down');
    github.revoked.push(token);
  },
};
// Like the hosted sign-in service, whose database role may not run the app's
// triggers: it fails while the account still has data
const accountAdmin = {
  deleted: [],
  async deleteAccount(userId) {
    const { rowCount } = await api.database.query('select 1 from profiles where id = $1', [userId]);
    if (rowCount) throw new Error('account deletion answered 500');
    await api.database.query('delete from auth.users where id = $1', [userId]);
    accountAdmin.deleted.push(userId);
  },
};
const push = {
  available: true,
  sent: [],
  answer: 'sent',
  async send(token, notification) {
    push.sent.push({ token, kind: notification.kind });
    if (push.answer instanceof Error) throw push.answer;
    return push.answer;
  },
};

let api;
let user;
let signedInAt;
beforeAll(async () => {
  api = await createTestApp({
    settings: {
      PUBLIC_URL: 'https://api.example.com',
      GITHUB_CLIENT_ID: 'client',
      GITHUB_CLIENT_SECRET: 'client-secret',
      TOKEN_ENCRYPTION_KEY: randomBytes(32).toString('base64'),
    },
    overrides: {
      github,
      accountAdmin,
      push,
      verifyToken: async (token) => ({
        sub: token.split('.')[1],
        amr: [{ method: 'password', timestamp: signedInAt }],
      }),
    },
  });
});
beforeEach(async () => {
  signedInAt = Date.now() / 1000;
  user = await api.newUser();
  push.sent.length = 0;
  push.answer = 'sent';
  github.revoked.length = 0;
  github.revokeFails = false;
  github.grant = { token: 'gho_secret', scopes: [] };
  // Each test links its own GitHub account
  github.profile = { id: Math.floor(Math.random() * 1e9), login: 'asha' };
});
afterAll(() => api.close());

describe('deleting an account', () => {
  it('needs a recent sign-in and the exact confirmation', async () => {
    expect((await user.post('/me/delete', { confirm: 'yes' })).status).toBe(400);
    signedInAt = Date.now() / 1000 - 3600;
    const old = await user.post('/me/delete', { confirm: 'DELETE' });
    expect(old.status).toBe(403);
    expect(old.body.error.code).toBe('sign_in_again');
    expect(accountAdmin.deleted).not.toContain(user.id);
  });

  it('removes every row and leaves the files to the cleanup', async () => {
    const task = await user.createTask();
    await user.addText(task, 'private words');
    const other = await api.newUser();
    const kept = await other.createTask();
    expect((await user.post('/me/delete', { confirm: 'DELETE' })).status).toBeLessThan(300);
    for (const table of ['tasks', 'evidence', 'user_preferences', 'audit_logs']) {
      const { rows } = await api.database.query(
        `select count(*)::int as count from ${table} where user_id = $1`,
        [user.id],
      );
      expect(rows[0].count, table).toBe(0);
    }
    expect((await user.get('/me')).status).toBe(401);
    expect(await api.status(kept)).toBe('pending');
  });

  it('works while GitHub is down', async () => {
    await link();
    github.revokeFails = true;
    expect((await user.post('/me/delete', { confirm: 'DELETE' })).status).toBeLessThan(300);
    expect(accountAdmin.deleted).toContain(user.id);
  });
});

async function start(from = user, options = { includePrivate: false }) {
  const { body } = await from.post('/github/start', options);
  return new URL(body.url);
}
async function link() {
  const address = await start();
  return user.post('/github/finish', {
    code: 'good',
    state: address.searchParams.get('state'),
  });
}

describe('linking GitHub', () => {
  it('asks for no scope by default and protects the code', async () => {
    const address = await start();
    expect(address.origin).toBe('https://github.com');
    expect(address.searchParams.get('scope')).toBe('');
    expect(address.searchParams.get('code_challenge_method')).toBe('S256');
    const wide = await start(user, { includePrivate: true });
    expect(wide.searchParams.get('scope')).toBe('repo');
  });

  it('stores the token encrypted and never returns it', async () => {
    const linked = await link();
    expect(linked.body).toEqual({ login: 'asha', includesPrivate: false });
    expect(github.exchanged.verifier.length).toBeGreaterThanOrEqual(43);
    const { rows } = await api.database.query(
      'select access_token_encrypted as token from linked_accounts where user_id = $1',
      [user.id],
    );
    expect(rows[0].token).not.toContain('gho_secret');
    expect((await api.services.githubService.account(user.id)).token).toBe('gho_secret');
    const me = await user.get('/me');
    expect(me.body.github.login).toBe('asha');
    expect(JSON.stringify(me.body)).not.toContain('gho_');
  });

  it('refuses a state of someone else, a used one and an expired one', async () => {
    const other = await api.newUser();
    const state = (await start()).searchParams.get('state');
    const finish = (who) => who.post('/github/finish', { code: 'good', state });
    expect((await finish(other)).body.error.code).toBe('link_failed');
    expect((await finish(user)).status).toBe(200);
    expect((await finish(user)).body.error.code).toBe('link_failed');

    const late = (await start()).searchParams.get('state');
    await api.database.query(
      "update oauth_states set expires_at = now() - interval '1 minute' where user_id = $1",
      [user.id],
    );
    const answer = await user.post('/github/finish', { code: 'good', state: late });
    expect(answer.body.error.code).toBe('link_failed');
  });

  it('refuses a GitHub account that belongs to another user', async () => {
    await link();
    const other = await api.newUser();
    const state = (await start(other)).searchParams.get('state');
    const answer = await other.post('/github/finish', { code: 'good', state });
    expect(answer.body.error.code).toBe('account_taken');
  });

  it('removes the token even when GitHub cannot revoke it', async () => {
    await link();
    expect((await user.delete('/github')).body.revoked).toBe(true);
    expect(github.revoked).toEqual(['gho_secret']);
    await link();
    github.revokeFails = true;
    expect((await user.delete('/github')).body.revoked).toBe(false);
    expect(await api.services.githubService.account(user.id)).toBeNull();
  });
});

describe('messages to phones', () => {
  const notify = async (kind = 'verification_finished') => {
    const { notifications } = api.services;
    const row = await notifications.create(api.database, {
      userId: user.id,
      taskId: await user.createTask(),
      kind,
      title: 'Private title',
    });
    await notifications.deliver(row);
    return row;
  };

  it('reach only the account that used the phone last', async () => {
    const token = `phone-${randomUUID()}`;
    const other = await api.newUser();
    await other.post('/devices', { token });
    await user.post('/devices', { token });
    await notify();
    expect(push.sent).toEqual([{ token, kind: 'verification_finished' }]);
    await other.post('/devices/remove', { token });
    await notify();
    expect(push.sent).toHaveLength(2);
    await user.post('/devices/remove', { token });
    await notify();
    expect(push.sent).toHaveLength(2);
  });

  it('forget phones that are gone, and survive an outage', async () => {
    await user.post('/devices', { token: `phone-${randomUUID()}` });
    push.answer = new Error('offline');
    await notify();
    push.answer = 'unregistered';
    await notify();
    await notify();
    expect(push.sent).toHaveLength(2);
  });

  it('are not created when the user switched them off', async () => {
    await user.patch('/me', { notifyVerification: false });
    expect(await notify()).toBeNull();
    expect(await notify('appeal_resolved')).not.toBeNull();
    await user.patch('/me', { notificationsEnabled: false });
    expect(await notify('appeal_resolved')).toBeNull();
  });
});

describe('analytics', () => {
  it('count only the tasks of the user', async () => {
    const other = await api.newUser();
    await other.createTask();
    await user.createTask({ dueAt: new Date(Date.now() - 86_400_000).toISOString() });
    await user.createTask();
    const { body } = await user.get('/analytics');
    expect(body.totals).toMatchObject({ total: 2, completed: 0, overdue: 1 });
    expect(body.days).toHaveLength(30);
    expect(body.recent.every((item) => item.taskTitle === 'Build login')).toBe(true);
  });
});

describe('session tokens', () => {
  const issuer = 'https://project.supabase.co/auth/v1';
  let keys;
  let sign;
  beforeAll(async () => {
    const pair = await generateKeyPair('ES256');
    const stranger = await generateKeyPair('ES256');
    const jwk = { ...(await exportJWK(pair.publicKey)), kid: 'one', alg: 'ES256' };
    keys = createLocalJWKSet({ keys: [jwk] });
    sign = (claims = {}, { key = pair.privateKey, expires = '5m' } = {}) =>
      new SignJWT({ role: 'authenticated', ...claims })
        .setProtectedHeader({ alg: 'ES256', kid: 'one' })
        .setSubject(claims.sub ?? randomUUID())
        .setIssuer(claims.iss ?? issuer)
        .setAudience(claims.aud ?? 'authenticated')
        .setExpirationTime(expires)
        .sign(key === 'stranger' ? stranger.privateKey : key);
  });
  const verifier = (options) =>
    createTokenVerifier({ SUPABASE_URL: 'https://project.supabase.co' }, options);

  it('are accepted only when everything fits', async () => {
    const verify = verifier({ keys });
    expect((await verify(await sign())).role).toBe('authenticated');
    for (const token of [
      await sign({}, { key: 'stranger' }),
      await sign({}, { expires: '-1h' }),
      await sign({ iss: 'https://other.supabase.co/auth/v1' }),
      await sign({ aud: 'anon' }),
      await sign({ role: 'service_role' }),
      await sign({ is_anonymous: true }),
      'a.b.c',
    ]) {
      await expect(verify(token)).rejects.toMatchObject({ status: 401 });
    }
  });

  it('do not sign the user out when the keys cannot be loaded', async () => {
    const verify = verifier({
      keys: async () => {
        throw new Error('connection lost');
      },
    });
    await expect(verify(await sign())).rejects.toMatchObject({ status: 503 });
  });

  it('count a refreshed session as old', () => {
    const check = (amr) => {
      let passed = false;
      const run = () => requireRecentSignIn()({ claims: { amr } }, {}, () => (passed = true));
      try {
        run();
      } catch {
        return false;
      }
      return passed;
    };
    const now = Date.now() / 1000;
    expect(check([{ method: 'password', timestamp: now - 60 }])).toBe(true);
    expect(check([{ method: 'password', timestamp: now - 3600 }])).toBe(false);
    expect(check([{ method: 'token_refresh', timestamp: now }])).toBe(false);
    expect(check(undefined)).toBe(false);
  });
});

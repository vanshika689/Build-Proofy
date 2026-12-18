import { randomBytes, randomInt, randomUUID, scryptSync, timingSafeEqual } from 'node:crypto';
import { mkdir, readFile, rm, writeFile } from 'node:fs/promises';
import path from 'node:path';
import express from 'express';
import {
  exportJWK,
  exportPKCS8,
  generateKeyPair,
  importJWK,
  importPKCS8,
  jwtVerify,
  SignJWT,
} from 'jose';

// Development stand-in for the hosted sign-in and file services. It answers the few hosted
// addresses that the server and the app use. Emails are printed instead of sent.
export const localServiceKey = 'local-development-service-key';
export const localPublicKey = 'local-development-public-key';

const schema = `
  create schema if not exists local_auth;
  create table if not exists local_auth.accounts (
    user_id uuid primary key references auth.users (id) on delete cascade,
    password text not null, confirmed boolean not null default false,
    code text, code_kind text, code_expires timestamptz
  );
  create table if not exists local_auth.sessions (
    refresh_token text primary key, session_id uuid not null,
    user_id uuid not null references auth.users (id) on delete cascade,
    method text not null, signed_in_at bigint not null
  );
`;

function hashPassword(password, salt = randomBytes(16).toString('hex')) {
  return `${salt}:${scryptSync(password, salt, 32).toString('hex')}`;
}

function passwordMatches(password, stored) {
  const [salt, expected] = stored.split(':');
  return timingSafeEqual(scryptSync(password, salt, 32), Buffer.from(expected, 'hex'));
}

async function loadKey(directory) {
  const file = path.join(directory, 'signing-key.pem');
  let pem;
  try {
    pem = await readFile(file, 'utf8');
  } catch {
    const pair = await generateKeyPair('ES256', { extractable: true });
    pem = await exportPKCS8(pair.privateKey);
    await writeFile(file, pem);
  }
  const key = await importPKCS8(pem, 'ES256', { extractable: true });
  const { d, ...publicJwk } = await exportJWK(key);
  void d;
  // Tokens are signed with the private key and can only be checked with the public one
  const verifyKey = await importJWK(publicJwk, 'ES256');
  return { key, verifyKey, publicJwk: { ...publicJwk, kid: 'local', alg: 'ES256', use: 'sig' } };
}

export async function createLocalPlatform({
  database,
  directory,
  baseUrl,
  accessSeconds = 3600,
  onEmail = () => {},
}) {
  const files = path.join(directory, 'files');
  await mkdir(files, { recursive: true });
  await database.query(schema);
  const { key, verifyKey, publicJwk } = await loadKey(directory);
  const issuer = `${baseUrl()}/auth/v1`;

  const app = express();
  app.disable('x-powered-by');
  const fail = (res, status, code, message) =>
    res.status(status).json({ code: status, error_code: code, msg: message });

  const sign = (claims, seconds) =>
    new SignJWT(claims)
      .setProtectedHeader({ alg: 'ES256', kid: 'local' })
      .setIssuer(issuer)
      .setIssuedAt()
      .setExpirationTime(Math.floor(Date.now() / 1000) + seconds)
      .sign(key);

  async function session(user, { method, sessionId = randomUUID(), signedInAt }) {
    const refreshToken = randomBytes(24).toString('base64url');
    await database.query(
      'insert into local_auth.sessions (refresh_token, session_id, user_id, method, signed_in_at) values ($1, $2, $3, $4, $5)',
      [refreshToken, sessionId, user.id, method, signedInAt],
    );
    const token = await sign(
      {
        sub: user.id,
        aud: 'authenticated',
        role: 'authenticated',
        email: user.email,
        session_id: sessionId,
        is_anonymous: false,
        amr: [{ method, timestamp: signedInAt }],
      },
      accessSeconds,
    );
    return {
      access_token: token,
      token_type: 'bearer',
      expires_in: accessSeconds,
      expires_at: Math.floor(Date.now() / 1000) + accessSeconds,
      refresh_token: refreshToken,
      user: { id: user.id, email: user.email, user_metadata: user.raw_user_meta_data },
    };
  }

  const findAccount = async (email) =>
    (
      await database.query(
        `select u.id, u.email, u.raw_user_meta_data, a.* from auth.users u
         join local_auth.accounts a on a.user_id = u.id where u.email = $1`,
        [String(email ?? '').toLowerCase()],
      )
    ).rows[0];

  async function sendCode(account, kind) {
    const code = String(randomInt(100_000, 1_000_000));
    await database.query(
      `update local_auth.accounts set code = $2, code_kind = $3, code_expires = now() + interval '1 hour'
       where user_id = $1`,
      [account.user_id, code, kind],
    );
    onEmail({ email: account.email, kind, code });
  }

  async function currentUser(req) {
    const token = /^Bearer (.+)$/.exec(req.get('authorization') ?? '')?.[1];
    const { payload } = await jwtVerify(token ?? '', verifyKey, { issuer });
    return payload;
  }

  const auth = express.Router();
  auth.use(express.json());
  auth.get('/.well-known/jwks.json', (req, res) => res.json({ keys: [publicJwk] }));
  auth.use((req, res, next) => {
    if ([localPublicKey, localServiceKey].includes(req.get('apikey'))) return next();
    return fail(res, 401, 'no_authorization', 'No API key found in request');
  });

  auth.post('/signup', async (req, res) => {
    const email = String(req.body.email ?? '').toLowerCase();
    const { password = '', data = {} } = req.body;
    if (!/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(email)) {
      return fail(res, 400, 'validation_failed', 'Unable to validate email address');
    }
    if (password.length < 8) {
      return fail(res, 422, 'weak_password', 'Password should be at least 8 characters.');
    }
    const existing = await findAccount(email);
    // The hosted service also hides whether an address is already registered
    if (existing?.confirmed) return res.json({ id: randomUUID(), email, identities: [] });
    if (existing) {
      await sendCode(existing, 'signup');
      return res.json({ id: existing.id, email });
    }
    const { rows } = await database.query(
      'insert into auth.users (email, raw_user_meta_data) values ($1, $2) returning id',
      [email, JSON.stringify(data)],
    );
    await database.query('insert into local_auth.accounts (user_id, password) values ($1, $2)', [
      rows[0].id,
      hashPassword(password),
    ]);
    await sendCode(await findAccount(email), 'signup');
    return res.json({ id: rows[0].id, email });
  });

  auth.post('/resend', async (req, res) => {
    const account = await findAccount(req.body.email);
    if (account && !account.confirmed) await sendCode(account, 'signup');
    res.json({});
  });

  auth.post('/recover', async (req, res) => {
    const account = await findAccount(req.body.email);
    if (account) await sendCode(account, 'recovery');
    res.json({});
  });

  auth.post('/verify', async (req, res) => {
    const { email, token, type } = req.body;
    const account = await findAccount(email);
    const kind = type === 'email' ? 'signup' : type;
    const valid =
      account?.code &&
      account.code === token &&
      account.code_kind === kind &&
      new Date(account.code_expires) > new Date();
    if (!valid) return fail(res, 403, 'otp_expired', 'Token has expired or is invalid');
    await database.query(
      'update local_auth.accounts set confirmed = true, code = null where user_id = $1',
      [account.user_id],
    );
    const signedInAt = Math.floor(Date.now() / 1000);
    return res.json(
      await session(account, { method: kind === 'recovery' ? 'recovery' : 'otp', signedInAt }),
    );
  });

  auth.post('/token', async (req, res) => {
    if (req.query.grant_type === 'password') {
      const account = await findAccount(req.body.email);
      if (!account || !passwordMatches(String(req.body.password ?? ''), account.password)) {
        return fail(res, 400, 'invalid_credentials', 'Invalid login credentials');
      }
      if (!account.confirmed) {
        return fail(res, 400, 'email_not_confirmed', 'Email not confirmed');
      }
      const signedInAt = Math.floor(Date.now() / 1000);
      return res.json(await session(account, { method: 'password', signedInAt }));
    }
    const { rows } = await database.query(
      'delete from local_auth.sessions where refresh_token = $1 returning *',
      [String(req.body.refresh_token ?? '')],
    );
    if (!rows.length) {
      return fail(res, 400, 'refresh_token_not_found', 'Invalid Refresh Token: Not Found');
    }
    const user = await database.query(
      'select id, email, raw_user_meta_data from auth.users where id = $1',
      [rows[0].user_id],
    );
    return res.json(
      await session(user.rows[0], {
        method: rows[0].method,
        sessionId: rows[0].session_id,
        signedInAt: Number(rows[0].signed_in_at),
      }),
    );
  });

  auth.put('/user', async (req, res) => {
    const user = await currentUser(req).catch(() => null);
    if (!user) return fail(res, 401, 'bad_jwt', 'invalid JWT');
    if (String(req.body.password ?? '').length < 8) {
      return fail(res, 422, 'weak_password', 'Password should be at least 8 characters.');
    }
    await database.query('update local_auth.accounts set password = $2 where user_id = $1', [
      user.sub,
      hashPassword(req.body.password),
    ]);
    return res.json({ id: user.sub, email: user.email });
  });

  auth.post('/logout', async (req, res) => {
    const user = await currentUser(req).catch(() => null);
    if (user) {
      await database.query('delete from local_auth.sessions where session_id = $1', [
        user.session_id,
      ]);
    }
    res.status(204).end();
  });

  const serviceOnly = (req, res, next) =>
    req.get('apikey') === localServiceKey
      ? next()
      : fail(res, 403, 'not_admin', 'User not allowed');
  auth.delete('/admin/users/:id', serviceOnly, async (req, res) => {
    const { rowCount } = await database.query('delete from auth.users where id = $1', [
      req.params.id,
    ]);
    return rowCount ? res.json({}) : fail(res, 404, 'user_not_found', 'User not found');
  });

  const storage = express.Router();
  const diskPath = (name) => {
    const target = path.resolve(files, name);
    if (!target.startsWith(files + path.sep)) throw new Error('invalid file name');
    return target;
  };
  const pathOf = (req) => req.params.path.join('/');

  storage.get('/object/sign/evidence/*path', async (req, res) => {
    const name = pathOf(req);
    const claims = await jwtVerify(String(req.query.token), verifyKey, { issuer }).catch(
      () => null,
    );
    if (claims?.payload.url !== name) return fail(res, 400, 'InvalidJWT', 'invalid signature');
    const [content, type] = await Promise.all([
      readFile(diskPath(name)),
      readFile(`${diskPath(name)}.type`, 'utf8'),
    ]);
    return res.type(type).send(content);
  });
  storage.use(serviceOnly);
  storage.post('/object/sign/evidence/*path', express.json(), async (req, res) => {
    const name = pathOf(req);
    const token = await sign({ url: name }, req.body.expiresIn);
    res.json({ signedURL: `/object/sign/evidence/${name}?token=${token}` });
  });
  storage.post(
    '/object/evidence/*path',
    express.raw({ type: () => true, limit: '11mb' }),
    async (req, res) => {
      const target = diskPath(pathOf(req));
      await mkdir(path.dirname(target), { recursive: true });
      await writeFile(target, req.body);
      await writeFile(`${target}.type`, req.get('content-type'));
      res.json({ Key: `evidence/${pathOf(req)}` });
    },
  );
  storage.get('/object/evidence/*path', async (req, res) => {
    try {
      res.send(await readFile(diskPath(pathOf(req))));
    } catch {
      res.status(400).json({ statusCode: '404', error: 'not_found', message: 'Object not found' });
    }
  });
  storage.delete('/object/evidence', express.json(), async (req, res) => {
    for (const name of req.body.prefixes) {
      await rm(diskPath(name), { force: true });
      await rm(`${diskPath(name)}.type`, { force: true });
    }
    res.json([]);
  });

  app.use('/auth/v1', auth);
  app.use('/storage/v1', storage);
  return app;
}

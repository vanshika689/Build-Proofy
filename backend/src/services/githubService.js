import { createCipheriv, createDecipheriv, createHash, randomBytes } from 'node:crypto';
import { AppError, notConfigured } from '../utils/errors.js';
import { recordAudit } from './auditService.js';

const hash = (value) => createHash('sha256').update(value).digest('hex');

// The account id is part of the seal, so a stored token is useless on another row
export function sealToken(token, key, userId) {
  const iv = randomBytes(12);
  const cipher = createCipheriv('aes-256-gcm', Buffer.from(key, 'base64'), iv);
  cipher.setAAD(Buffer.from(userId));
  const sealed = Buffer.concat([cipher.update(token, 'utf8'), cipher.final()]);
  return Buffer.concat([iv, cipher.getAuthTag(), sealed]).toString('base64');
}

export function openToken(value, key, userId) {
  const bytes = Buffer.from(value, 'base64');
  const decipher = createDecipheriv(
    'aes-256-gcm',
    Buffer.from(key, 'base64'),
    bytes.subarray(0, 12),
  );
  decipher.setAAD(Buffer.from(userId));
  decipher.setAuthTag(bytes.subarray(12, 28));
  return Buffer.concat([decipher.update(bytes.subarray(28)), decipher.final()]).toString('utf8');
}

export function createGithubService({ database, env, client: github }) {
  const available = Boolean(env.GITHUB_CLIENT_ID);
  const redirectUri = `${env.PUBLIC_URL?.replace(/\/$/, '')}/github/callback`;

  async function account(userId) {
    const { rows } = await database.query(
      "select * from linked_accounts where user_id = $1 and provider = 'github'",
      [userId],
    );
    if (!rows.length) return null;
    const [row] = rows;
    return {
      id: row.provider_account_id,
      login: row.login,
      token:
        row.access_token_encrypted && env.TOKEN_ENCRYPTION_KEY
          ? openToken(row.access_token_encrypted, env.TOKEN_ENCRYPTION_KEY, userId)
          : undefined,
    };
  }

  return {
    available,
    account,

    async start(userId, { includePrivate }) {
      if (!available) throw notConfigured('GitHub linking');
      const state = randomBytes(32).toString('base64url');
      const verifier = randomBytes(48).toString('base64url');
      const scopes = includePrivate ? ['repo'] : [];
      await database.query('delete from oauth_states where user_id = $1 or expires_at < now()', [
        userId,
      ]);
      await database.query(
        `insert into oauth_states (state_hash, user_id, code_verifier, scopes, expires_at)
         values ($1, $2, $3, $4, now() + interval '10 minutes')`,
        [hash(state), userId, verifier, scopes],
      );
      const url = new URL('https://github.com/login/oauth/authorize');
      url.search = new URLSearchParams({
        client_id: env.GITHUB_CLIENT_ID,
        redirect_uri: redirectUri,
        state,
        scope: scopes.join(' '),
        code_challenge: createHash('sha256').update(verifier).digest('base64url'),
        code_challenge_method: 'S256',
        allow_signup: 'false',
      }).toString();
      return { url: url.toString() };
    },

    // The signed-in app finishes the link, so nobody can attach an account to someone else
    async finish(userId, { code, state }) {
      if (!available) throw notConfigured('GitHub linking');
      const { rows } = await database.query(
        `delete from oauth_states where state_hash = $1 and user_id = $2 and expires_at > now()
         returning code_verifier`,
        [hash(state), userId],
      );
      const refused = new AppError(
        400,
        'link_failed',
        'GitHub could not be linked. Please start again from Settings.',
      );
      if (!rows.length) throw refused;
      const grant = await github.exchangeCode({
        code,
        verifier: rows[0].code_verifier,
        redirectUri,
      });
      if (!grant) throw refused;
      const { data: profile } = await github.get('/user', grant.token);
      if (!profile?.id) throw refused;

      const taken = await database.query(
        "select 1 from linked_accounts where provider = 'github' and provider_account_id = $1 and user_id <> $2",
        [String(profile.id), userId],
      );
      if (taken.rows.length) {
        throw new AppError(
          409,
          'account_taken',
          'This GitHub account is linked to another Build Proof account.',
        );
      }
      await database.transaction(async (client) => {
        await client.query(
          `insert into linked_accounts (user_id, provider, provider_account_id, login, access_token_encrypted, scopes)
           values ($1, 'github', $2, $3, $4, $5)
           on conflict (user_id, provider) do update set provider_account_id = excluded.provider_account_id,
             login = excluded.login, access_token_encrypted = excluded.access_token_encrypted,
             scopes = excluded.scopes, linked_at = now()`,
          [
            userId,
            String(profile.id),
            profile.login,
            sealToken(grant.token, env.TOKEN_ENCRYPTION_KEY, userId),
            grant.scopes,
          ],
        );
        await recordAudit(client, userId, 'linked_account', null, 'linked', { provider: 'github' });
      });
      return { login: profile.login, includesPrivate: grant.scopes.includes('repo') };
    },

    async unlink(userId) {
      const linked = await account(userId);
      if (!linked) return;
      // The stored token is removed even when GitHub cannot be reached
      const revoked =
        linked.token && available
          ? await github.revoke(linked.token).then(
              () => true,
              () => false,
            )
          : false;
      await database.transaction(async (client) => {
        await client.query(
          "delete from linked_accounts where user_id = $1 and provider = 'github'",
          [userId],
        );
        await recordAudit(client, userId, 'linked_account', null, 'unlinked', {
          provider: 'github',
          revoked,
        });
      });
      return { revoked };
    },
  };
}

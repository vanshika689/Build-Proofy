import { describe, expect, it } from 'vitest';
import { createAccountAdmin } from '../../src/integrations/accountAdmin.js';
import { createFileStorage } from '../../src/integrations/fileStorage.js';
import { serviceHeaders } from '../../src/integrations/serviceKey.js';

const secretKey = 'sb_secret_abcdefghijklmnopqrstuvwxyz012345';
const legacyKey = 'eyJhbGciOiJIUzI1NiJ9.eyJyb2xlIjoic2VydmljZV9yb2xlIn0.c2lnbmF0dXJlLXZhbHVl';

function recorder(status = 200, body = { signedURL: '/object/sign/evidence/a?token=t' }) {
  const calls = [];
  const fetch = async (url, init) => {
    calls.push({ url, method: init.method, headers: { ...init.headers } });
    return new Response(status === 204 ? null : JSON.stringify(body), { status });
  };
  return { calls, fetch };
}

const env = (key) => ({ SUPABASE_URL: 'https://project.supabase.co', SUPABASE_SERVICE_KEY: key });

describe('service key headers', () => {
  it('sends a new secret key only as apikey', () => {
    expect(serviceHeaders(secretKey)).toEqual({ apikey: secretKey });
  });

  it('keeps sending a legacy service key as apikey and bearer token', () => {
    expect(serviceHeaders(legacyKey)).toEqual({
      apikey: legacyKey,
      authorization: `Bearer ${legacyKey}`,
    });
  });

  it('file storage never sends a secret key as a bearer token', async () => {
    const { calls, fetch } = recorder();
    const storage = createFileStorage(env(secretKey), { fetch });
    await storage.upload('user/file.png', Buffer.from('x'), 'image/png');
    await storage.signedPath('user/file.png', 60);
    await storage.remove(['user/file.png']);
    await storage.download('user/file.png');
    expect(calls).toHaveLength(4);
    for (const call of calls) {
      expect(call.url.startsWith('https://project.supabase.co/storage/v1/')).toBe(true);
      expect(call.headers.apikey).toBe(secretKey);
      expect(call.headers).not.toHaveProperty('authorization');
      expect(JSON.stringify(call.headers)).not.toContain('Bearer');
    }
    expect(calls[0].headers['content-type']).toBe('image/png');
  });

  it('file storage still sends a legacy key as a bearer token', async () => {
    const { calls, fetch } = recorder();
    await createFileStorage(env(legacyKey), { fetch }).signedPath('user/file.png', 60);
    expect(calls[0].headers).toMatchObject({
      apikey: legacyKey,
      authorization: `Bearer ${legacyKey}`,
    });
  });

  it('account deletion sends a secret key only as apikey', async () => {
    const { calls, fetch } = recorder(200, {});
    await createAccountAdmin(env(secretKey), { fetch }).deleteAccount('user-1');
    expect(calls).toEqual([
      {
        url: 'https://project.supabase.co/auth/v1/admin/users/user-1',
        method: 'DELETE',
        headers: { apikey: secretKey },
      },
    ]);
  });

  it('account deletion keeps the legacy bearer form and treats a missing account as done', async () => {
    const { calls, fetch } = recorder(404, {});
    await createAccountAdmin(env(legacyKey), { fetch }).deleteAccount('user-1');
    expect(calls[0].headers).toEqual({ apikey: legacyKey, authorization: `Bearer ${legacyKey}` });
  });
});

import { importPKCS8, SignJWT } from 'jose';

// Wording shown on the lock screen. Task titles and evidence never leave the server this way
const messages = {
  verification_finished: 'A verification is finished.',
  evidence_needed: 'A task needs more evidence.',
  challenge_ready: 'There is feedback on one of your tasks.',
  appeal_resolved: 'Your appeal was reviewed.',
  deadline: 'A task has passed its deadline.',
};

export function createPushSender(env, { fetch = globalThis.fetch } = {}) {
  if (!env.FIREBASE_SERVICE_ACCOUNT) return { available: false };
  let account;
  try {
    account = JSON.parse(env.FIREBASE_SERVICE_ACCOUNT);
    if (!account.project_id || !account.client_email || !account.private_key) throw new Error();
  } catch {
    throw new Error('FIREBASE_SERVICE_ACCOUNT is not a valid service account file');
  }
  let access = { token: null, expires: 0 };

  async function accessToken() {
    if (access.expires > Date.now() + 60_000) return access.token;
    const audience = 'https://oauth2.googleapis.com/token';
    const assertion = await new SignJWT({
      scope: 'https://www.googleapis.com/auth/firebase.messaging',
    })
      .setProtectedHeader({ alg: 'RS256' })
      .setIssuer(account.client_email)
      .setAudience(audience)
      .setIssuedAt()
      .setExpirationTime('1h')
      .sign(await importPKCS8(account.private_key, 'RS256'));
    const response = await fetch(audience, {
      method: 'POST',
      body: new URLSearchParams({
        grant_type: 'urn:ietf:params:oauth:grant-type:jwt-bearer',
        assertion,
      }),
      signal: AbortSignal.timeout(10_000),
    });
    if (!response.ok) throw new Error(`push sign-in answered ${response.status}`);
    const body = await response.json();
    access = { token: body.access_token, expires: Date.now() + body.expires_in * 1000 };
    return access.token;
  }

  return {
    available: true,
    async send(token, notification) {
      const response = await fetch(
        `https://fcm.googleapis.com/v1/projects/${account.project_id}/messages:send`,
        {
          method: 'POST',
          headers: {
            authorization: `Bearer ${await accessToken()}`,
            'content-type': 'application/json',
          },
          body: JSON.stringify({
            message: {
              token,
              notification: { title: 'Build Proof', body: messages[notification.kind] },
              data: { taskId: notification.task_id ?? '', kind: notification.kind },
              android: { priority: 'high', notification: { channel_id: 'updates' } },
            },
          }),
          signal: AbortSignal.timeout(10_000),
        },
      );
      if (response.ok) return 'sent';
      const text = await response.text();
      if (response.status === 404 || text.includes('UNREGISTERED')) return 'unregistered';
      throw new Error(`push service answered ${response.status}`);
    },
  };
}

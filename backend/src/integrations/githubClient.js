import { ServiceUnavailable } from '../utils/errors.js';

const namePattern = '[A-Za-z0-9](?:[A-Za-z0-9-]{0,38})';
const repositoryPattern = '(?!\\.{1,2}(?:/|$))[A-Za-z0-9._-]{1,100}';
const commitAddress = new RegExp(
  `^https://(?:www\\.)?github\\.com/(${namePattern})/(${repositoryPattern})/(?:pull/\\d+/)?commits?/([0-9a-f]{7,40})/?$`,
  'i',
);
const repositoryAddress = new RegExp(
  `^https://(?:www\\.)?github\\.com/(${namePattern})/(${repositoryPattern}?)(?:\\.git)?/?$`,
  'i',
);

const withoutExtras = (address) => address.trim().split(/[?#]/)[0];

export function parseCommitAddress(address) {
  const match = commitAddress.exec(withoutExtras(address));
  return match && { owner: match[1], repository: match[2], sha: match[3].toLowerCase() };
}

export function parseRepositoryAddress(address) {
  const match = repositoryAddress.exec(withoutExtras(address));
  return match && { owner: match[1], repository: match[2] };
}

export function createGithubClient(env, { fetch = globalThis.fetch } = {}) {
  async function get(path, token) {
    let response;
    try {
      response = await fetch(`https://api.github.com${path}`, {
        headers: {
          accept: 'application/vnd.github+json',
          'x-github-api-version': '2022-11-28',
          'user-agent': 'BuildProof',
          ...(token ? { authorization: `Bearer ${token}` } : {}),
        },
        redirect: 'follow',
        signal: AbortSignal.timeout(15_000),
      });
    } catch (error) {
      throw new ServiceUnavailable('provider_unavailable', 'GitHub did not answer', {
        cause: error,
      });
    }
    const limited =
      response.status === 429 ||
      (response.status === 403 &&
        (response.headers.get('x-ratelimit-remaining') === '0' ||
          response.headers.has('retry-after')));
    if (limited) {
      const reset = Number(response.headers.get('x-ratelimit-reset')) * 1000;
      const wait = Number(response.headers.get('retry-after')) * 1000;
      throw new ServiceUnavailable('provider_unavailable', 'GitHub request limit reached', {
        retryAt: new Date(wait ? Date.now() + wait : reset || Date.now() + 15 * 60_000),
      });
    }
    if (response.status >= 500) {
      throw new ServiceUnavailable('provider_unavailable', `GitHub answered ${response.status}`);
    }
    if (!response.ok) return { status: response.status, data: null };
    return {
      status: response.status,
      data: await response.json(),
      more: /rel="next"/.test(response.headers.get('link') ?? ''),
    };
  }

  const basic = Buffer.from(`${env.GITHUB_CLIENT_ID}:${env.GITHUB_CLIENT_SECRET}`).toString(
    'base64',
  );

  return {
    get,

    async exchangeCode({ code, verifier, redirectUri }) {
      const response = await fetch('https://github.com/login/oauth/access_token', {
        method: 'POST',
        headers: { accept: 'application/json', 'content-type': 'application/json' },
        body: JSON.stringify({
          client_id: env.GITHUB_CLIENT_ID,
          client_secret: env.GITHUB_CLIENT_SECRET,
          code,
          code_verifier: verifier,
          redirect_uri: redirectUri,
        }),
        signal: AbortSignal.timeout(15_000),
      });
      const body = await response.json().catch(() => ({}));
      if (!response.ok || !body.access_token) return null;
      return {
        token: body.access_token,
        scopes: String(body.scope ?? '')
          .split(/[ ,]+/)
          .filter(Boolean),
      };
    },

    // Removes the whole permission, not only this token
    async revoke(token) {
      const response = await fetch(
        `https://api.github.com/applications/${env.GITHUB_CLIENT_ID}/grant`,
        {
          method: 'DELETE',
          headers: {
            accept: 'application/vnd.github+json',
            authorization: `Basic ${basic}`,
            'content-type': 'application/json',
            'user-agent': 'BuildProof',
          },
          body: JSON.stringify({ access_token: token }),
          signal: AbortSignal.timeout(15_000),
        },
      );
      if (!response.ok && response.status !== 404 && response.status !== 422) {
        throw new Error(`GitHub revocation answered ${response.status}`);
      }
    },
  };
}

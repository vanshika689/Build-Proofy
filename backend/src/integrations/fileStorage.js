import { notConfigured, ServiceUnavailable } from '../utils/errors.js';
import { serviceHeaders } from './serviceKey.js';

const bucket = 'evidence';

export function createFileStorage(env, { fetch = globalThis.fetch } = {}) {
  const base = env.SUPABASE_URL && `${env.SUPABASE_URL.replace(/\/$/, '')}/storage/v1`;

  async function call(method, path, { body, headers, timeout = 30_000 } = {}) {
    if (!base) throw notConfigured('File storage');
    let response;
    try {
      response = await fetch(`${base}${path}`, {
        method,
        body,
        headers: { ...serviceHeaders(env.SUPABASE_SERVICE_KEY), ...headers },
        signal: AbortSignal.timeout(timeout),
      });
    } catch (error) {
      throw new ServiceUnavailable('provider_unavailable', 'file storage did not answer', {
        cause: error,
      });
    }
    return response;
  }

  const unavailable = (response) =>
    new ServiceUnavailable('provider_unavailable', `file storage answered ${response.status}`);

  return {
    async upload(path, content, contentType) {
      const response = await call('POST', `/object/${bucket}/${path}`, {
        body: content,
        headers: { 'content-type': contentType, 'x-upsert': 'true' },
        timeout: 60_000,
      });
      if (!response.ok) throw unavailable(response);
    },

    // Returns null when the file no longer exists
    async download(path) {
      const response = await call('GET', `/object/${bucket}/${path}`, { timeout: 60_000 });
      if (response.ok) return Buffer.from(await response.arrayBuffer());
      const missing = response.status === 404 || (await response.text()).includes('not_found');
      if (missing) return null;
      throw unavailable(response);
    },

    async remove(paths) {
      if (!paths.length) return;
      const response = await call('DELETE', `/object/${bucket}`, {
        body: JSON.stringify({ prefixes: paths }),
        headers: { 'content-type': 'application/json' },
      });
      if (!response.ok) throw unavailable(response);
    },

    // Path below the storage address; the app adds the address it already knows
    async signedPath(path, seconds) {
      const response = await call('POST', `/object/sign/${bucket}/${path}`, {
        body: JSON.stringify({ expiresIn: seconds }),
        headers: { 'content-type': 'application/json' },
      });
      if (!response.ok) throw unavailable(response);
      const { signedURL } = await response.json();
      return `/storage/v1${signedURL}`;
    },
  };
}

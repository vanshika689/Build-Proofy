import { notConfigured } from '../utils/errors.js';
import { serviceHeaders } from './serviceKey.js';

// Account administration through the hosted sign-in service
export function createAccountAdmin(env, { fetch = globalThis.fetch } = {}) {
  return {
    async deleteAccount(userId) {
      if (!env.SUPABASE_URL) throw notConfigured('Account deletion');
      const response = await fetch(
        `${env.SUPABASE_URL.replace(/\/$/, '')}/auth/v1/admin/users/${userId}`,
        {
          method: 'DELETE',
          headers: serviceHeaders(env.SUPABASE_SERVICE_KEY),
          signal: AbortSignal.timeout(15_000),
        },
      );
      // Already deleted counts as done, so the request can be repeated
      if (!response.ok && response.status !== 404) {
        throw new Error(`account deletion answered ${response.status}`);
      }
    },
  };
}

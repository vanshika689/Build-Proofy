import { createRemoteJWKSet, errors, jwtVerify } from 'jose';
import { AppError } from '../utils/errors.js';

const rejected = () =>
  new AppError(401, 'session_invalid', 'Your session is no longer valid. Please sign in again.');
const unavailable = () =>
  new AppError(503, 'auth_unavailable', 'Sign-in cannot be checked right now. Please try again.');

export function createTokenVerifier(env, { keys } = {}) {
  if (!env.SUPABASE_URL) return async () => Promise.reject(unavailable());
  const issuer = `${env.SUPABASE_URL.replace(/\/$/, '')}/auth/v1`;
  const keySet =
    keys ??
    createRemoteJWKSet(new URL(`${issuer}/.well-known/jwks.json`), { timeoutDuration: 8000 });

  return async (token) => {
    try {
      const { payload } = await jwtVerify(token, keySet, {
        issuer,
        audience: 'authenticated',
        algorithms: ['ES256', 'RS256'],
        requiredClaims: ['sub', 'exp'],
        clockTolerance: 10,
      });
      if (payload.role !== 'authenticated' || payload.is_anonymous === true) throw rejected();
      return payload;
    } catch (error) {
      if (error instanceof AppError) throw error;
      // Only a definite refusal signs the user out; a failed key download does not
      const definite =
        error instanceof errors.JWTExpired ||
        error instanceof errors.JWTInvalid ||
        error instanceof errors.JWTClaimValidationFailed ||
        error instanceof errors.JWSInvalid ||
        error instanceof errors.JWSSignatureVerificationFailed ||
        error instanceof errors.JWKSNoMatchingKey ||
        error instanceof errors.JOSEAlgNotAllowed ||
        error instanceof errors.JOSENotSupported;
      throw definite ? rejected() : unavailable();
    }
  };
}

export function authenticate({ verifyToken, database }) {
  return async (req, res, next) => {
    const match = /^Bearer ([\w-]+\.[\w-]+\.[\w-]+)$/.exec(req.get('authorization') ?? '');
    if (!match) throw new AppError(401, 'session_missing', 'Please sign in.');
    const claims = await verifyToken(match[1]);
    const { rows } = await database.query('select 1 from profiles where id = $1', [claims.sub]);
    if (!rows.length) throw new AppError(401, 'account_missing', 'This account no longer exists.');
    req.userId = claims.sub;
    req.claims = claims;
    next();
  };
}

// Sensitive actions need a password entered within the last minutes
export function requireRecentSignIn(minutes = 10) {
  return (req, res, next) => {
    const times = (Array.isArray(req.claims.amr) ? req.claims.amr : [])
      .filter((entry) => ['password', 'otp', 'recovery'].includes(entry?.method))
      .map((entry) => Number(entry.timestamp) || 0);
    if (Math.max(0, ...times) * 1000 < Date.now() - minutes * 60_000) {
      throw new AppError(403, 'sign_in_again', 'Enter your password again to continue.');
    }
    next();
  };
}

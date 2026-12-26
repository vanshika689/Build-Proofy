import { ipKeyGenerator, rateLimit } from 'express-rate-limit';
import { AppError } from '../utils/errors.js';

export function createRateLimiter(limit, { perUser = false } = {}) {
  return rateLimit({
    windowMs: 60_000,
    limit,
    standardHeaders: 'draft-8',
    legacyHeaders: false,
    keyGenerator: (req) => (perUser && req.userId ? req.userId : ipKeyGenerator(req.ip)),
    handler: (req, res, next) =>
      next(
        new AppError(429, 'rate_limited', 'Too many requests. Please wait a minute and try again.'),
      ),
  });
}

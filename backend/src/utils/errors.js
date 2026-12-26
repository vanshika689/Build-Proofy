// Errors whose message is safe to show to users
export class AppError extends Error {
  constructor(status, code, message, details) {
    super(message);
    this.name = 'AppError';
    this.status = status;
    this.code = code;
    this.details = details;
  }
}

export const notFoundError = (what = 'This item') =>
  new AppError(404, 'not_found', `${what} does not exist.`);

export const notConfigured = (what) =>
  new AppError(503, 'not_configured', `${what} is not available on this server yet.`);

// A hosted service could not do the work. This never says anything about the user's task
export class ServiceUnavailable extends Error {
  constructor(reason, message, { retryAt, cause } = {}) {
    super(message, { cause });
    this.name = 'ServiceUnavailable';
    this.reason = reason;
    this.retryAt = retryAt;
  }
}

export function nextUtcDay(now = new Date()) {
  return new Date(Date.UTC(now.getUTCFullYear(), now.getUTCMonth(), now.getUTCDate() + 1));
}

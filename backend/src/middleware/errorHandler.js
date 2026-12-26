import { AppError, ServiceUnavailable } from '../utils/errors.js';

export function notFound(req, res, next) {
  next(new AppError(404, 'not_found', 'This resource does not exist.'));
}

const invalidRequest = new AppError(400, 'invalid_request', 'The request could not be read.');
const requestErrors = {
  'entity.parse.failed': new AppError(400, 'invalid_json', 'The request body is not valid JSON.'),
  'entity.too.large': new AppError(413, 'body_too_large', 'The request body is too large.'),
};
const statusErrors = {
  413: requestErrors['entity.too.large'],
  415: new AppError(
    415,
    'unsupported_media_type',
    'The request body uses an unsupported format or encoding.',
  ),
};

function toAppError(error) {
  if (error instanceof AppError) return error;
  if (error instanceof ServiceUnavailable) {
    const quota = error.reason === 'quota';
    return new AppError(
      503,
      quota ? 'quota_reached' : 'provider_unavailable',
      quota
        ? 'The free daily allowance of this service is used up. Nothing was lost; please try again later.'
        : 'A service this needs is not answering right now. Nothing was lost; please try again soon.',
      error.retryAt ? { retryAt: error.retryAt.toISOString() } : undefined,
    );
  }
  // Only errors marked as safe describe the request; a service error can carry a status too
  const status = error?.status;
  const aboutRequest = error?.expose === true || error instanceof URIError;
  if (!aboutRequest || !(status >= 400 && status < 500)) return undefined;
  return requestErrors[error.type] ?? statusErrors[status] ?? invalidRequest;
}

// Unknown errors are logged in full and returned without internal details
export function errorHandler(error, req, res, next) {
  if (res.headersSent) return next(error);
  const known = toAppError(error);
  if (!known) req.log.error({ err: error }, 'unhandled request error');
  const { status, code, message, details } =
    known ?? new AppError(500, 'internal_error', 'Something went wrong. Please try again.');
  res.status(status).json({ error: { code, message, details, requestId: req.id } });
}

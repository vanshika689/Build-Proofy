import pino from 'pino';
import { redactLine } from './redact.js';

export function createLogger({ level = 'info', stream } = {}) {
  // Credentials are removed before anything is written
  const options = { level, hooks: { streamWrite: redactLine } };
  return stream ? pino(options, stream) : pino(options);
}

import 'dotenv/config';
import { loadEnv } from './config/env.js';
import { createLogger } from './config/logger.js';
import { redactText } from './config/redact.js';
import { createDatabase } from './db/database.js';
import { startServer, stopOnSignals } from './start.js';

try {
  const env = loadEnv();
  const logger = createLogger({ level: env.LOG_LEVEL });
  const database = createDatabase(env, logger);
  const { stop } = await startServer({ env, logger, database });
  stopOnSignals(stop, logger);
} catch (error) {
  console.error(redactText(error.message));
  process.exit(1);
}

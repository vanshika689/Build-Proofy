import { randomBytes } from 'node:crypto';
import { once } from 'node:events';
import { rmSync } from 'node:fs';
import { mkdir, readdir, readFile, rm, writeFile } from 'node:fs/promises';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { PGLiteSocketServer } from '@electric-sql/pglite-socket';
import dotenv from 'dotenv';
import { createLocalPlatform, localServiceKey } from '../dev/localPlatform.js';
import { checkPortsFree, claimDirectory } from '../dev/singleInstance.js';
import { loadEnv } from '../src/config/env.js';
import { createLogger } from '../src/config/logger.js';
import { redactText } from '../src/config/redact.js';
import { createDatabase } from '../src/db/database.js';
import { startServer, stopOnSignals } from '../src/start.js';
import { createEmbeddedDatabase } from '../tests/helpers/embeddedDatabase.js';

process.on('uncaughtException', (error) => {
  console.error(redactText(error.message));
  process.exit(1);
});

// Complete local environment. Data stays in backend/.local until --reset is used.
// --no-db simulates a database outage
const directory = fileURLToPath(new URL('../.local/', import.meta.url));
const withDatabase = !process.argv.includes('--no-db');
const databasePort = 54329;
const platformPort = 54321;

// Optional provider credentials for local tests with real services
const providers = dotenv.config({ path: path.join(directory, '../.env.local'), quiet: true });

// A second copy must not touch the files of a running one, not even for --reset
await checkPortsFree([Number(process.env.PORT ?? 8080), platformPort, databasePort]);
await mkdir(directory, { recursive: true });
const lockFile = path.join(directory, 'running.pid');
const release = await claimDirectory(lockFile);
process.on('exit', () => rmSync(lockFile, { force: true }));
if (process.argv.includes('--reset')) {
  for (const entry of await readdir(directory)) {
    if (entry !== 'running.pid')
      await rm(path.join(directory, entry), { recursive: true, force: true });
  }
}

async function encryptionKey() {
  const file = path.join(directory, 'encryption-key');
  try {
    return await readFile(file, 'utf8');
  } catch {
    const key = randomBytes(32).toString('base64');
    await writeFile(file, key);
    return key;
  }
}

let embedded;
let socket;
if (withDatabase) {
  try {
    embedded = await createEmbeddedDatabase(path.join(directory, 'database'));
  } catch (error) {
    await release();
    console.error(
      [
        `The local database could not be opened: ${redactText(error.message)}`,
        'Nothing was deleted. It was most likely closed abruptly, for example when the process was',
        'ended instead of stopped with Ctrl+C. Copy backend/.local to a safe place before any repair;',
        'docs/SETUP.md describes the next steps.',
      ].join('\n'),
    );
    process.exit(1);
  }
  socket = new PGLiteSocketServer({ db: embedded, host: '127.0.0.1', port: databasePort });
  await socket.start();
}

const env = loadEnv({
  TOKEN_ENCRYPTION_KEY: await encryptionKey(),
  ...providers.parsed,
  NODE_ENV: 'development',
  PORT: process.env.PORT ?? '8080',
  DATABASE_URL: `postgresql://postgres:postgres@127.0.0.1:${databasePort}/postgres`,
  DATABASE_SSL: 'disable',
  DATABASE_POOL_MAX: '1',
  SUPABASE_URL: `http://127.0.0.1:${platformPort}`,
  SUPABASE_SERVICE_KEY: localServiceKey,
});
const logger = createLogger({ level: env.LOG_LEVEL });
const database = createDatabase(env, logger);

let platform;
if (withDatabase) {
  const app = await createLocalPlatform({
    database,
    directory,
    baseUrl: () => env.SUPABASE_URL,
    onEmail: ({ email, kind, code }) =>
      console.log(
        `\n  Email to ${email}: your ${kind === 'recovery' ? 'password reset' : 'confirmation'} code is ${code}\n`,
      ),
  });
  platform = app.listen(platformPort, '0.0.0.0');
  await once(platform, 'listening');
}

const { stop } = await startServer({ env, logger, database });
logger.info(withDatabase ? 'local environment ready' : 'running without a database');
logger.info(
  {
    analysis: env.INFERENCE_PROVIDER,
    browser: env.BROWSER_PROVIDER,
    github: Boolean(env.GITHUB_CLIENT_ID),
    push: Boolean(env.FIREBASE_SERVICE_ACCOUNT),
  },
  'optional services',
);

async function shutDown() {
  platform?.close();
  platform?.closeAllConnections();
  await stop();
  await socket?.stop();
  // Closing writes a checkpoint, so the next start needs no recovery
  await embedded?.close();
  await release();
}
stopOnSignals(shutDown, logger);
// Closing the console window on Windows sends SIGHUP and leaves a few seconds to finish
process.once('SIGHUP', () => shutDown().finally(() => process.exit(0)));

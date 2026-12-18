import 'dotenv/config';
import pg from 'pg';
import { loadEnv } from '../src/config/env.js';
import { redactText } from '../src/config/redact.js';
import { connectionOptions } from '../src/db/database.js';
import { applyMigrations, pendingMigrations, readMigrations } from '../src/db/migrations.js';

// Lists pending migrations; add --apply to run them
let client;
try {
  const env = loadEnv();
  client = new pg.Client({ ...connectionOptions(env), connectionTimeoutMillis: 10_000 });
  await client.connect();
  const connection = {
    query: (text, params) => client.query(text, params),
    exec: (text) => client.query(text),
  };
  await client.query("select pg_advisory_lock(hashtext('build_proof_migrations'))");

  const migrations = await readMigrations();
  const pending = await pendingMigrations(connection, migrations);
  console.log(`Database host: ${new URL(env.DATABASE_URL).hostname}`);
  if (pending.length === 0) {
    console.log('No pending migrations.');
  } else if (process.argv.includes('--apply')) {
    const applied = await applyMigrations(connection, migrations);
    for (const { version, name } of applied) console.log(`Applied ${version}_${name}`);
  } else {
    for (const { version, name } of pending) console.log(`Pending ${version}_${name}`);
    console.log('Run "npm run migrate -- --apply" to apply them.');
  }
} catch (error) {
  console.error(redactText(error.message));
  process.exitCode = 1;
} finally {
  await client?.end();
}

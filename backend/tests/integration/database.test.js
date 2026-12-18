import { execFile } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { promisify } from 'node:util';
import { PGlite } from '@electric-sql/pglite';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { loadEnv } from '../../src/config/env.js';
import { createDatabase } from '../../src/db/database.js';
import { readMigrations } from '../../src/db/migrations.js';
import { createHostedSchemas } from '../helpers/embeddedDatabase.js';
import { startDatabaseServer } from '../helpers/testDatabaseServer.js';

let embedded;
let server;
let settings;

beforeEach(async () => {
  embedded = new PGlite();
  server = await startDatabaseServer(embedded);
  settings = { DATABASE_URL: server.url, DATABASE_SSL: 'disable', DATABASE_POOL_MAX: '1' };
});
afterEach(async () => {
  await server.stop();
  await embedded.close();
});

describe('database transactions', () => {
  let database;
  const values = async () =>
    (await database.query('select value from items order by value')).rows.map((row) => row.value);

  beforeEach(async () => {
    database = createDatabase(loadEnv(settings), { warn() {} });
    await database.query(
      'create table items (value int primary key deferrable initially deferred)',
    );
  });
  afterEach(() => database.close());

  it('commit on success and return the result', async () => {
    const result = await database.transaction(async (client) => {
      await client.query('insert into items values (1)');
      return 'saved';
    });
    expect(result).toBe('saved');
    expect(await values()).toEqual([1]);
  });

  it.each([
    ['an application error', async () => Promise.reject(new Error('stopped'))],
    ['a failing query', (client) => client.query('select missing_column')],
    ['a failing commit', (client) => client.query('insert into items values (2)')],
  ])('roll back %s and keep the connection usable', async (name, fail) => {
    const work = database.transaction(async (client) => {
      await client.query('insert into items values (2)');
      await fail(client);
    });
    await expect(work).rejects.toThrow();
    expect(await values()).toEqual([]);
    expect(server.connections()).toBe(1);
  });

  it('keep the connection after a refused single statement', async () => {
    await expect(database.query('select missing_column')).rejects.toThrow();
    expect(await values()).toEqual([]);
    expect(server.connections()).toBe(1);
  });

  it('survive a connection lost between two queries', async () => {
    const work = database.transaction(async (client) => {
      await client.query('insert into items values (3)');
      server.cutConnections();
      await new Promise((resolve) => setTimeout(resolve, 100));
      await client.query('insert into items values (4)');
    });
    await expect(work).rejects.toThrow();
    // The embedded server needs a moment to release its only connection
    await vi.waitFor(async () => expect(await values()).toEqual([]), { timeout: 5000 });
    expect(server.connections()).toBeGreaterThan(1);
  });
});

describe('migration command', () => {
  const script = fileURLToPath(new URL('../../scripts/migrate.js', import.meta.url));
  const run = async (...args) => {
    const env = { ...process.env, ...settings, NODE_ENV: 'development' };
    return (await promisify(execFile)(process.execPath, [script, ...args], { env })).stdout;
  };

  it('lists, applies once and then has nothing to do', async () => {
    await createHostedSchemas(embedded);
    const { length } = await readMigrations();
    expect((await run()).match(/^Pending /gm)).toHaveLength(length);
    expect((await run('--apply')).match(/^Applied /gm)).toHaveLength(length);
    expect(await run('--apply')).toContain('No pending migrations');
  });
});

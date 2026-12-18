import { PGlite } from '@electric-sql/pglite';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { applyMigrations, pendingMigrations, readMigrations } from '../../src/db/migrations.js';

let db;
beforeEach(() => {
  db = new PGlite();
});
afterEach(() => db.close());

const first = { version: '20260101000000', name: 'first', sql: 'create table one (id int);' };
const broken = {
  version: '20260102000000',
  name: 'broken',
  sql: 'create table two (id int); select missing_column;',
};

describe('migration runner', () => {
  it('reads project migrations in order', async () => {
    const versions = (await readMigrations()).map((migration) => migration.version);
    expect(versions.length).toBeGreaterThan(0);
    expect(versions).toEqual([...versions].sort());
  });

  it('applies each migration once', async () => {
    expect(await pendingMigrations(db, [first])).toEqual([first]);
    expect(await applyMigrations(db, [first])).toEqual([first]);
    expect(await applyMigrations(db, [first])).toEqual([]);
  });

  it('rolls back a failing migration and keeps earlier ones', async () => {
    await expect(applyMigrations(db, [first, broken])).rejects.toThrow(/broken failed/);
    const { rows } = await db.query(
      "select to_regclass('one')::text as one, to_regclass('two')::text as two",
    );
    expect(rows[0]).toEqual({ one: 'one', two: null });
    expect(await pendingMigrations(db, [first, broken])).toEqual([broken]);
  });
});

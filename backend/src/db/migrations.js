import { readdir, readFile } from 'node:fs/promises';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

export const migrationsDirectory = fileURLToPath(
  new URL('../../../supabase/migrations/', import.meta.url),
);

export async function readMigrations(directory = migrationsDirectory) {
  const files = (await readdir(directory)).filter((file) => file.endsWith('.sql')).sort();
  return Promise.all(
    files.map(async (file) => {
      const match = /^(\d{14})_([a-z0-9_]+)\.sql$/.exec(file);
      if (!match) throw new Error(`Invalid migration file name: ${file}`);
      return {
        version: match[1],
        name: match[2],
        sql: await readFile(path.join(directory, file), 'utf8'),
      };
    }),
  );
}

// Uses the same history table as the Supabase command line tool
export async function pendingMigrations(connection, migrations) {
  const { rows: found } = await connection.query(
    "select to_regclass('supabase_migrations.schema_migrations') is not null as present",
  );
  if (!found[0].present) return migrations;
  const { rows } = await connection.query(
    'select version from supabase_migrations.schema_migrations',
  );
  const applied = new Set(rows.map((row) => row.version));
  return migrations.filter((migration) => !applied.has(migration.version));
}

export async function applyMigrations(connection, migrations) {
  await connection.exec(`
    create schema if not exists supabase_migrations;
    create table if not exists supabase_migrations.schema_migrations (
      version text primary key, statements text[], name text
    );
  `);
  const pending = await pendingMigrations(connection, migrations);
  for (const migration of pending) {
    // Each migration is applied completely or not at all
    await connection.exec('begin');
    try {
      await connection.exec(migration.sql);
      await connection.query(
        'insert into supabase_migrations.schema_migrations (version, name, statements) values ($1, $2, $3)',
        [migration.version, migration.name, [migration.sql]],
      );
      await connection.exec('commit');
    } catch (error) {
      await connection.exec('rollback');
      throw new Error(`Migration ${migration.version}_${migration.name} failed: ${error.message}`, {
        cause: error,
      });
    }
  }
  return pending;
}

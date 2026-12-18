import { afterAll, beforeAll, describe, expect, it } from 'vitest';
import { createEmbeddedDatabase } from '../helpers/embeddedDatabase.js';
import {
  asUser,
  confirmCriteria,
  createCriteria,
  createTask,
  createUser,
  recordAttempt,
} from '../helpers/fixtures.js';

let db;
let owner;
let stranger;

// Put at least one row owned by the first user in every table
beforeAll(async () => {
  db = await createEmbeddedDatabase();
  owner = await createUser(db, 'Owner');
  stranger = await createUser(db, 'Stranger');
  const task = await createTask(db, owner);
  const criteria = await createCriteria(db, task);
  await confirmCriteria(db, task, criteria.versionId);
  const attemptId = await recordAttempt(db, task, criteria, {
    outcome: 'rejected',
    verdicts: ['failed', 'failed'],
  });

  const insert = async (text, params) => (await db.query(`${text} returning *`, params)).rows[0];
  const hash = 'a'.repeat(64);
  const evidence = await insert(
    "insert into evidence (task_id, user_id, type, text_content, content_hash) values ($1, $2, 'text', 'proof', $3)",
    [task.id, owner, hash],
  );
  const job = (await db.query('select id from verification_jobs')).rows[0];
  const challenge = await insert(
    `insert into challenges (task_id, user_id, attempt_id, kind, style, feedback, prompt)
     values ($1, $2, $3, 'identify_gaps', 'supportive', 'Almost', 'What is missing?')`,
    [task.id, owner, attemptId],
  );
  const tag = await insert("insert into tags (user_id, name) values ($1, 'work')", [owner]);
  await insert("insert into categories (user_id, name) values ($1, 'Study')", [owner]);
  await insert('insert into task_tags (task_id, tag_id, user_id) values ($1, $2, $3)', [
    task.id,
    tag.id,
    owner,
  ]);
  await insert(
    "insert into evidence_hashes (evidence_id, user_id, algorithm, value) values ($1, $2, 'sha256', $3)",
    [evidence.id, owner, hash],
  );
  await insert(
    'insert into verification_job_evidence (job_id, evidence_id, task_id, user_id) values ($1, $2, $3, $4)',
    [job.id, evidence.id, task.id, owner],
  );
  await insert(
    "insert into challenge_responses (challenge_id, user_id, response, accepted) values ($1, $2, 'ok', true)",
    [challenge.id, owner],
  );
  await insert(
    "insert into appeals (task_id, user_id, attempt_id, reason) values ($1, $2, $3, 'recheck')",
    [task.id, owner, attemptId],
  );
  await insert(
    `insert into linked_accounts (user_id, provider, provider_account_id, login, access_token_encrypted)
     values ($1, 'github', '42', 'owner', 'sealed-token')`,
    [owner],
  );
  await insert("insert into notifications (user_id, kind, title) values ($1, 'deadline', 'Due')", [
    owner,
  ]);
  await insert("insert into audit_logs (user_id, entity_type, action) values ($1, 'task', 'new')", [
    owner,
  ]);
  await insert(
    `insert into client_operations (user_id, operation_id, request_hash, response_status)
     values ($1, gen_random_uuid(), $2, 200)`,
    [owner, hash],
  );
  await insert(
    "insert into consent_records (user_id, action, policy_version) values ($1, 'granted', '1')",
    [owner],
  );
  await insert("insert into device_tokens (user_id, token) values ($1, 'device')", [owner]);
  await insert(
    `insert into sync_tombstones (user_id, entity_type, entity_id, change_seq)
     values ($1, 'tags', gen_random_uuid(), 1)`,
    [owner],
  );
  await db.query("select reserve_usage($1, 'verification', 1, 5)", [owner]);
  await db.query("select reserve_usage(null, 'units', 1, 5)");
  await db.query(
    "insert into storage.objects (bucket_id, name) values ('evidence', $1), ('evidence', $2)",
    [`${owner}/${task.id}/a.png`, `${stranger}/x/b.png`],
  );
});
afterAll(() => db.close());

// Used by the server only, so not even the owner can read them
const serverTables = ['file_cleanup', 'oauth_states'];

async function publicTables() {
  const { rows } = await db.query(
    "select tablename, rowsecurity from pg_tables where schemaname = 'public' order by 1",
  );
  return rows;
}

describe('row access', () => {
  it('protects every table with row-level security', async () => {
    const tables = await publicTables();
    expect(tables).toHaveLength(28);
    expect(tables.filter((table) => !table.rowsecurity)).toEqual([]);
  });

  it('shows rows to their owner and never to another user, in every table', async () => {
    for (const { tablename } of await publicTables()) {
      if (serverTables.includes(tablename)) continue;
      const column = tablename === 'profiles' ? 'id' : 'user_id';
      const query = `select ${column} as owner_id from ${tablename}`;
      const own = (await asUser(db, owner, query)).rows;
      const other = (await asUser(db, stranger, query)).rows;
      expect(own.length, `${tablename} has rows`).toBeGreaterThan(0);
      expect(
        own.every((row) => row.owner_id === owner),
        tablename,
      ).toBe(true);
      expect(
        other.every((row) => row.owner_id === stranger),
        tablename,
      ).toBe(true);
    }
  });

  it('keeps server tables closed to signed-in users', async () => {
    for (const table of serverTables) {
      await expect(asUser(db, owner, `select * from ${table}`)).rejects.toThrow(
        /permission denied/,
      );
    }
  });

  it('denies anonymous visitors every table', async () => {
    for (const { tablename } of await publicTables()) {
      const read = asUser(db, null, `select 1 from ${tablename}`, [], 'anon');
      await expect(read, tablename).rejects.toThrow(/permission denied/);
    }
  });

  it('hides stored provider tokens even from their owner', async () => {
    const read = asUser(db, owner, 'select access_token_encrypted from linked_accounts');
    await expect(read).rejects.toThrow(/permission denied/);
  });
});

describe('client writes', () => {
  it.each([
    ['create a task', "insert into tasks (user_id, title) values ($1, 'x')"],
    ['complete a task', "update tasks set status = 'completed' where user_id = $1"],
    ['raise progress', 'update tasks set verified_progress = 100 where user_id = $1'],
    ['delete a task', 'delete from tasks where user_id = $1'],
    [
      'change a verdict',
      "update criterion_verification_results set verdict = 'passed' where user_id = $1",
    ],
    ['grant consent', 'update profiles set analysis_consent_at = now() where id = $1'],
    [
      'forge a consent record',
      "insert into consent_records (user_id, action, policy_version) values ($1, 'granted', '1')",
    ],
    ['erase consent history', 'delete from consent_records where user_id = $1'],
    ['reset usage', 'update usage_counters set used = 0 where user_id = $1'],
    ['change quotas', "select settle_usage($1, 'verification', current_date, 1, 0)"],
  ])('cannot %s directly', async (name, statement) => {
    await expect(asUser(db, owner, statement, [owner])).rejects.toThrow(/permission denied/);
  });

  it('can edit their own profile and preferences only', async () => {
    const rename = "update profiles set display_name = 'New' where id = $1 returning id";
    expect((await asUser(db, owner, rename, [owner])).rows).toHaveLength(1);
    expect((await asUser(db, stranger, rename, [owner])).rows).toHaveLength(0);

    const theme = "update user_preferences set theme_mode = 'dark' returning user_id";
    expect((await asUser(db, stranger, theme)).rows).toEqual([{ user_id: stranger }]);
  });
});

describe('objects added by later migrations', () => {
  it('are closed to visitors and users until access is granted', async () => {
    await db.exec(`
      create function later_function() returns int language sql as 'select 1';
      create table later_table (id bigint generated always as identity, name text);
    `);
    for (const role of ['anon', 'authenticated']) {
      for (const statement of ['select later_function()', 'select * from later_table']) {
        await expect(asUser(db, owner, statement, [], role), statement).rejects.toThrow(
          /permission denied/,
        );
      }
    }
    const { rows } = await asUser(db, null, 'select later_function() as value', [], 'service_role');
    expect(rows).toEqual([{ value: 1 }]);
    await db.exec('drop function later_function(); drop table later_table;');
  });

  it('leave no function or sequence open to clients', async () => {
    const { rows } = await db.query(`
      select role, p.oid::regprocedure::text as name
      from unnest(array['anon', 'authenticated']) as role, pg_proc p
      where p.pronamespace = 'public'::regnamespace and has_function_privilege(role, p.oid, 'execute')
      union all
      select role, c.relname
      from unnest(array['anon', 'authenticated']) as role, pg_class c
      where c.relnamespace = 'public'::regnamespace and c.relkind = 'S'
        and has_sequence_privilege(role, c.oid, 'usage, select, update')
    `);
    expect(rows).toEqual([]);
  });
});

describe('evidence files', () => {
  it('uses a private bucket', async () => {
    const { rows } = await db.query("select public from storage.buckets where id = 'evidence'");
    expect(rows).toEqual([{ public: false }]);
  });

  it('only lists files in the folder of the signed-in user', async () => {
    const { rows } = await asUser(db, stranger, 'select name from storage.objects');
    expect(rows.map((row) => row.name)).toEqual([`${stranger}/x/b.png`]);
  });

  it('does not accept direct uploads', async () => {
    const upload = asUser(
      db,
      owner,
      "insert into storage.objects (bucket_id, name) values ('evidence', $1)",
      [`${owner}/fake.png`],
    );
    await expect(upload).rejects.toThrow(/row-level security/);
  });
});

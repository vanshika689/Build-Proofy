import { randomUUID } from 'node:crypto';
import request from 'supertest';
import { afterAll, beforeAll, describe, expect, it } from 'vitest';
import { createTestApp } from '../helpers/testApp.js';

let api;
let asha;
let ben;

beforeAll(async () => {
  api = await createTestApp();
  asha = await api.newUser('Asha');
  ben = await api.newUser('Ben');
});
afterAll(() => api.close());

const change = (from, to) => ({ from, to });
const changes = async (user, since = 0, limit = 500) =>
  (await user.get(`/changes?since=${since}&limit=${limit}`)).body;

describe('task operations', () => {
  it('create a task with category and tags', async () => {
    const category = randomUUID();
    const tag = randomUUID();
    await asha.apply('category.create', category, { data: { name: 'Study', color: '#112233' } });
    await asha.apply('tag.create', tag, { data: { name: 'exam' } });
    const id = randomUUID();
    const result = await asha.apply('task.create', id, {
      data: { title: 'Read chapter 4', categoryId: category, tagIds: [tag], priority: 'high' },
    });
    expect(result).toMatchObject({
      status: 'applied',
      task: { id, title: 'Read chapter 4', categoryId: category, tagIds: [tag], status: 'pending' },
    });
  });

  it('have one effect when they are repeated', async () => {
    const operation = {
      operationId: randomUUID(),
      type: 'task.create',
      entityId: randomUUID(),
      data: { title: 'Once' },
    };
    const send = () => asha.post('/operations', { operations: [operation] });
    const [first, second] = [await send(), await send()];
    expect(second.body).toEqual(first.body);
    const { rows } = await api.database.query("select 1 from tasks where title = 'Once'");
    expect(rows).toHaveLength(1);

    operation.data.title = 'Something else';
    expect((await send()).body.results[0].code).toBe('operation_reused');
  });

  it('keep valid changes when another one in the batch is refused', async () => {
    const good = randomUUID();
    const { body } = await asha.post('/operations', {
      operations: [
        { operationId: randomUUID(), type: 'task.create', entityId: randomUUID(), data: {} },
        { operationId: randomUUID(), type: 'task.create', entityId: good, data: { title: 'Ok' } },
      ],
    });
    expect(body.results.map((result) => result.status)).toEqual(['rejected', 'applied']);
    expect(await api.status(good)).toBe('pending');
  });

  it('merge edits to different fields and report edits to the same field', async () => {
    const id = await asha.createTask({ title: 'Essay', description: 'old' });
    await asha.apply('task.update', id, { changes: { title: change('Essay', 'Long essay') } });
    const merged = await asha.apply('task.update', id, {
      changes: { description: change('old', 'new') },
    });
    expect(merged.task).toMatchObject({ title: 'Long essay', description: 'new' });

    const conflict = await asha.apply('task.update', id, {
      changes: { title: change('Essay', 'Short essay'), priority: change('medium', 'low') },
    });
    expect(conflict).toMatchObject({ status: 'conflict', fields: ['title'] });
    expect(conflict.task).toMatchObject({ title: 'Long essay', priority: 'medium' });

    const same = await asha.apply('task.update', id, {
      changes: { title: change('Essay', 'Long essay') },
    });
    expect(same.status).toBe('applied');
  });

  it('refuse completion, progress and other protected values', async () => {
    const id = await asha.createTask();
    const status = await asha.apply('task.status', id, { status: 'completed' });
    expect(status.code).toBe('invalid_input');
    const verified = await asha.apply('task.status', id, { status: 'verifying' });
    expect(verified.code).toBe('invalid_input');
    const progress = await asha.apply('task.update', id, {
      changes: { progress: change(0, 100) },
    });
    expect(progress.code).toBe('invalid_input');
    expect(await api.status(id)).toBe('pending');
  });

  it('archive a task and restore its earlier state', async () => {
    const id = await asha.createTask();
    await asha.apply('task.status', id, { status: 'in_progress' });
    expect((await asha.apply('task.status', id, { status: 'archived' })).task.status).toBe(
      'archived',
    );
    const edit = await asha.apply('task.update', id, { changes: { title: change('a', 'b') } });
    expect(edit.code).toBe('task_closed');
    const restored = await asha.apply('task.status', id, { status: 'restored' });
    expect(restored.task.status).toBe('in_progress');
  });

  it('need a due date for repeating tasks', async () => {
    const result = await asha.apply('task.create', randomUUID(), {
      data: { title: 'Run', recurrence: 'daily' },
    });
    expect(result.code).toBe('due_date_needed');
  });

  it('explain duplicate names and broken links', async () => {
    await asha.apply('tag.create', randomUUID(), { data: { name: 'Home' } });
    const twice = await asha.apply('tag.create', randomUUID(), { data: { name: 'home ' } });
    expect(twice.code).toBe('name_taken');
    const orphan = await asha.apply('task.create', randomUUID(), {
      data: { title: 'Part', parentTaskId: randomUUID() },
    });
    expect(orphan.code).toBe('missing_parent');
  });

  it('leave no copy of a deleted task behind', async () => {
    const id = await asha.createTask({ title: 'Very private plan' });
    await asha.apply('task.delete', id);
    const { rows } = await api.database.query(
      "select (select count(*)::int from client_operations where user_id = $1 and response_body::text like '%Very private%') as answers, (select count(*)::int from audit_logs where user_id = $1 and details::text like '%Very private%') as history",
      [asha.id],
    );
    expect(rows[0]).toEqual({ answers: 0, history: 0 });
  });

  it('remove subtasks with their main task', async () => {
    const parent = await asha.createTask();
    const child = await asha.createTask({ parentTaskId: parent });
    expect((await asha.apply('task.delete', parent)).status).toBe('applied');
    expect(await api.status(child)).toBeUndefined();
    // Deleting again is harmless
    expect((await asha.apply('task.delete', parent)).status).toBe('applied');
  });
});

describe('another account', () => {
  it('cannot read, change or delete a task', async () => {
    const id = await asha.createTask({ title: 'Private' });
    const answers = [
      await ben.get(`/tasks/${id}/overview`),
      await ben.get(`/tasks/${id}/audit`),
      await ben.put(`/tasks/${id}/criteria/draft`, {
        criteria: [{ description: 'Mine now', weight: 100, evidenceTypes: ['text'] }],
      }),
      await ben.post(`/tasks/${id}/evidence`, { id: randomUUID(), type: 'text', text: 'x' }),
    ];
    expect(answers.map((answer) => answer.status)).toEqual([404, 200, 404, 404]);
    expect(answers[1].body.entries).toEqual([]);

    const edit = await ben.apply('task.update', id, {
      changes: { title: change('Private', 'Stolen') },
    });
    expect(edit.code).toBe('not_found');
    await ben.apply('task.delete', id);
    expect(await api.status(id)).toBe('pending');
    expect(JSON.stringify(await changes(ben))).not.toContain('Private');
  });

  it('cannot use the category, tag or parent of someone else', async () => {
    const category = randomUUID();
    const tag = randomUUID();
    await asha.apply('category.create', category, { data: { name: 'Work', color: '#112233' } });
    await asha.apply('tag.create', tag, { data: { name: 'mine' } });
    const parent = await asha.createTask();
    const codes = [];
    for (const data of [{ categoryId: category }, { tagIds: [tag] }, { parentTaskId: parent }]) {
      const result = await ben.apply('task.create', randomUUID(), {
        data: { title: 'x', ...data },
      });
      codes.push(result.code);
    }
    expect(codes).toEqual(['missing_category', 'missing_tag', 'missing_parent']);
  });
});

describe('sync', () => {
  it('returns only changes after the cursor, with deletions', async () => {
    const user = await api.newUser();
    const kept = await user.createTask({ title: 'Kept' });
    const removed = await user.createTask({ title: 'Removed' });
    const first = await changes(user);
    expect(first.tasks.map((task) => task.title)).toEqual(['Kept', 'Removed']);
    expect((await changes(user, first.cursor)).tasks).toEqual([]);

    await user.apply('task.delete', removed);
    const second = await changes(user, first.cursor);
    expect(second.deleted).toEqual([{ entityType: 'tasks', id: removed }]);
    expect(second.tasks).toEqual([]);
    expect((await changes(user)).tasks.map((task) => task.id)).toEqual([kept]);
  });

  it('delivers everything in small pages', async () => {
    const user = await api.newUser();
    const ids = [];
    for (let index = 0; index < 7; index++) ids.push(await user.createTask());
    const seen = [];
    let page = { cursor: 0, more: true };
    while (page.more) {
      page = await changes(user, page.cursor, 3);
      seen.push(...page.tasks.map((task) => task.id));
    }
    expect(seen).toEqual(ids);
  });

  it('asks for a full download when the server knows less than the phone', async () => {
    expect(await changes(await api.newUser(), 99)).toMatchObject({ reset: true, cursor: 0 });
  });
});

describe('requests', () => {
  it('need a session', async () => {
    const response = await request(api.app).get('/v1/me');
    expect(response.status).toBe(401);
    expect(response.body.error.code).toBe('session_missing');
  });

  it('are refused for a deleted account', async () => {
    const response = await api.as(randomUUID()).get('/me');
    expect(response.body.error.code).toBe('account_missing');
  });

  it('explain invalid values', async () => {
    const response = await asha.get('/tasks/not-an-id/overview');
    expect(response.status).toBe(400);
    expect(response.body.error.details[0].field).toBe('id');
  });
});

describe('analytics', () => {
  it('count the stored rows of one user', async () => {
    const user = await api.newUser();
    const empty = (await user.get('/analytics')).body;
    expect(empty.totals.total).toBe(0);
    expect(empty.days).toHaveLength(30);

    const category = randomUUID();
    await user.apply('category.create', category, { data: { name: 'Code', color: '#112233' } });
    await user.createTask({ categoryId: category });
    await user.createTask({ dueAt: '2020-01-01T00:00:00Z' });
    const archived = await user.createTask();
    await user.apply('task.status', archived, { status: 'archived' });
    const { body } = await user.get('/analytics');
    expect(body.totals).toMatchObject({ total: 2, pending: 2, completed: 0, overdue: 1 });
    expect(body.days.at(-1).created).toBe(3);
    expect(body.categories).toEqual(
      expect.arrayContaining([expect.objectContaining({ name: 'Code', total: 1 })]),
    );
    expect(body.recent).toHaveLength(3);
  });
});

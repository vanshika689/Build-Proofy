import { randomUUID } from 'node:crypto';
import { afterAll, beforeAll, beforeEach, describe, expect, it } from 'vitest';
import { createTestApp, criterion, reviewAnswer } from '../helpers/testApp.js';

let api;
let user;

beforeAll(async () => {
  api = await createTestApp();
});
beforeEach(async () => {
  user = await api.newUser();
  await user.consent();
  api.model.answers = [reviewAnswer(['satisfied', 'satisfied'])];
  await api.database.query("update verification_jobs set run_after = 'infinity'");
});
afterAll(() => api.close());

const change = (from, to) => ({ from, to });
const two = [criterion('The login form is visible', 60), criterion('An error is shown', 40)];
const task = async (id) => (await user.get(`/tasks/${id}/overview`)).body.task;
const row = async (id) =>
  (await api.database.query('select * from tasks where id = $1', [id])).rows[0];

async function prove(id) {
  await user.confirm(id, two);
  const evidence = await user.addText(id, 'The login form works and shows an error.');
  expect((await user.submit(id, [evidence])).status).toBe(202);
  await api.services.worker.runOnce();
  expect(await api.status(id)).toBe('completed');
}

describe('ticking off a task', () => {
  it('marks it done without counting it as proven, and can be undone', async () => {
    const id = await user.createTask({ title: 'Call tutor' });
    const done = await user.apply('task.status', id, { status: 'done' });
    expect(done).toMatchObject({ status: 'applied', task: { status: 'done', completedAt: null } });
    expect(done.task.doneAt).not.toBeNull();

    const reopened = await user.apply('task.status', id, { status: 'reopened' });
    expect(reopened.task).toMatchObject({ status: 'pending', doneAt: null, completedAt: null });
  });

  it('is refused while the task asks for proof', async () => {
    const id = await user.createTask({ title: 'Essay', requiresProof: true });
    expect((await task(id)).requiresProof).toBe(true);
    const result = await user.apply('task.status', id, { status: 'done' });
    expect(result).toMatchObject({ status: 'rejected', code: 'proof_required' });
    expect(await api.status(id)).toBe('pending');
  });

  it('keeps done through archive and restore', async () => {
    const id = await user.createTask();
    await user.apply('task.status', id, { status: 'done' });
    await user.apply('task.status', id, { status: 'archived' });
    const restored = await user.apply('task.status', id, { status: 'restored' });
    expect(restored.task.status).toBe('done');
    expect(restored.task.doneAt).not.toBeNull();
  });

  it('cancels a waiting verification first', async () => {
    const id = await user.createTask();
    await user.confirm(id, two);
    const evidence = await user.addText(id, 'proof text');
    await user.submit(id, [evidence]);
    expect(await api.status(id)).toBe('verification_queued');
    await user.apply('task.update', id, { changes: { requiresProof: change(true, false) } });
    // The switch is refused while it waits, so the result cannot be lost silently
    expect((await task(id)).requiresProof).toBe(true);
  });
});

describe('the proof setting', () => {
  it('can be switched on later, which reopens a ticked-off task', async () => {
    const id = await user.createTask();
    await user.apply('task.status', id, { status: 'done' });
    const result = await user.apply('task.update', id, {
      changes: { requiresProof: change(false, true) },
    });
    expect(result.task).toMatchObject({ status: 'pending', requiresProof: true, doneAt: null });
  });

  it('can be switched off without losing confirmed criteria', async () => {
    const id = await user.createTask();
    await user.confirm(id, two);
    expect((await task(id)).requiresProof).toBe(true);
    const off = await user.apply('task.update', id, {
      changes: { requiresProof: change(true, false) },
    });
    expect(off.task).toMatchObject({ requiresProof: false, hasCriteria: true });
    expect((await user.apply('task.status', id, { status: 'done' })).task.status).toBe('done');
  });
});

describe('a proven task', () => {
  it('can be reopened; its results stay and it no longer counts as proven', async () => {
    const id = await user.createTask();
    await prove(id);
    const reopened = await user.apply('task.status', id, { status: 'reopened' });
    expect(reopened.task).toMatchObject({ status: 'pending', completedAt: null });
    const { attempts } = (await user.get(`/tasks/${id}/overview`)).body;
    expect(attempts).toHaveLength(1);
  });
});

describe('steps', () => {
  it('are one level deep for new tasks', async () => {
    const parent = await user.createTask({ title: 'Essay' });
    const step = await user.createTask({ title: 'Outline', parentTaskId: parent });
    const deeper = await user.apply('task.create', randomUUID(), {
      data: { title: 'Too deep', parentTaskId: step },
    });
    expect(deeper).toMatchObject({ status: 'rejected', code: 'too_deep' });

    const other = await user.createTask({ title: 'Other' });
    const moved = await user.apply('task.update', parent, {
      changes: { parentTaskId: change(null, other) },
    });
    expect(moved).toMatchObject({ status: 'rejected', code: 'too_deep' });
  });

  it('made deeper earlier still load and change', async () => {
    const top = await user.createTask({ title: 'Top' });
    const middle = await user.createTask({ title: 'Middle', parentTaskId: top });
    const bottom = randomUUID();
    await api.database.query(
      "insert into tasks (id, user_id, title, parent_task_id) values ($1, $2, 'Bottom', $3)",
      [bottom, user.id, middle],
    );
    const edited = await user.apply('task.update', bottom, {
      changes: { title: change('Bottom', 'Bottom step') },
    });
    expect(edited.task).toMatchObject({ title: 'Bottom step', parentTaskId: middle });
    expect((await user.apply('task.status', bottom, { status: 'done' })).task.status).toBe('done');
  });

  it('are finished on their own, separately from the main task', async () => {
    const parent = await user.createTask({ title: 'Essay', requiresProof: true });
    const step = await user.createTask({ title: 'Outline', parentTaskId: parent });
    await user.apply('task.status', step, { status: 'done' });
    expect(await api.status(step)).toBe('done');
    expect(await api.status(parent)).toBe('pending');
  });
});

describe('repeating tasks', () => {
  const weekly = { dueAt: '2027-03-27T08:00:00Z', recurrence: 'weekly' };
  const copies = async (id) =>
    (await api.database.query('select * from tasks where recurrence_source_id = $1', [id])).rows;

  it('make the next one exactly once when ticked off, undone and ticked again', async () => {
    const id = await user.createTask({ title: 'Water plants', ...weekly });
    await user.apply('task.status', id, { status: 'done' });
    await user.apply('task.status', id, { status: 'reopened' });
    await user.apply('task.status', id, { status: 'done' });
    const next = await copies(id);
    expect(next).toHaveLength(1);
    expect(next[0]).toMatchObject({ status: 'pending', requires_proof: false });
    expect(next[0].due_at.toISOString()).toBe('2027-04-03T08:00:00.000Z');
  });

  it('carry proof and confirmed criteria forward after verification', async () => {
    const id = await user.createTask({ title: 'Weekly report', ...weekly });
    await prove(id);
    const [next] = await copies(id);
    expect(next.requires_proof).toBe(true);
    const overview = (await user.get(`/tasks/${next.id}/overview`)).body;
    expect(overview.task.hasCriteria).toBe(true);
    expect(overview.criteria.criteria.map((item) => item.description)).toEqual(
      two.map((item) => item.description),
    );
    expect(overview.draft).toBeNull();
  });
});

describe('saving criteria in one step', () => {
  it('confirms plain sentences with equal weights and every kind of evidence', async () => {
    const id = await user.createTask();
    const { status, body } = await user.put(`/tasks/${id}/criteria`, {
      criteria: [
        { description: 'At least 1,500 words' },
        { description: 'Cites three sources' },
        { description: 'The website shows the new page' },
      ],
    });
    expect(status).toBe(200);
    expect(body.status).toBe('confirmed');
    expect(body.criteria.map((item) => item.weight)).toEqual([34, 33, 33]);
    expect(body.criteria.every((item) => item.mandatory)).toBe(true);
    for (const item of body.criteria) expect(item.evidenceTypes).toHaveLength(7);
    expect(body.criteria[0].evidenceTypes.slice(0, 2)).toEqual(['document', 'text']);
    expect(body.criteria[2].evidenceTypes[0]).toBe('website');
    expect((await row(id)).requires_proof).toBe(true);
  });

  it('keeps chosen weights, kinds and checks, and makes no version for an unchanged list', async () => {
    const id = await user.createTask();
    const criteria = [
      {
        description: 'At least 50 words',
        weight: 70,
        evidenceTypes: ['text'],
        method: 'deterministic',
        check: { kind: 'text_length', words: 50 },
      },
      { description: 'Ends with a conclusion', weight: 30, mandatory: false },
    ];
    const first = (await user.put(`/tasks/${id}/criteria`, { criteria })).body;
    expect(first.criteria.map((item) => [item.weight, item.mandatory])).toEqual([
      [70, true],
      [30, false],
    ]);
    expect(first.criteria[0]).toMatchObject({
      evidenceTypes: ['text'],
      check: { kind: 'text_length', words: 50 },
    });
    const again = (await user.put(`/tasks/${id}/criteria`, { criteria })).body;
    expect(again.id).toBe(first.id);
  });

  it('needs at least one required point', async () => {
    const id = await user.createTask();
    const { status } = await user.put(`/tasks/${id}/criteria`, {
      criteria: [{ description: 'Optional only', mandatory: false }],
    });
    expect(status).toBe(400);
  });
});

describe('insights', () => {
  it('count ticked-off tasks apart from proven ones', async () => {
    const done = await user.createTask({ title: 'Buy notebook' });
    await user.apply('task.status', done, { status: 'done' });
    await prove(await user.createTask());
    const { totals, week, days } = (await user.get('/analytics')).body;
    expect(totals).toMatchObject({ done: 1, completed: 1 });
    expect(week).toMatchObject({ done: 1, completed: 1 });
    expect(days.at(-1)).toMatchObject({ done: 1, completed: 1 });
  });
});

describe('planning challenges', () => {
  it('are off for a new account and can be switched on', async () => {
    expect(JSON.stringify((await user.get('/me')).body)).toContain('"challengesEnabled":false');
    await user.patch('/me', { challengesEnabled: true });
    expect(JSON.stringify((await user.get('/me')).body)).toContain('"challengesEnabled":true');
  });
});

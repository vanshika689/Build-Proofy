import { randomUUID } from 'node:crypto';
import sharp from 'sharp';
import { afterAll, beforeAll, beforeEach, describe, expect, it } from 'vitest';
import { ServiceUnavailable } from '../../src/utils/errors.js';
import { createTestApp, criterion } from '../helpers/testApp.js';

let api;
let user;
let image;

beforeAll(async () => {
  api = await createTestApp({ settings: { LIMIT_STORAGE_MB: '1' } });
  image = await sharp({
    create: { width: 60, height: 40, channels: 3, background: '#336699' },
  })
    .png()
    .toBuffer();
});
beforeEach(async () => {
  api.storage.failure = null;
  user = await api.newUser();
});
afterAll(() => api.close());

const pendingFiles = async () =>
  (await api.database.query('select * from file_cleanup where user_id = $1', [user.id])).rows;

describe('file uploads', () => {
  it('are stored privately under the owner', async () => {
    const task = await user.createTask();
    const { status, body } = await user.addFile(task, image);
    expect(status).toBe(201);
    expect(body).toMatchObject({ type: 'screenshot', mimeType: 'image/png', status: 'submitted' });
    const [path] = [...api.storage.files.keys()].filter((name) => name.includes(body.id));
    expect(path.startsWith(`${user.id}/${task}/`)).toBe(true);
    expect(await pendingFiles()).toEqual([]);

    const link = await user.get(`/evidence/${body.id}/link`);
    expect(link.body).toMatchObject({ expiresInSeconds: 300 });
    const stranger = await api.newUser();
    expect((await stranger.get(`/evidence/${body.id}/link`)).status).toBe(404);
    expect((await stranger.delete(`/evidence/${body.id}`)).status).toBe(404);
  });

  it('are saved once when they are repeated', async () => {
    const task = await user.createTask();
    const id = randomUUID();
    const first = await user.addFile(task, image, { id });
    const second = await user.addFile(task, image, { id });
    expect(second.body).toEqual(first.body);
    const other = await sharp(image).resize(30).png().toBuffer();
    expect((await user.addFile(task, other, { id })).body.error.code).toBe('evidence_exists');
  });

  it.each([
    ['a program renamed to an image', Buffer.from('MZ\x00\x01\x02\x03 program'), 'screenshot'],
    ['a damaged image', Buffer.from([137, 80, 78, 71, 13, 10, 26, 10, 1, 2, 3]), 'screenshot'],
    ['a text file as a photo', Buffer.from('hello'), 'photo'],
    ['an svg image', Buffer.from('<svg xmlns="http://www.w3.org/2000/svg"/>'), 'screenshot'],
  ])('refuse %s', async (name, content, type) => {
    const response = await user.addFile(await user.createTask(), content, { type });
    expect(response.status).toBe(415);
    expect(await pendingFiles()).toEqual([]);
  });

  it('refuse files over 10 MB', async () => {
    const response = await user.addFile(await user.createTask(), Buffer.alloc(11 * 1024 * 1024));
    expect(response.status).toBe(413);
  });

  it('stop at the storage limit and work again after a deletion', async () => {
    const task = await user.createTask();
    const text = Buffer.from('proof '.repeat(100_000));
    const add = () => user.addFile(task, text, { type: 'document', name: 'notes.txt' });
    const first = await add();
    expect(first.status).toBe(201);
    const full = await add();
    expect(full.body.error.code).toBe('storage_full');
    expect((await user.delete(`/evidence/${first.body.id}`)).status).toBe(204);
    expect((await add()).status).toBe(201);
  });

  it('leave a record for cleanup when the storage fails', async () => {
    const task = await user.createTask();
    api.storage.failure = new ServiceUnavailable('provider_unavailable', 'down');
    const response = await user.addFile(task, image);
    expect(response.status).toBe(503);
    expect(await pendingFiles()).toHaveLength(1);
    const { rows } = await api.database.query('select 1 from evidence where task_id = $1', [task]);
    expect(rows).toEqual([]);

    // Still failing: the record stays. Working again: it is removed
    await api.services.maintenance.runOnce();
    expect(await pendingFiles()).toHaveLength(1);
    api.storage.failure = null;
    await api.database.query('update file_cleanup set run_after = now()');
    await api.services.maintenance.runOnce();
    expect(await pendingFiles()).toEqual([]);
  });

  it('remove files whose upload never finished', async () => {
    const path = `${user.id}/lost/file.png`;
    api.storage.files.set(path, image);
    await api.database.query(
      "insert into file_cleanup (storage_path, user_id, reason, run_after) values ($1, $2, 'upload', now() + interval '1 hour')",
      [path, user.id],
    );
    await api.services.maintenance.runOnce();
    expect(api.storage.files.has(path)).toBe(true);
    await api.database.query("update file_cleanup set run_after = now() - interval '1 minute'");
    await api.services.maintenance.runOnce();
    expect(api.storage.files.has(path)).toBe(false);
  });
});

describe('links', () => {
  it.each([
    ['website', 'http://localhost/admin'],
    ['website', 'http://169.254.169.254/latest'],
    ['website', 'https://user:pass@example.com'],
    ['website', 'https://example.com:8443'],
    ['website', 'file:///etc/passwd'],
    ['website', 'https://printer.local'],
    ['github_commit', 'https://github.com/owner/project'],
    ['github_commit', 'https://github.com.evil.example/owner/project/commit/abcdef1'],
    ['github_repository', 'https://gitlab.com/owner/project'],
  ])('refuse %s %s', async (type, url) => {
    const response = await user.post(`/tasks/${await user.createTask()}/evidence`, {
      id: randomUUID(),
      type,
      url,
    });
    expect(response.status).toBe(400);
    expect(response.body.error.code).toBe('invalid_address');
  });

  it('accept public addresses', async () => {
    const task = await user.createTask();
    for (const [type, url] of [
      ['website', 'https://example.com/page?x=1'],
      ['github_commit', 'https://github.com/owner/my.project/commit/0123456789abcdef'],
      ['github_repository', 'https://github.com/owner/project.git'],
    ]) {
      const response = await user.post(`/tasks/${task}/evidence`, { id: randomUUID(), type, url });
      expect(response.status, url).toBe(201);
    }
  });
});

describe('deletion and retention', () => {
  it('erase content, file and hashes but keep the record', async () => {
    const task = await user.createTask();
    const { body } = await user.addFile(task, image);
    await user.delete(`/evidence/${body.id}`);
    await user.delete(`/evidence/${body.id}`);
    const { rows } = await api.database.query('select * from evidence where id = $1', [body.id]);
    expect(rows[0]).toMatchObject({ storage_path: null, content_hash: null, metadata: {} });
    expect(rows[0].deleted_at).not.toBeNull();
    const hashes = await api.database.query(
      'select 1 from evidence_hashes where evidence_id = $1',
      [body.id],
    );
    expect(hashes.rows).toEqual([]);
    await api.services.maintenance.runOnce();
    expect([...api.storage.files.keys()].some((path) => path.includes(body.id))).toBe(false);
  });

  it('remove files when the task is deleted', async () => {
    const task = await user.createTask();
    const { body } = await user.addFile(task, image);
    await user.apply('task.delete', task);
    await api.services.maintenance.runOnce();
    expect([...api.storage.files.keys()].some((path) => path.includes(body.id))).toBe(false);
  });

  it('follow the period chosen by the user', async () => {
    const task = await user.createTask();
    const old = await user.addText(task, 'old proof');
    const recent = await user.addText(task, 'recent proof');
    await user.patch('/me', { evidenceRetentionDays: 10 });
    await api.database.query(
      "update evidence set submitted_at = now() - interval '11 days' where id = $1",
      [old],
    );
    await api.services.maintenance.runOnce();
    const { evidence } = (await user.get(`/tasks/${task}/overview`)).body;
    expect(evidence.find((item) => item.id === old)).toMatchObject({ deleted: true, text: null });
    expect(evidence.find((item) => item.id === recent).deleted).toBe(false);
  });

  it('wait while the evidence is being verified', async () => {
    const task = await user.createTask();
    await user.consent();
    await user.confirm(task, [criterion('Write something', 100)]);
    const id = await user.addText(task, 'my text');
    const job = await user.submit(task, [id]);
    expect((await user.delete(`/evidence/${id}`)).body.error.code).toBe('being_verified');
    await expect(
      api.database.query(
        'update evidence set deleted_at = now(), text_content = null, content_hash = null where id = $1',
        [id],
      ),
    ).rejects.toThrow(/being verified/);
    await user.post(`/verifications/${job.body.id}/cancel`);
    expect((await user.delete(`/evidence/${id}`)).status).toBe(204);
  });

  it('cannot change submitted content', async () => {
    const id = await user.addText(await user.createTask(), 'original');
    await expect(
      api.database.query("update evidence set text_content = 'better' where id = $1", [id]),
    ).rejects.toThrow(/cannot be changed/);
  });
});

describe('missed deadlines', () => {
  it('are reported once and respect the settings', async () => {
    const late = async (person) => {
      const id = await person.createTask();
      await api.database.query(
        "update tasks set due_at = now() - interval '1 minute', created_at = now() - interval '1 hour' where id = $1",
        [id],
      );
    };
    const quiet = await api.newUser();
    await quiet.patch('/me', { notifyReminders: false });
    await late(user);
    await late(quiet);
    await api.services.maintenance.runOnce();
    await api.services.maintenance.runOnce();
    expect((await user.get('/notifications')).body).toMatchObject({
      unread: 1,
      notifications: [{ kind: 'deadline' }],
    });
    expect((await quiet.get('/notifications')).body.notifications).toEqual([]);
    await user.post('/notifications/read');
    expect((await user.get('/notifications')).body.unread).toBe(0);
  });
});

import { randomBytes } from 'node:crypto';
import { z } from 'zod';
import { findTask } from '../db/taskRows.js';
import { parseCommitAddress, parseRepositoryAddress } from '../integrations/githubClient.js';
import { AppError, notFoundError } from '../utils/errors.js';
import { inspectFile } from '../verification/fileType.js';
import { sha256 } from '../verification/hashes.js';
import { BlockedAddress } from '../verification/safeFetch.js';
import { recordAudit } from './auditService.js';

const linkSeconds = 300;
const maxItemsPerTask = 40;

export const contentSchema = z.discriminatedUnion('type', [
  z.strictObject({
    id: z.uuid(),
    type: z.literal('text'),
    text: z.string().trim().min(1).max(20_000),
  }),
  z.strictObject({
    id: z.uuid(),
    type: z.enum(['website', 'github_commit', 'github_repository']),
    url: z.string().trim().min(8).max(2048),
    testingAuthorized: z.boolean().default(false),
  }),
]);

export const fileSchema = z.strictObject({
  id: z.uuid(),
  type: z.enum(['screenshot', 'photo', 'document']),
});

export function toEvidence(row) {
  return {
    id: row.id,
    taskId: row.task_id,
    type: row.type,
    status: row.status,
    filename: row.original_filename,
    mimeType: row.mime_type,
    sizeBytes: row.size_bytes,
    url: row.external_url,
    text: row.text_content,
    testingAuthorized: row.testing_authorized,
    submittedAt: row.submitted_at,
    deleted: row.deleted_at !== null,
  };
}

// Clears everything the user submitted and keeps only the fact that something was there.
// Rows being verified are skipped, because the database refuses to erase them
export async function eraseEvidence(client, condition, params) {
  const { rows } = await client.query(
    `update evidence e set deleted_at = now(), file_deleted_at = case when storage_path is null then null else now() end,
       storage_path = null, external_url = null, text_content = null, original_filename = null,
       content_hash = null, storage_bytes = 0, metadata = '{}'
     where e.deleted_at is null and ${condition}
       and not exists (
         select 1 from verification_job_evidence l join verification_jobs j on j.id = l.job_id
         where l.evidence_id = e.id and j.status in ('queued', 'running')
       )
     returning e.id, e.user_id`,
    params,
  );
  await client.query('delete from evidence_hashes where evidence_id = any($1::uuid[])', [
    rows.map((row) => row.id),
  ]);
  return rows;
}

export function createEvidenceService({ database, env, storage, guard, logger }) {
  async function openTask(client, userId, taskId) {
    const task = await findTask(client, userId, taskId);
    if (!task) throw notFoundError('This task');
    if (task.status === 'completed' || task.status === 'archived') {
      throw new AppError(409, 'task_closed', 'Evidence cannot be added to a closed task.');
    }
    const { rows } = await client.query(
      'select count(*)::int as count from evidence where task_id = $1 and deleted_at is null',
      [taskId],
    );
    if (rows[0].count >= maxItemsPerTask) {
      throw new AppError(409, 'too_much_evidence', `A task can have ${maxItemsPerTask} items.`);
    }
    return task;
  }

  // A repeated upload returns the first result instead of a second copy
  async function findRepeat(userId, taskId, id, hash) {
    const { rows } = await database.query('select * from evidence where id = $1', [id]);
    if (!rows.length) return null;
    const [row] = rows;
    if (row.user_id !== userId || row.task_id !== taskId || row.content_hash !== hash) {
      throw new AppError(409, 'evidence_exists', 'This evidence was already submitted.');
    }
    return toEvidence(row);
  }

  async function insert(client, userId, taskId, values) {
    const { rows } = await client.query(
      `insert into evidence (id, task_id, user_id, type, storage_path, external_url, text_content,
         original_filename, mime_type, size_bytes, storage_bytes, content_hash, testing_authorized)
       values ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12, $13) returning *`,
      [
        values.id,
        taskId,
        userId,
        values.type,
        values.path ?? null,
        values.url ?? null,
        values.text ?? null,
        values.filename ?? null,
        values.mimeType ?? null,
        values.size ?? null,
        values.path ? values.size : 0,
        values.hash,
        values.testingAuthorized ?? false,
      ],
    );
    await client.query(
      "insert into evidence_hashes (evidence_id, user_id, algorithm, value) values ($1, $2, 'sha256', $3)",
      [values.id, userId, values.hash],
    );
    await recordAudit(client, userId, 'evidence', values.id, 'submitted', { type: values.type });
    return toEvidence(rows[0]);
  }

  // Reserves the space first, so parallel uploads cannot exceed the limit together
  async function reserveSpace(userId, path, size) {
    await database.transaction(async (client) => {
      await client.query("select pg_advisory_xact_lock(hashtext('evidence_storage'))");
      const { rows } = await client.query(
        `select storage_used($1) as own,
           (select coalesce(sum(storage_bytes), 0) from evidence)
             + (select coalesce(sum(size_bytes), 0) from file_cleanup where reason = 'upload') as total`,
        [userId],
      );
      const megabyte = 1024 * 1024;
      if (Number(rows[0].own) + size > env.LIMIT_STORAGE_MB * megabyte) {
        throw new AppError(
          413,
          'storage_full',
          `Your ${env.LIMIT_STORAGE_MB} MB of evidence storage are used up. Delete older evidence to make room.`,
        );
      }
      if (Number(rows[0].total) + size > env.LIMIT_TOTAL_STORAGE_MB * megabyte) {
        throw new AppError(
          503,
          'service_storage_full',
          'The free storage of this service is full right now. Your draft stays on your phone.',
        );
      }
      // If the server stops during the upload, the file is removed an hour later
      await client.query(
        `insert into file_cleanup (storage_path, user_id, reason, size_bytes, run_after)
         values ($1, $2, 'upload', $3, now() + interval '1 hour')`,
        [path, userId, size],
      );
    });
  }

  return {
    async addContent(userId, taskId, item) {
      const { id, type } = item;
      let url = item.url;
      if (type === 'website') {
        try {
          url = guard.checkUrl(url).toString();
        } catch (error) {
          if (!(error instanceof BlockedAddress)) throw error;
          throw new AppError(400, 'invalid_address', error.message);
        }
      } else if (type === 'github_commit' && !parseCommitAddress(url)) {
        throw new AppError(
          400,
          'invalid_address',
          'Use the address of one commit, such as https://github.com/owner/project/commit/abc1234.',
        );
      } else if (type === 'github_repository' && !parseRepositoryAddress(url)) {
        throw new AppError(
          400,
          'invalid_address',
          'Use the address of a repository, such as https://github.com/owner/project.',
        );
      }
      const hash = sha256(url ?? item.text);
      const repeat = await findRepeat(userId, taskId, id, hash);
      if (repeat) return repeat;
      return database.transaction(async (client) => {
        await openTask(client, userId, taskId);
        return insert(client, userId, taskId, {
          id,
          type,
          url,
          text: item.text,
          hash,
          testingAuthorized: item.testingAuthorized,
        });
      });
    },

    async addFile(userId, taskId, { id, type }, file) {
      const filename = file.originalname
        ?.normalize('NFC')
        .replace(/[\p{C}/\\]/gu, '')
        .slice(-200);
      const inspected = await inspectFile(file.buffer, {
        markdown: /\.(md|markdown)$/i.test(filename),
      });
      if ((inspected.kind === 'image') !== (type !== 'document')) {
        throw new AppError(
          415,
          'unsupported_file',
          type === 'document'
            ? 'Use a PDF or a text file as a document.'
            : 'Use a JPEG, PNG or WebP image.',
        );
      }
      const hash = sha256(file.buffer);
      const repeat = await findRepeat(userId, taskId, id, hash);
      if (repeat) return repeat;
      await openTask(database, userId, taskId);

      // A new name for every try, so a late cleanup never removes a newer file
      const path = `${userId}/${taskId}/${id}-${randomBytes(6).toString('hex')}.${inspected.extension}`;
      const size = file.buffer.length;
      await reserveSpace(userId, path, size);
      try {
        await storage.upload(path, file.buffer, inspected.mimeType);
        return await database.transaction(async (client) => {
          await openTask(client, userId, taskId);
          const evidence = await insert(client, userId, taskId, {
            id,
            type,
            path,
            filename: filename || null,
            mimeType: inspected.mimeType,
            size,
            hash,
          });
          const { rowCount } = await client.query(
            "delete from file_cleanup where storage_path = $1 and reason = 'upload'",
            [path],
          );
          if (!rowCount) throw new Error('the upload reservation expired');
          return evidence;
        });
      } catch (error) {
        await database
          .query(
            "update file_cleanup set reason = 'delete', run_after = now() where storage_path = $1",
            [path],
          )
          .catch((cleanupError) => logger.warn({ err: cleanupError }, 'cleanup postponed'));
        // Two copies of the same upload can arrive together
        if (error.code === '23505') {
          const first = await findRepeat(userId, taskId, id, hash);
          if (first) return first;
        }
        throw error;
      }
    },

    async link(userId, evidenceId) {
      const { rows } = await database.query(
        'select storage_path from evidence where id = $1 and user_id = $2',
        [evidenceId, userId],
      );
      if (!rows[0]?.storage_path) throw notFoundError('This file');
      return {
        path: await storage.signedPath(rows[0].storage_path, linkSeconds),
        expiresInSeconds: linkSeconds,
      };
    },

    async remove(userId, evidenceId) {
      await database.transaction(async (client) => {
        const { rows } = await client.query(
          'select deleted_at from evidence where id = $1 and user_id = $2 for update',
          [evidenceId, userId],
        );
        if (!rows.length) throw notFoundError('This evidence');
        if (rows[0].deleted_at) return;
        const erased = await eraseEvidence(client, 'e.id = $1', [evidenceId]);
        if (!erased.length) {
          throw new AppError(
            409,
            'being_verified',
            'This evidence is being verified. Cancel the verification or wait for it.',
          );
        }
        await recordAudit(client, userId, 'evidence', evidenceId, 'deleted');
      });
    },
  };
}

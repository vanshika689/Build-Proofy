import { createHash } from 'node:crypto';
import { findTask, toTask } from '../db/taskRows.js';
import { operationSchema } from '../validators/operations.js';
import { recordAudit } from './auditService.js';
import { createRecurrence } from './recurrence.js';

// A refused operation is an answer for the app, not a server error
class Refused extends Error {
  constructor(code, message, extra = {}) {
    super(message);
    this.result = { status: 'rejected', code, message, ...extra };
  }
}

const columns = {
  title: 'title',
  description: 'description',
  priority: 'priority',
  dueAt: 'due_at',
  remindAt: 'remind_at',
  recurrence: 'recurrence',
  categoryId: 'category_id',
  parentTaskId: 'parent_task_id',
  requiresProof: 'requires_proof',
};
const databaseMessages = {
  categories_user_name_key: ['name_taken', 'A category with this name already exists.'],
  tags_user_name_key: ['name_taken', 'A tag with this name already exists.'],
  tasks_category_id_user_id_fkey: ['missing_category', 'The category no longer exists.'],
  tasks_parent_task_id_user_id_fkey: ['missing_parent', 'The main task no longer exists.'],
  task_tags_tag_id_user_id_fkey: ['missing_tag', 'A tag no longer exists.'],
};

const sameValue = (field, a, b) => {
  if (field === 'tagIds') return [...a].sort().join() === [...b].sort().join();
  if ((field === 'dueAt' || field === 'remindAt') && a && b) return Date.parse(a) === Date.parse(b);
  return a === b;
};

export function createOperationService({
  database,
  criteriaService,
  cancelTaskJob = async () => {},
}) {
  const createNextOccurrence = createRecurrence({ criteriaService });

  // New steps are one level deep. Deeper ones made earlier still work
  async function checkParent(client, userId, parentId, taskId) {
    if (!parentId) return;
    const parent = await findTask(client, userId, parentId);
    if (!parent) throw new Refused('missing_parent', 'The main task no longer exists.');
    if (parent.parent_task_id) {
      throw new Refused('too_deep', 'A step cannot have steps of its own.');
    }
    if (!taskId) return;
    const { rows } = await client.query('select 1 from tasks where parent_task_id = $1 limit 1', [
      taskId,
    ]);
    if (rows.length) throw new Refused('too_deep', 'A task with steps cannot become a step.');
  }

  async function saveTags(client, userId, taskId, tagIds) {
    await client.query('delete from task_tags where task_id = $1 and tag_id <> all($2::uuid[])', [
      taskId,
      tagIds,
    ]);
    await client.query(
      `insert into task_tags (task_id, tag_id, user_id)
       select $1, tag, $2 from unnest($3::uuid[]) as tag on conflict do nothing`,
      [taskId, userId, tagIds],
    );
  }

  const taskResult = async (client, userId, id) => ({
    status: 'applied',
    task: toTask(await findTask(client, userId, id)),
  });

  async function lockTask(client, userId, id) {
    const row = await findTask(client, userId, id, { lock: true });
    if (!row) throw new Refused('not_found', 'This task was deleted.');
    return row;
  }

  // Removes a waiting verification before its task moves on
  async function cancelWaitingJob(client, userId, row) {
    if (row.status === 'verifying') {
      throw new Refused(
        'being_verified',
        'This task is being verified. Try again when it is done.',
      );
    }
    if (row.status !== 'verification_queued') return row.status;
    await cancelTaskJob(client, userId, row.id);
    return 'awaiting_evidence';
  }

  const handlers = {
    async 'task.create'(client, userId, { entityId, data }) {
      if (data.recurrence && !data.dueAt) {
        throw new Refused('due_date_needed', 'A repeating task needs a due date.');
      }
      const exists = await client.query('select 1 from tasks where id = $1', [entityId]);
      if (exists.rows.length) throw new Refused('already_exists', 'This task already exists.');
      await checkParent(client, userId, data.parentTaskId);
      const { rows } = await client.query(
        `insert into tasks (id, user_id, title, description, priority, due_at, remind_at, recurrence,
           category_id, parent_task_id, requires_proof)
         values ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11) on conflict (id) do nothing returning id`,
        [
          entityId,
          userId,
          data.title,
          data.description,
          data.priority,
          data.dueAt,
          data.remindAt,
          data.recurrence,
          data.categoryId,
          data.parentTaskId,
          data.requiresProof,
        ],
      );
      if (!rows.length) throw new Refused('already_exists', 'This task already exists.');
      await saveTags(client, userId, entityId, data.tagIds);
      await recordAudit(client, userId, 'task', entityId, 'created');
      return taskResult(client, userId, entityId);
    },

    async 'task.update'(client, userId, { entityId, changes }) {
      const row = await lockTask(client, userId, entityId);
      const current = toTask(row);
      if (current.status === 'completed' || current.status === 'archived') {
        throw new Refused('task_closed', 'A completed or archived task cannot be edited.', {
          task: current,
        });
      }
      const overlapping = Object.entries(changes).filter(
        ([field, { from, to }]) =>
          !sameValue(field, current[field], from) && !sameValue(field, current[field], to),
      );
      if (overlapping.length) {
        return { status: 'conflict', fields: overlapping.map(([field]) => field), task: current };
      }
      const next = { ...current };
      for (const [field, { to }] of Object.entries(changes)) next[field] = to;
      if (next.recurrence && !next.dueAt) {
        throw new Refused('due_date_needed', 'A repeating task needs a due date.', {
          task: current,
        });
      }
      if (changes.parentTaskId?.to) {
        await checkParent(client, userId, next.parentTaskId, entityId);
      }
      const proofChanged = changes.requiresProof && next.requiresProof !== current.requiresProof;
      if (proofChanged && ['verification_queued', 'verifying'].includes(current.status)) {
        throw new Refused(
          'being_verified',
          'This task is being verified. Try again when it is done.',
          { task: current },
        );
      }
      const edited = Object.keys(changes).filter((field) => columns[field]);
      if (edited.length) {
        const sets = edited.map((field, index) => `${columns[field]} = $${index + 2}`);
        // A ticked-off task that now needs proof is open again
        if (proofChanged && next.requiresProof && current.status === 'done') {
          sets.push("status = 'pending'");
        }
        await client.query(`update tasks set ${sets.join(', ')} where id = $1`, [
          entityId,
          ...edited.map((field) => next[field]),
        ]);
      }
      if (changes.tagIds) await saveTags(client, userId, entityId, next.tagIds);
      await recordAudit(client, userId, 'task', entityId, 'edited', {
        fields: Object.keys(changes),
      });
      return taskResult(client, userId, entityId);
    },

    async 'task.status'(client, userId, { entityId, status }) {
      const row = await lockTask(client, userId, entityId);
      if (status === 'done' && row.requires_proof && row.status !== 'done') {
        throw new Refused(
          'proof_required',
          'This task needs proof. Add evidence and verify it instead.',
          { task: toTask(row) },
        );
      }
      if (status === 'reopened') {
        if (row.status === 'done' || row.status === 'completed') {
          await client.query("update tasks set status = 'pending' where id = $1", [entityId]);
        }
      } else if (status === 'restored') {
        if (row.status !== 'archived') return taskResult(client, userId, entityId);
        await client.query('update tasks set status = status_before_archive where id = $1', [
          entityId,
        ]);
      } else if (row.status !== status) {
        const from = await cancelWaitingJob(client, userId, row);
        if (from !== status) {
          const { rows } = await client.query(
            'select is_valid_task_transition($1::task_status, $2::task_status) as valid',
            [from, status],
          );
          if (!rows[0].valid) {
            throw new Refused('invalid_status', 'The task cannot move to this status.', {
              task: toTask(await findTask(client, userId, entityId)),
            });
          }
          await client.query(
            "update challenges set status = 'cancelled' where task_id = $1 and status = 'open' and $2 = 'challenge_pending'",
            [entityId, from],
          );
          await client.query('update tasks set status = $2 where id = $1', [entityId, status]);
          if (status === 'done' && row.recurrence) await createNextOccurrence(client, entityId);
        }
      }
      await recordAudit(client, userId, 'task', entityId, 'status_changed', { status });
      return taskResult(client, userId, entityId);
    },

    async 'task.delete'(client, userId, { entityId }) {
      const row = await findTask(client, userId, entityId, { lock: true });
      if (!row) return { status: 'applied' };
      const { rows } = await client.query(
        `with recursive tree as (
           select id, status from tasks where id = $1
           union all select t.id, t.status from tasks t join tree on t.parent_task_id = tree.id
         ) select id, status from tree`,
        [entityId],
      );
      if (rows.some((item) => item.status === 'verifying')) {
        throw new Refused(
          'being_verified',
          'This task is being verified. Try again when it is done.',
          { task: toTask(row) },
        );
      }
      await client.query('delete from tasks where id = $1', [entityId]);
      // Saved answers to earlier changes contain copies of the text
      await client.query(
        `update client_operations set response_body = '{"status":"applied"}'
         where user_id = $1 and response_body -> 'task' ->> 'id' = any($2::text[])`,
        [userId, rows.map((item) => item.id)],
      );
      await recordAudit(client, userId, 'task', entityId, 'deleted');
      return { status: 'applied' };
    },

    async 'category.create'(client, userId, { entityId, data }) {
      await client.query(
        'insert into categories (id, user_id, name, color) values ($1, $2, $3, $4)',
        [entityId, userId, data.name, data.color],
      );
      return { status: 'applied' };
    },

    async 'category.update'(client, userId, { entityId, data }) {
      const { rowCount } = await client.query(
        'update categories set name = $3, color = $4 where id = $1 and user_id = $2',
        [entityId, userId, data.name, data.color],
      );
      if (!rowCount) throw new Refused('not_found', 'This category was deleted.');
      return { status: 'applied' };
    },

    async 'category.delete'(client, userId, { entityId }) {
      await client.query('delete from categories where id = $1 and user_id = $2', [
        entityId,
        userId,
      ]);
      return { status: 'applied' };
    },

    async 'tag.create'(client, userId, { entityId, data }) {
      await client.query('insert into tags (id, user_id, name) values ($1, $2, $3)', [
        entityId,
        userId,
        data.name,
      ]);
      return { status: 'applied' };
    },

    async 'tag.delete'(client, userId, { entityId }) {
      await client.query('delete from tags where id = $1 and user_id = $2', [entityId, userId]);
      return { status: 'applied' };
    },
  };

  function toRefusal(error) {
    if (error instanceof Refused) return error.result;
    const known = databaseMessages[error.constraint];
    if (known) return { status: 'rejected', code: known[0], message: known[1] };
    if (['23505', '23503', '23514'].includes(error.code)) {
      return { status: 'rejected', code: 'not_allowed', message: 'This change is not allowed.' };
    }
    return undefined;
  }

  async function applyOne(userId, raw) {
    const parsed = operationSchema.safeParse(raw);
    if (!parsed.success) {
      return {
        status: 'rejected',
        code: 'invalid_input',
        message: 'This change contains values that are not valid.',
        details: parsed.error.issues.slice(0, 10).map((issue) => ({
          field: issue.path.join('.'),
          problem: issue.message,
        })),
      };
    }
    const operation = parsed.data;
    const hash = createHash('sha256').update(JSON.stringify(operation)).digest('hex');

    return database.transaction(async (client) => {
      // A repeat waits here until the first copy is finished, then gets the same answer
      const claim = await client.query(
        `insert into client_operations (user_id, operation_id, request_hash, response_status)
         values ($1, $2, $3, 200) on conflict do nothing returning 1 as claimed`,
        [userId, operation.operationId, hash],
      );
      if (!claim.rows.length) {
        const { rows } = await client.query(
          'select request_hash, response_body from client_operations where user_id = $1 and operation_id = $2',
          [userId, operation.operationId],
        );
        return rows[0].request_hash === hash
          ? rows[0].response_body
          : {
              status: 'rejected',
              code: 'operation_reused',
              message: 'This change was already sent with other values.',
            };
      }
      let result;
      await client.query('savepoint operation');
      try {
        result = await handlers[operation.type](client, userId, operation);
      } catch (error) {
        result = toRefusal(error);
        if (!result) throw error;
        await client.query('rollback to savepoint operation');
      }
      await client.query(
        'update client_operations set response_body = $3 where user_id = $1 and operation_id = $2',
        [userId, operation.operationId, JSON.stringify(result)],
      );
      return result;
    });
  }

  return {
    async applyBatch(userId, operations) {
      const results = [];
      // Later changes can depend on earlier ones, so the order is kept
      for (const raw of operations) {
        results.push({ operationId: raw?.operationId ?? null, ...(await applyOne(userId, raw)) });
      }
      return results;
    },
  };
}

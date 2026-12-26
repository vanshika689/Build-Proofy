export const taskColumns = `t.id, t.parent_task_id, t.category_id, t.title, t.description, t.priority,
  t.status, t.due_at, t.remind_at, t.recurrence, t.recurrence_source_id, t.active_criteria_version_id,
  t.verified_progress, t.version, t.change_seq, t.completed_at, t.done_at, t.requires_proof, t.archived_at, t.created_at, t.updated_at,
  (select coalesce(array_agg(tt.tag_id::text order by tt.tag_id), '{}') from task_tags tt
    where tt.task_id = t.id) as tag_ids`;

const iso = (value) => (value ? new Date(value).toISOString() : null);

export function toTask(row) {
  return {
    id: row.id,
    parentTaskId: row.parent_task_id,
    categoryId: row.category_id,
    title: row.title,
    description: row.description,
    priority: row.priority,
    status: row.status,
    dueAt: iso(row.due_at),
    remindAt: iso(row.remind_at),
    recurrence: row.recurrence,
    recurrenceSourceId: row.recurrence_source_id,
    requiresProof: row.requires_proof,
    hasCriteria: row.active_criteria_version_id !== null,
    progress: row.verified_progress,
    tagIds: row.tag_ids ?? [],
    version: row.version,
    completedAt: iso(row.completed_at),
    doneAt: iso(row.done_at),
    archivedAt: iso(row.archived_at),
    createdAt: iso(row.created_at),
    updatedAt: iso(row.updated_at),
  };
}

export async function findTask(client, userId, taskId, { lock = false } = {}) {
  const { rows } = await client.query(
    `select ${taskColumns} from tasks t where t.id = $1 and t.user_id = $2 ${lock ? 'for update of t' : ''}`,
    [taskId, userId],
  );
  return rows[0];
}

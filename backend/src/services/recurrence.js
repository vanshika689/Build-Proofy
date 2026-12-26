import { readVersions } from './criteriaService.js';

// The next occurrence is made once per task, however often it is finished or reopened.
// It keeps the proof setting, and confirmed criteria so it needs no setup again
export function createRecurrence({ criteriaService }) {
  return async function createNextOccurrence(client, taskId) {
    const { rows } = await client.query(
      `insert into tasks (user_id, title, description, priority, category_id, parent_task_id, recurrence,
         recurrence_source_id, due_at, remind_at, requires_proof)
       select t.user_id, t.title, t.description, t.priority, t.category_id, t.parent_task_id, t.recurrence,
         t.id, n.due, n.due - (t.due_at - t.remind_at), t.requires_proof
       from tasks t join profiles p on p.id = t.user_id,
         lateral (select next_due(t.due_at, t.recurrence, p.timezone) as due) n
       where t.id = $1 and t.recurrence is not null and t.due_at is not null
       on conflict (recurrence_source_id) where recurrence_source_id is not null do nothing
       returning id, user_id`,
      [taskId],
    );
    if (!rows.length) return null;
    const { id, user_id: userId } = rows[0];
    await client.query(
      `insert into task_tags (task_id, tag_id, user_id)
       select $2, tag_id, user_id from task_tags where task_id = $1`,
      [taskId, id],
    );
    const [active] = await readVersions(client, userId, taskId, ['confirmed']);
    if (active?.criteria.length) {
      await criteriaService.copyToNextTask(client, userId, id, active.criteria);
    }
    return id;
  };
}

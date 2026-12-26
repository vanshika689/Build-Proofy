import { taskColumns, toTask } from '../db/taskRows.js';

export function createSyncService({ database }) {
  return {
    async changesSince(userId, since, limit) {
      return database.transaction(async (client) => {
        await client.query('set transaction isolation level repeatable read, read only');
        const state = await client.query(
          'select last_change from user_sync_state where user_id = $1',
          [userId],
        );
        const latest = Number(state.rows[0]?.last_change ?? 0);
        // The phone knows more than the server, for example after a database restore
        if (since > latest) return { reset: true, cursor: 0, more: true, ...empty() };

        const { rows: changed } = await client.query(
          `select * from (
             select 'task' as kind, id, change_seq from tasks where user_id = $1 and change_seq > $2
             union all select 'category', id, change_seq from categories where user_id = $1 and change_seq > $2
             union all select 'tag', id, change_seq from tags where user_id = $1 and change_seq > $2
             union all select 'deleted', entity_id, change_seq from sync_tombstones
               where user_id = $1 and change_seq > $2
           ) c order by change_seq limit $3`,
          [userId, since, limit + 1],
        );
        const page = changed.slice(0, limit);
        const ids = (kind) => page.filter((row) => row.kind === kind).map((row) => row.id);

        const tasks = await client.query(
          `select ${taskColumns} from tasks t where t.user_id = $1 and t.id = any($2::uuid[]) order by t.change_seq`,
          [userId, ids('task')],
        );
        const categories = await client.query(
          'select id, name, color from categories where user_id = $1 and id = any($2::uuid[])',
          [userId, ids('category')],
        );
        const tags = await client.query(
          'select id, name from tags where user_id = $1 and id = any($2::uuid[])',
          [userId, ids('tag')],
        );
        const deleted = await client.query(
          `select entity_type as "entityType", entity_id as id from sync_tombstones
           where user_id = $1 and entity_id = any($2::uuid[])`,
          [userId, ids('deleted')],
        );
        const more = changed.length > limit;
        return {
          reset: false,
          cursor: more ? Number(page.at(-1).change_seq) : latest,
          more,
          tasks: tasks.rows.map(toTask),
          categories: categories.rows,
          tags: tags.rows,
          deleted: deleted.rows,
        };
      });
    },
  };
}

const empty = () => ({ tasks: [], categories: [], tags: [], deleted: [] });

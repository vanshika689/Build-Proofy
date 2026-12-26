const switches = {
  verification_finished: 'notify_verification',
  evidence_needed: 'notify_verification',
  challenge_ready: 'notify_verification',
  appeal_resolved: 'notify_appeals',
  deadline: 'notify_reminders',
};

export const toNotification = (row) => ({
  id: row.id,
  taskId: row.task_id,
  kind: row.kind,
  title: row.title,
  body: row.body,
  read: row.read_at !== null,
  createdAt: row.created_at,
});

export function createNotificationService({ database, push, logger }) {
  // Saved with the change it reports; the message to the phone follows after the commit
  async function create(client, { userId, taskId, kind, title, body = '', dedupeKey = null }) {
    const { rows } = await client.query(
      `insert into notifications (user_id, task_id, kind, title, body, dedupe_key)
       select $1, $2, $3, $4, $5, $6 from user_preferences
       where user_id = $1 and notifications_enabled and ${switches[kind]}
       on conflict (user_id, dedupe_key) where dedupe_key is not null do nothing
       returning *`,
      [userId, taskId, kind, title, body, dedupeKey],
    );
    return rows[0] ?? null;
  }

  async function deliver(notification) {
    if (!notification || !push.available) return;
    const { rows } = await database.query('select token from device_tokens where user_id = $1', [
      notification.user_id,
    ]);
    for (const { token } of rows) {
      try {
        const result = await push.send(token, notification);
        if (result === 'unregistered') {
          await database.query('delete from device_tokens where token = $1', [token]);
        }
      } catch (error) {
        logger.warn({ err: error }, 'push message was not sent');
      }
    }
  }

  return {
    create,
    deliver,

    async list(userId, before) {
      const { rows } = await database.query(
        `select * from notifications where user_id = $1 and ($2::timestamptz is null or created_at < $2)
         order by created_at desc limit 50`,
        [userId, before ?? null],
      );
      const unread = await database.query(
        'select count(*)::int as count from notifications where user_id = $1 and read_at is null',
        [userId],
      );
      return { notifications: rows.map(toNotification), unread: unread.rows[0].count };
    },

    async markRead(userId, ids) {
      await database.query(
        `update notifications set read_at = now()
         where user_id = $1 and read_at is null and ($2::uuid[] is null or id = any($2::uuid[]))`,
        [userId, ids ?? null],
      );
    },

    // A phone belongs to the account that used it last
    async registerDevice(userId, token) {
      await database.query(
        `insert into device_tokens (user_id, token) values ($1, $2)
         on conflict (token) do update set user_id = excluded.user_id, last_seen_at = now()`,
        [userId, token],
      );
    },

    async removeDevice(userId, token) {
      await database.query('delete from device_tokens where user_id = $1 and token = $2', [
        userId,
        token,
      ]);
    },
  };
}

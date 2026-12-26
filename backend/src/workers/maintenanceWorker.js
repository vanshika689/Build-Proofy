import { recordAudit } from '../services/auditService.js';
import { eraseEvidence } from '../services/evidenceService.js';

// Runs at start and then every few minutes, but only while the server is awake
export function createMaintenanceWorker({
  database,
  storage,
  notifications,
  logger,
  everyMs = 15 * 60_000,
}) {
  let timer;
  let running = Promise.resolve();

  async function removeFiles() {
    const { rows } = await database.query(
      'select storage_path from file_cleanup where run_after <= now() order by run_after limit 100',
    );
    if (!rows.length) return 0;
    const paths = rows.map((row) => row.storage_path);
    try {
      await storage.remove(paths);
    } catch (error) {
      await database.query(
        `update file_cleanup set attempts = attempts + 1,
           run_after = now() + make_interval(mins => least(1440, (5 * 2 ^ least(attempts, 10))::int))
         where storage_path = any($1)`,
        [paths],
      );
      throw error;
    }
    await database.query('delete from file_cleanup where storage_path = any($1)', [paths]);
    return paths.length;
  }

  async function applyRetention() {
    return database.transaction(async (client) => {
      const erased = await eraseEvidence(
        client,
        `e.id in (select old.id from evidence old join user_preferences u on u.user_id = old.user_id
           where old.deleted_at is null and u.evidence_retention_days is not null
             and old.submitted_at < now() - make_interval(days => u.evidence_retention_days) limit 500)`,
        [],
      );
      for (const row of erased) {
        await recordAudit(client, row.user_id, 'evidence', row.id, 'expired');
      }
      return erased.length;
    });
  }

  // The phone reminds before a deadline; this tells the user once when it has passed
  async function reportMissedDeadlines() {
    const { rows } = await database.query(
      `select t.id, t.user_id, t.title, t.due_at from tasks t
       where t.due_at between now() - interval '1 day' and now()
         and t.status not in ('completed', 'done', 'archived', 'verification_queued', 'verifying')
         and t.created_at < t.due_at
         and not exists (select 1 from notifications n where n.user_id = t.user_id
           and n.dedupe_key = 'deadline:' || t.id || ':' || extract(epoch from t.due_at)::bigint)
       order by t.due_at limit 200`,
    );
    for (const task of rows) {
      const notification = await notifications.create(database, {
        userId: task.user_id,
        taskId: task.id,
        kind: 'deadline',
        title: task.title,
        body: 'The deadline has passed. You can still finish it, or choose a new date.',
        dedupeKey: `deadline:${task.id}:${Math.floor(new Date(task.due_at).getTime() / 1000)}`,
      });
      await notifications.deliver(notification);
    }
    return rows.length;
  }

  async function removeOldRecords() {
    await database.query(
      "delete from client_operations where created_at < now() - interval '30 days'",
    );
    await database.query(
      "delete from usage_counters where period < (now() at time zone 'utc')::date - 90",
    );
    await database.query(
      "delete from notifications where created_at < now() - interval '180 days'",
    );
    await database.query(
      "delete from device_tokens where last_seen_at < now() - interval '270 days'",
    );
    await database.query('delete from oauth_states where expires_at < now()');
  }

  async function runOnce() {
    const jobs = { removeFiles, applyRetention, reportMissedDeadlines, removeOldRecords };
    for (const [name, job] of Object.entries(jobs)) {
      try {
        const count = await job();
        if (count) logger.info({ job: name, count }, 'maintenance finished');
      } catch (error) {
        logger.warn({ err: error, job: name }, 'maintenance postponed');
      }
    }
  }

  const run = () => {
    running = running.then(runOnce);
    return running;
  };

  return {
    runOnce: run,
    start() {
      timer = setInterval(run, everyMs);
      timer.unref();
      run();
    },
    async stop() {
      clearInterval(timer);
      await running;
    },
  };
}

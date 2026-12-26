import { nextUtcDay, ServiceUnavailable } from '../utils/errors.js';

export const metrics = {
  verification: 'verification',
  generation: 'criteria_generation',
  inference: 'inference_units',
  browser: 'browser_seconds',
};

export function createUsageService({ database }) {
  // Returns the charged day, or null when the limit is reached
  async function reserve(userId, metric, amount, limit, client = database) {
    const { rows } = await client.query('select reserve_usage($1, $2, $3, $4)::text as period', [
      userId,
      metric,
      amount,
      limit,
    ]);
    return rows[0].period;
  }

  async function settle(userId, metric, period, reserved, actual, client = database) {
    await client.query('select settle_usage($1, $2, $3::date, $4, $5)', [
      userId,
      metric,
      period,
      reserved,
      Math.ceil(actual),
    ]);
  }

  return {
    reserve,
    settle,

    // Runs shared work only while the free allowance lasts, and records what it really used
    async withShared(metric, estimate, limit, work) {
      const reserved = Math.max(1, Math.ceil(estimate));
      const period = await reserve(null, metric, reserved, limit);
      if (!period) {
        throw new ServiceUnavailable('quota', `${metric} allowance is used up`, {
          retryAt: nextUtcDay(),
        });
      }
      // Work whose cost is unknown keeps the full reservation
      let used = reserved;
      try {
        return await work((actual) => {
          used = actual;
        });
      } finally {
        await settle(null, metric, period, reserved, used);
      }
    },

    async usedToday(userId, metric, client = database) {
      const { rows } = await client.query(
        `select used from usage_counters
         where user_id is not distinct from $1 and metric = $2 and period = (now() at time zone 'utc')::date`,
        [userId, metric],
      );
      return Number(rows[0]?.used ?? 0);
    },
  };
}

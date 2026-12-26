export function createHealthController({ database, env, version }) {
  return {
    live(req, res) {
      res.json({ status: 'ok' });
    },

    async ready(req, res) {
      res.set('Cache-Control', 'no-store');
      let databaseReady = true;
      try {
        await database.ping();
      } catch (error) {
        databaseReady = false;
        req.log.warn({ code: error.code }, 'database is not reachable');
      }
      res.status(databaseReady ? 200 : 503).json({
        status: databaseReady ? 'ready' : 'degraded',
        checks: { database: databaseReady ? 'ok' : 'unavailable' },
        version,
        minimumAppBuild: env.MINIMUM_APP_BUILD,
      });
    },
  };
}

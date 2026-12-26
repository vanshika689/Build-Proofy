import { once } from 'node:events';
import { createRequire } from 'node:module';
import { createApp } from './app.js';
import { createServices } from './services/index.js';

const { version } = createRequire(import.meta.url)('../package.json');

export async function startServer({ env, logger, database }) {
  const services = createServices({ env, logger, database });
  const app = createApp({ env, logger, database, version, services });
  const server = app.listen(env.PORT, env.HOST);
  await once(server, 'listening');
  logger.info({ port: server.address().port, version }, 'server started');

  if (env.WORKER_ENABLED) {
    services.worker.start();
    services.maintenance.start();
  }

  // Finish open requests before the process exits
  let stopping;
  const stop = () => {
    stopping ??= (async () => {
      const forced = setTimeout(() => server.closeAllConnections(), 10_000);
      server.closeIdleConnections();
      await new Promise((resolve) => server.close(resolve));
      clearTimeout(forced);
      await services.worker.stop();
      await services.maintenance.stop();
      await database.close();
      logger.info('server stopped');
    })();
    return stopping;
  };
  return { server, stop };
}

export function stopOnSignals(stop, logger) {
  for (const signal of ['SIGTERM', 'SIGINT']) {
    process.once(signal, () => {
      stop().then(
        () => process.exit(0),
        (error) => {
          logger.error({ err: error }, 'shutdown failed');
          process.exit(1);
        },
      );
    });
  }
}

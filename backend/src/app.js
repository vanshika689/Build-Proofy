import { randomUUID } from 'node:crypto';
import express from 'express';
import helmet from 'helmet';
import { pinoHttp } from 'pino-http';
import { createApiController } from './controllers/apiController.js';
import { createHealthController } from './controllers/healthController.js';
import { createPublicPages } from './controllers/publicPages.js';
import { authenticate } from './middleware/authenticate.js';
import { errorHandler, notFound } from './middleware/errorHandler.js';
import { createRateLimiter } from './middleware/rateLimiter.js';
import { createApiRoutes } from './routes/apiRoutes.js';
import { createHealthRoutes } from './routes/healthRoutes.js';
import { createServices } from './services/index.js';

export function createApp({
  env,
  logger,
  database,
  version,
  services = createServices({ env, logger, database }),
}) {
  const app = express();
  app.disable('x-powered-by');
  app.set('trust proxy', env.TRUST_PROXY_HOPS);

  app.use(
    pinoHttp({
      logger,
      genReqId: (req, res) => {
        const id = randomUUID();
        res.setHeader('x-request-id', id);
        return id;
      },
      // Query strings can hold personal data, so only the path is logged
      serializers: {
        req: (req) => ({ id: req.id, method: req.method, path: req.url.split('?')[0] }),
        res: (res) => ({ statusCode: res.statusCode }),
      },
      autoLogging: { ignore: (req) => req.url === '/health' },
    }),
  );
  app.use(helmet());

  const limiter = createRateLimiter(env.RATE_LIMIT_PER_MINUTE);
  const health = createHealthController({ database, env, version });
  app.use('/health', createHealthRoutes(health, limiter));

  app.use(limiter);
  const pages = createPublicPages({ env });
  app.get('/privacy', pages.privacy);
  app.get('/github/callback', pages.githubCallback);

  app.use(express.json({ limit: '200kb' }));
  const signedIn = authenticate({ verifyToken: services.verifyToken, database });
  app.use('/v1', createApiRoutes(createApiController(services), { authenticate: signedIn, env }));
  app.use(notFound);
  app.use(errorHandler);
  return app;
}

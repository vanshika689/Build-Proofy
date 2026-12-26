import { Router } from 'express';

export function createHealthRoutes(controller, limiter) {
  const router = Router();
  router.get('/', controller.live);
  router.get('/ready', limiter, controller.ready);
  return router;
}

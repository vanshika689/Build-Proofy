import { Router } from 'express';
import { requireRecentSignIn } from '../middleware/authenticate.js';
import { createRateLimiter } from '../middleware/rateLimiter.js';
import { createUpload } from '../middleware/upload.js';

export function createApiRoutes(api, { authenticate, env }) {
  const router = Router();
  // Shown before sign-in, so that outdated apps can still find the update
  router.get('/app/release', api.release);

  router.use(authenticate);
  router.use(createRateLimiter(env.RATE_LIMIT_PER_MINUTE, { perUser: true }));
  const costly = createRateLimiter(Math.max(1, Math.ceil(env.RATE_LIMIT_PER_MINUTE / 6)), {
    perUser: true,
  });

  router.get('/me', api.profile);
  router.patch('/me', api.updateProfile);
  router.post('/me/consent', api.setConsent);
  router.post('/me/delete', requireRecentSignIn(), api.deleteAccount);

  router.post('/operations', api.applyOperations);
  router.get('/changes', api.changes);

  router.get('/tasks/:id/overview', api.overview);
  router.get('/tasks/:id/audit', api.audit);
  router.post('/tasks/:id/criteria/generate', costly, api.generateCriteria);
  router.put('/tasks/:id/criteria', api.saveCriteria);
  router.put('/tasks/:id/criteria/draft', api.saveDraft);
  router.delete('/tasks/:id/criteria/draft', api.discardDraft);
  router.post('/tasks/:id/criteria/confirm', api.confirmCriteria);
  router.post('/tasks/:id/evidence', costly, api.addEvidence);
  router.post('/tasks/:id/evidence/file', costly, createUpload(), api.addEvidenceFile);
  router.post('/tasks/:id/verifications', costly, api.submit);

  router.get('/evidence/:id/link', api.evidenceLink);
  router.delete('/evidence/:id', api.deleteEvidence);

  router.get('/verifications/:id', api.job);
  router.post('/verifications/:id/cancel', api.cancelJob);
  router.get('/attempts', api.history);
  router.get('/attempts/:id', api.attempt);
  router.post('/attempts/:id/appeal', costly, api.appeal);

  router.post('/challenges/:id/respond', api.respond);
  router.post('/challenges/:id/skip', api.skipChallenge);

  router.get('/notifications', api.notifications);
  router.post('/notifications/read', api.markRead);
  router.post('/devices', api.registerDevice);
  router.post('/devices/remove', api.removeDevice);

  router.post('/github/start', costly, api.startGithub);
  router.post('/github/finish', costly, api.finishGithub);
  router.delete('/github', api.unlinkGithub);

  router.get('/analytics', api.analytics);
  return router;
}

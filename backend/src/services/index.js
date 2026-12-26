import { createInference } from '../inference/index.js';
import { createAccountAdmin } from '../integrations/accountAdmin.js';
import { createBrowserRunner } from '../integrations/browserRunner.js';
import { createFileStorage } from '../integrations/fileStorage.js';
import { createGithubClient } from '../integrations/githubClient.js';
import { createPushSender } from '../integrations/pushSender.js';
import { createTokenVerifier } from '../middleware/authenticate.js';
import { createVerificationEngine } from '../verification/engine.js';
import { createTextReader } from '../verification/ocr.js';
import { createAddressGuard, createSafeFetch } from '../verification/safeFetch.js';
import { createMaintenanceWorker } from '../workers/maintenanceWorker.js';
import { createVerificationWorker } from '../workers/verificationWorker.js';
import { createAccountService } from './accountService.js';
import { createAnalyticsService } from './analyticsService.js';
import { createChallengeService } from './challengeService.js';
import { createCriteriaService } from './criteriaService.js';
import { createEvidenceService } from './evidenceService.js';
import { createGithubService } from './githubService.js';
import { createNotificationService } from './notificationService.js';
import { createOperationService } from './operationService.js';
import { createReleaseService } from './releaseService.js';
import { createSyncService } from './syncService.js';
import { createUsageService } from './usageService.js';
import { createVerificationService } from './verificationService.js';

// Builds everything once. Tests replace single outside services through "overrides"
export function createServices({ env, logger, database, overrides = {} }) {
  const usage = createUsageService({ database });
  const storage = overrides.storage ?? createFileStorage(env);
  const push = overrides.push ?? createPushSender(env);
  const github = overrides.github ?? createGithubClient(env);
  const accountAdmin = overrides.accountAdmin ?? createAccountAdmin(env);
  const guard = overrides.guard ?? createAddressGuard();
  const safeFetch = overrides.safeFetch ?? createSafeFetch({ guard });
  const browser = overrides.browser ?? createBrowserRunner({ env, usage, logger });
  const inference = createInference({ env, usage, logger, provider: overrides.inferenceProvider });
  const textReader =
    overrides.textReader ??
    createTextReader({
      enabled: env.OCR_ENABLED,
      timeoutMs: env.OCR_TIMEOUT_SECONDS * 1000,
      logger,
    });

  const githubService = createGithubService({ database, env, client: github });
  const notifications = createNotificationService({ database, push, logger });
  const criteria = createCriteriaService({ database, env, usage, inference });
  const engine = createVerificationEngine({
    env,
    database,
    storage,
    textReader,
    inference,
    browser,
    github,
    githubService,
    guard,
    safeFetch,
  });
  const verification = createVerificationService({
    database,
    env,
    usage,
    engine,
    inference,
    onQueued: () => worker.wake(),
  });
  const worker = createVerificationWorker({
    database,
    engine,
    criteriaService: criteria,
    verification,
    notifications,
    usage,
    logger,
  });

  return {
    verifyToken: overrides.verifyToken ?? createTokenVerifier(env),
    usage,
    githubService,
    notifications,
    criteria,
    verification,
    worker,
    maintenance: createMaintenanceWorker({ database, storage, notifications, logger }),
    account: createAccountService({
      database,
      env,
      usage,
      accountAdmin,
      github: githubService,
      // Lets the app hide what this server cannot do
      features: {
        evidenceAnalysis: inference.available,
        browserTests: browser.available,
        github: githubService.available,
        push: push.available,
      },
    }),
    operations: createOperationService({
      database,
      criteriaService: criteria,
      cancelTaskJob: verification.cancelQueued,
    }),
    sync: createSyncService({ database }),
    evidence: createEvidenceService({ database, env, storage, guard, logger }),
    challenges: createChallengeService({ database }),
    analytics: createAnalyticsService({ database }),
    releases: createReleaseService({ env, github, logger }),
  };
}

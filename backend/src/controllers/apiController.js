import { z } from 'zod';
import { profileSchema } from '../services/accountService.js';
import { contentSchema, fileSchema } from '../services/evidenceService.js';
import { AppError } from '../utils/errors.js';
import { completeCriteria, draftSchema, simpleSchema } from '../validators/criteria.js';
import { changesQuerySchema, operationBatchSchema } from '../validators/operations.js';
import { idParam, parse, uuid } from '../validators/parse.js';

const requestKey = z.string().min(8).max(128);
const before = z.object({ before: z.iso.datetime({ offset: true }).optional() });

const bodies = {
  consent: z.strictObject({ granted: z.boolean(), version: z.string().max(20).optional() }),
  deletion: z.strictObject({ confirm: z.literal('DELETE') }),
  confirm: z.strictObject({ versionId: uuid }),
  verification: z.strictObject({ key: requestKey, evidenceIds: z.array(uuid).min(1).max(40) }),
  appeal: z.strictObject({ key: requestKey, reason: z.string().trim().min(10).max(2000) }),
  response: z.strictObject({ response: z.string().trim().min(1).max(4000) }),
  read: z.strictObject({ ids: z.array(uuid).min(1).max(100).optional() }),
  device: z.strictObject({ token: z.string().min(1).max(4096) }),
  githubStart: z.strictObject({ includePrivate: z.boolean().default(false) }),
  githubFinish: z.strictObject({
    code: z.string().min(1).max(256),
    state: z.string().min(1).max(256),
  }),
};

export function createApiController(services) {
  const {
    account,
    operations,
    sync,
    criteria,
    evidence,
    verification,
    challenges,
    notifications,
    githubService,
    analytics,
    releases,
  } = services;

  return {
    release: async (req, res) => res.json({ release: await releases.latest() }),

    profile: async (req, res) => res.json(await account.read(req.userId)),
    updateProfile: async (req, res) =>
      res.json(await account.update(req.userId, parse(profileSchema, req.body))),
    setConsent: async (req, res) =>
      res.json(await account.setConsent(req.userId, parse(bodies.consent, req.body))),
    async deleteAccount(req, res) {
      parse(bodies.deletion, req.body);
      await account.remove(req.userId, req.log);
      services.maintenance?.runOnce();
      res.status(204).end();
    },

    async applyOperations(req, res) {
      const { operations: list } = parse(operationBatchSchema, req.body);
      res.json({ results: await operations.applyBatch(req.userId, list) });
    },
    async changes(req, res) {
      const { since, limit } = parse(changesQuerySchema, req.query);
      res.json(await sync.changesSince(req.userId, since, limit));
    },

    overview: async (req, res) => res.json(await verification.overview(req.userId, idParam(req))),
    audit: async (req, res) =>
      res.json({ entries: await verification.audit(req.userId, idParam(req)) }),

    generateCriteria: async (req, res) =>
      res.json(await criteria.generate(req.userId, idParam(req))),
    saveDraft: async (req, res) =>
      res.json(await criteria.saveDraft(req.userId, idParam(req), parse(draftSchema, req.body))),
    async discardDraft(req, res) {
      await criteria.discardDraft(req.userId, idParam(req));
      res.status(204).end();
    },
    saveCriteria: async (req, res) => {
      const input = parse(simpleSchema, req.body);
      const complete = parse(draftSchema, { criteria: completeCriteria(input.criteria) });
      res.json(await criteria.save(req.userId, idParam(req), complete));
    },
    confirmCriteria: async (req, res) =>
      res.json(
        await criteria.confirm(req.userId, idParam(req), parse(bodies.confirm, req.body).versionId),
      ),

    async addEvidence(req, res) {
      const item = parse(contentSchema, req.body);
      res.status(201).json(await evidence.addContent(req.userId, idParam(req), item));
    },
    async addEvidenceFile(req, res) {
      if (!req.file) throw new AppError(400, 'file_missing', 'The request has no file.');
      const item = parse(fileSchema, { ...req.body });
      res.status(201).json(await evidence.addFile(req.userId, idParam(req), item, req.file));
    },
    evidenceLink: async (req, res) => {
      res.set('Cache-Control', 'no-store');
      res.json(await evidence.link(req.userId, idParam(req)));
    },
    async deleteEvidence(req, res) {
      await evidence.remove(req.userId, idParam(req));
      services.maintenance?.runOnce();
      res.status(204).end();
    },

    async submit(req, res) {
      const request = parse(bodies.verification, req.body);
      res.status(202).json(await verification.submit(req.userId, idParam(req), request));
    },
    job: async (req, res) => res.json(await verification.job(req.userId, idParam(req))),
    cancelJob: async (req, res) => res.json(await verification.cancel(req.userId, idParam(req))),
    async history(req, res) {
      const query = parse(before, req.query);
      res.json({ attempts: await verification.history(req.userId, query.before) });
    },
    attempt: async (req, res) => res.json(await verification.attempt(req.userId, idParam(req))),
    async appeal(req, res) {
      const request = parse(bodies.appeal, req.body);
      res.status(202).json(await verification.appeal(req.userId, idParam(req), request));
    },

    async respond(req, res) {
      const { response } = parse(bodies.response, req.body);
      res.json(await challenges.respond(req.userId, idParam(req), response));
    },
    async skipChallenge(req, res) {
      await challenges.skip(req.userId, idParam(req));
      res.status(204).end();
    },

    async notifications(req, res) {
      res.json(await notifications.list(req.userId, parse(before, req.query).before));
    },
    async markRead(req, res) {
      await notifications.markRead(req.userId, parse(bodies.read, req.body).ids);
      res.status(204).end();
    },
    async registerDevice(req, res) {
      await notifications.registerDevice(req.userId, parse(bodies.device, req.body).token);
      res.status(204).end();
    },
    async removeDevice(req, res) {
      await notifications.removeDevice(req.userId, parse(bodies.device, req.body).token);
      res.status(204).end();
    },

    startGithub: async (req, res) =>
      res.json(await githubService.start(req.userId, parse(bodies.githubStart, req.body))),
    finishGithub: async (req, res) =>
      res.json(await githubService.finish(req.userId, parse(bodies.githubFinish, req.body))),
    async unlinkGithub(req, res) {
      res.json((await githubService.unlink(req.userId)) ?? { revoked: false });
    },

    async analytics(req, res) {
      res.set('Cache-Control', 'no-store');
      res.json(await analytics.summary(req.userId));
    },
  };
}

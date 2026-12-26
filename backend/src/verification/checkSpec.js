import { z } from 'zod';

const label = z.string().trim().min(1).max(80);
const text = z.string().trim().min(1).max(200);

// Automatic checks a criterion can carry. There are no scripts or selectors, only fixed templates
export const checkSpecSchema = z.discriminatedUnion('kind', [
  z.strictObject({ kind: z.literal('text_length'), words: z.number().int().min(1).max(5000) }),
  z.strictObject({ kind: z.literal('website_reachable') }),
  z.strictObject({ kind: z.literal('website_text'), text }),
  z.strictObject({
    kind: z.literal('website_element'),
    element: z.enum(['heading', 'form', 'input', 'button', 'link', 'image', 'navigation', 'table']),
    text: label.optional(),
  }),
  z
    .strictObject({
      kind: z.literal('counter'),
      increment: label.optional(),
      decrement: label.optional(),
      reset: label.optional(),
    })
    .refine((value) => value.increment || value.decrement, 'needs a button to test'),
  z.strictObject({ kind: z.literal('form'), submit: label, expect: text }),
  z.strictObject({ kind: z.literal('navigation'), link: label, expect: text }),
  z.strictObject({ kind: z.literal('input'), button: label.optional() }),
  z.strictObject({ kind: z.literal('responsive') }),
  z.strictObject({
    kind: z.literal('github_commit'),
    linkedAuthor: z.boolean().default(false),
    afterTaskCreated: z.boolean().default(true),
    path: label.optional(),
  }),
  z.strictObject({
    kind: z.literal('github_activity'),
    commits: z.number().int().min(1).max(100),
    linkedAuthor: z.boolean().default(false),
  }),
]);

export const browserChecks = new Set(['counter', 'form', 'navigation', 'input', 'responsive']);
export const pageChecks = new Set(['website_reachable', 'website_text', 'website_element']);
export const githubChecks = new Set(['github_commit', 'github_activity']);

// Evidence a check can work on
export function evidenceTypesForCheck(check) {
  if (browserChecks.has(check.kind) || pageChecks.has(check.kind)) return ['website'];
  if (check.kind === 'github_commit') return ['github_commit'];
  if (check.kind === 'github_activity') return ['github_repository'];
  return ['text', 'document'];
}

import { z } from 'zod';
import { checkSpecSchema, evidenceTypesForCheck } from '../verification/checkSpec.js';

export const evidenceTypes = [
  'screenshot',
  'photo',
  'text',
  'website',
  'github_commit',
  'github_repository',
  'document',
];

export const criterionSchema = z
  .strictObject({
    description: z.string().trim().min(3).max(500),
    weight: z.number().int().min(1).max(100),
    mandatory: z.boolean().default(true),
    evidenceTypes: z.array(z.enum(evidenceTypes)).min(1).max(evidenceTypes.length),
    evidenceHint: z.string().trim().max(300).default(''),
    method: z.enum(['deterministic', 'model', 'hybrid']).default('hybrid'),
    check: checkSpecSchema.nullable().default(null),
  })
  .superRefine((value, ctx) => {
    if (value.method === 'deterministic' && !value.check) {
      ctx.addIssue({
        code: 'custom',
        path: ['check'],
        message: 'is needed for automatic checking',
      });
    }
    if (
      value.check &&
      !evidenceTypesForCheck(value.check).some((type) => value.evidenceTypes.includes(type))
    ) {
      ctx.addIssue({
        code: 'custom',
        path: ['evidenceTypes'],
        message: `must include ${evidenceTypesForCheck(value.check).join(' or ')}`,
      });
    }
  });

export const draftSchema = z.strictObject({
  criteria: z
    .array(criterionSchema)
    .min(1)
    .max(12)
    .refine((items) => items.reduce((sum, item) => sum + item.weight, 0) === 100, {
      message: 'weights must total 100',
    })
    .refine((items) => items.some((item) => item.mandatory), {
      message: 'at least one must be required',
    }),
});

// What the model may propose. Anything outside this form is refused
export const generatedSchema = z.object({
  criteria: z
    .array(
      z.object({
        description: z.string().min(3).max(500),
        weight: z.number().min(1).max(100),
        mandatory: z.boolean(),
        evidenceTypes: z.array(z.enum(evidenceTypes)).min(1),
        evidenceHint: z.string().max(300).default(''),
      }),
    )
    .min(1)
    .max(8),
  suggestedSubtasks: z.array(z.string().max(160)).max(10).default([]),
  clarifyingQuestions: z.array(z.string().max(300)).max(4).default([]),
  suggestedRewrite: z.string().max(500).nullable().default(null),
});

// Scales weights to exactly 100 while keeping every weight at least 1
export function balanceWeights(weights) {
  const total = weights.reduce((sum, weight) => sum + weight, 0);
  const scaled = weights.map((weight) => Math.max(1, Math.floor((weight / total) * 100)));
  let rest = 100 - scaled.reduce((sum, weight) => sum + weight, 0);
  for (let index = 0; rest !== 0; index = (index + 1) % scaled.length) {
    const step = Math.sign(rest);
    if (scaled[index] + step >= 1) {
      scaled[index] += step;
      rest -= step;
    }
  }
  return scaled;
}

// Plain sentences: the server fills in what the person left out
export const simpleSchema = z.strictObject({
  criteria: z
    .array(
      z.strictObject({
        description: z.string().trim().min(3).max(500),
        weight: z.number().int().min(1).max(100).optional(),
        mandatory: z.boolean().default(true),
        evidenceTypes: z.array(z.enum(evidenceTypes)).min(1).max(evidenceTypes.length).optional(),
        evidenceHint: z.string().trim().max(300).default(''),
        method: z.enum(['deterministic', 'model', 'hybrid']).default('hybrid'),
        check: checkSpecSchema.nullable().default(null),
      }),
    )
    .min(1)
    .max(12),
});

const hints = [
  [
    /\b(github|commit|commits|repo|repository|pull request|branch|code)\b/i,
    ['github_commit', 'github_repository'],
  ],
  [
    /\b(website|web ?site|web ?page|page|url|link|deploy|deployed|online|live|app)\b/i,
    ['website', 'screenshot'],
  ],
  [
    /\b(photo|picture|see|visible|clean|room|draw|drawing|built|made|cook|cooked|outside|gym|run)\b/i,
    ['photo'],
  ],
  [/\b(screen|screenshot|shows|display|message|form|error|button|settings)\b/i, ['screenshot']],
  [
    /\b(words|essay|write|written|draft|report|chapter|notes|summary|pages?|read|cite|cites|sources?|conclusion|document|pdf)\b/i,
    ['document', 'text'],
  ],
];

// Every kind stays accepted, so valid evidence is never refused for its kind;
// the likely ones come first because the app offers them first
export function inferEvidenceTypes(description, check) {
  const likely = check ? [...evidenceTypesForCheck(check)] : [];
  for (const [pattern, types] of hints) if (pattern.test(description)) likely.push(...types);
  return [...new Set([...likely, ...evidenceTypes])];
}

export function completeCriteria(items) {
  const given = items.map((item) => item.weight);
  const allGiven = given.every((weight) => weight !== undefined);
  const total = given.reduce((sum, weight) => sum + (weight ?? 0), 0);
  const weights =
    allGiven && total === 100
      ? given
      : balanceWeights(
          allGiven
            ? given
            : given.map((weight) => weight ?? Math.max(1, Math.round(100 / items.length))),
        );
  return items.map((item, index) => ({
    ...item,
    weight: weights[index],
    evidenceTypes: item.evidenceTypes ?? inferEvidenceTypes(item.description, item.check),
  }));
}

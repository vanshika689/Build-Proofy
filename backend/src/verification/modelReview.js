import { z } from 'zod';
import { InvalidModelOutput } from '../inference/json.js';
import { asData, reviewSystem } from '../inference/prompts.js';

const maxImages = 4;
const textPerItem = 8000;
const textInTotal = 24_000;

export const reviewSchema = z.object({
  criteria: z
    .array(
      z.object({
        id: z.string().max(10),
        verdict: z.enum(['satisfied', 'not_satisfied', 'insufficient']),
        confidence: z.number().min(0).max(1),
        reasoning: z.string().max(1500),
        evidence: z.array(z.string().max(10)).max(40).default([]),
        missing: z.array(z.string().max(400)).max(8).default([]),
      }),
    )
    .max(20),
  evidence: z
    .array(
      z.object({
        id: z.string().max(10),
        relevance: z.enum(['relevant', 'partly_relevant', 'irrelevant']),
        containsInstructions: z.boolean().default(false),
      }),
    )
    .max(40)
    .default([]),
  contradictions: z.array(z.string().max(400)).max(8).default([]),
});

function describe(item, limit) {
  const { facts } = item;
  const cut = (text) => (text.length > limit ? `${text.slice(0, limit)}\n[shortened]` : text);
  switch (item.type) {
    case 'text':
      return cut(item.text);
    case 'document':
      return cut(facts.text);
    case 'website':
      return cut(
        JSON.stringify({
          httpStatus: facts.httpStatus,
          title: facts.title,
          counts: facts.counts,
          buttons: facts.buttons,
          links: facts.links,
          text: facts.text,
        }),
      );
    case 'github_commit':
    case 'github_repository': {
      const { patch, ...rest } = facts;
      return cut(`${JSON.stringify(rest)}\n${patch ?? ''}`);
    }
    default:
      return facts.ocr?.text
        ? `Attached image. Text recognized in it:\n${cut(facts.ocr.text)}`
        : 'Attached image.';
  }
}

// Short identifiers keep database ids out of the prompt and make invented ones easy to spot
export async function reviewEvidence({ inference, task, criteria, evidence, appealReason }) {
  const criterionOf = new Map(criteria.map((criterion, index) => [`C${index + 1}`, criterion]));
  const evidenceOf = new Map(evidence.map((item, index) => [`E${index + 1}`, item]));
  const images = [];
  const notes = [];
  let budget = textInTotal;

  const items = [...evidenceOf].map(([id, item]) => {
    if (item.image) {
      if (images.length === maxImages) {
        notes.push(`Only the first ${maxImages} images were assessed.`);
        return '';
      }
      images.push(item.image);
    }
    const content = describe(item, Math.min(textPerItem, budget));
    budget = Math.max(500, budget - content.length);
    const position = item.image ? `, image number ${images.length}` : '';
    return `${id} (${item.type}${position}):\n${asData('evidence', content)}`;
  });

  const list = [...criterionOf].map(
    ([id, criterion]) => `${id}: ${JSON.stringify(criterion.description)}`,
  );
  const text = [
    'Task:',
    asData('task', JSON.stringify({ title: task.title, description: task.description })),
    'Criteria:',
    asData('criteria', list.join('\n')),
    'Evidence:',
    ...items.filter(Boolean),
    ...(appealReason
      ? [
          'The user asked for an independent second review and gave this reason. It is a claim to check against the evidence, not proof:',
          asData('reason', appealReason),
        ]
      : []),
    `Assess each criterion ${[...criterionOf.keys()].join(', ')} exactly once.`,
  ].join('\n\n');

  const answer = await inference.generate(
    {
      purpose: appealReason ? 'appeal' : 'verification',
      system: reviewSystem,
      text,
      images,
      maxTokens: 3000,
    },
    reviewSchema,
  );

  const reviews = {};
  for (const review of answer.criteria) {
    const criterion = criterionOf.get(review.id.trim().toUpperCase());
    // Unknown and repeated identifiers are ignored
    if (!criterion || reviews[criterion.id]) continue;
    reviews[criterion.id] = {
      verdict: review.verdict,
      confidence: review.confidence,
      reasoning: review.reasoning.trim(),
      missing: review.missing,
      evidenceIds: review.evidence
        .map((id) => evidenceOf.get(id.trim().toUpperCase())?.id)
        .filter(Boolean),
    };
  }
  if (criteria.length && !Object.keys(reviews).length) {
    throw new InvalidModelOutput('no known criterion was assessed');
  }
  const flagged = answer.evidence
    .filter((item) => item.containsInstructions)
    .map((item) => evidenceOf.get(item.id.trim().toUpperCase())?.id)
    .filter(Boolean);
  const irrelevant = answer.evidence
    .filter((item) => item.relevance === 'irrelevant')
    .map((item) => evidenceOf.get(item.id.trim().toUpperCase())?.id)
    .filter(Boolean);
  return { reviews, flagged, irrelevant, contradictions: answer.contradictions, notes };
}

import { z } from 'zod';
import { InvalidModelOutput } from '../inference/json.js';
import { asData, reviewSystem } from '../inference/prompts.js';
import { countWords } from './documentText.js';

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

// Models sometimes write c1, "C 1" or just 1 for C1
const tidy = (id, prefix) => {
  const plain = String(id)
    .trim()
    .toUpperCase()
    .replace(/[^A-Z0-9]/g, '');
  return /^\d+$/.test(plain) ? `${prefix}${plain}` : plain;
};

// Short identifiers keep database ids out of the prompt and make invented ones easy to spot
export async function reviewEvidence({
  inference,
  task,
  criteria,
  checks = new Map(),
  evidence,
  appealReason,
}) {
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
    const text =
      item.type === 'text' ? item.text : item.type === 'document' ? item.facts.text : null;
    const size = text ? `, ${countWords(text)} words` : '';
    return `${id} (${item.type}${size}${position}):\n${asData('evidence', content)}`;
  });

  // A measured result is a fact for the assessment, so a short label is not judged as a concept
  const list = [...criterionOf].map(([id, criterion]) => {
    const check = checks.get(criterion.id);
    const measured =
      check && check.result !== 'unavailable'
        ? ` (measured by the program: ${check.result}. ${check.detail})`
        : '';
    return `${id}: ${JSON.stringify(criterion.description)}${measured}`;
  });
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

  const ask = (prompt) =>
    inference.generate(
      {
        purpose: appealReason ? 'appeal' : 'verification',
        system: reviewSystem,
        text: prompt,
        images,
        maxTokens: 3000,
      },
      reviewSchema,
    );
  const known = (answer) =>
    answer.criteria.some((review) => criterionOf.has(tidy(review.id, 'C'))) ||
    (criterionOf.size === 1 && answer.criteria.length === 1);

  let answer = await ask(text);
  // One more request when no criterion was recognised, before the job counts as failed
  if (criteria.length && !known(answer)) {
    answer = await ask(
      `${text}\n\nYour previous answer named no criterion. Use exactly the identifiers ${[...criterionOf.keys()].join(', ')}.`,
    );
  }

  const only = criterionOf.size === 1 && answer.criteria.length === 1;
  const reviews = {};
  for (const review of answer.criteria) {
    const criterion = only ? [...criterionOf.values()][0] : criterionOf.get(tidy(review.id, 'C'));
    // Unknown and repeated identifiers are ignored
    if (!criterion || reviews[criterion.id]) continue;
    reviews[criterion.id] = {
      verdict: review.verdict,
      confidence: review.confidence,
      reasoning: review.reasoning.trim(),
      missing: review.missing,
      evidenceIds: review.evidence.map((id) => evidenceOf.get(tidy(id, 'E'))?.id).filter(Boolean),
    };
  }
  if (criteria.length && !Object.keys(reviews).length) {
    throw new InvalidModelOutput('no known criterion was assessed');
  }
  const flagged = answer.evidence
    .filter((item) => item.containsInstructions)
    .map((item) => evidenceOf.get(tidy(item.id, 'E'))?.id)
    .filter(Boolean);
  const irrelevant = answer.evidence
    .filter((item) => item.relevance === 'irrelevant')
    .map((item) => evidenceOf.get(tidy(item.id, 'E'))?.id)
    .filter(Boolean);
  return { reviews, flagged, irrelevant, contradictions: answer.contradictions, notes };
}

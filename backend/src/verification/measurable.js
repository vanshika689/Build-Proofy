// Word counts written as a point. The count is a constraint the program measures; the content
// is still assessed against the task, unless the user chose that the check decides alone
const number = String.raw`(\d{1,4})`;
const words = String.raw`words?`;
const lead = String.raw`(?:(?:the\s+)?(?:text|answer|summary|essay|response|evidence|it)\s+)?(?:(?:must|should)\s+(?:have|contain|be)\s+|(?:has|have|contains|is)\s+|with\s+)?`;
const tail = String.raw`(?:\s+long)?\s*[.!]?`;

const patterns = [
  [
    String.raw`(?:between|from)\s+${number}\s+(?:and|to)\s+${number}\s+${words}`,
    (a, b) => ({ min: a, max: b }),
  ],
  [String.raw`${number}\s*(?:-|–|to)\s*${number}\s+${words}`, (a, b) => ({ min: a, max: b })],
  [
    String.raw`(?:at\s+least|minimum(?:\s+of)?|min\.?|no\s+fewer\s+than|not\s+less\s+than|more\s+than)\s+${number}\s+${words}`,
    (a, _, text) => ({ min: /more\s+than/i.test(text) ? a + 1 : a }),
  ],
  [String.raw`${number}\s*(?:\+|or\s+more)\s+${words}`, (a) => ({ min: a })],
  [String.raw`${number}\s+${words}\s+(?:or\s+more|minimum|at\s+least)`, (a) => ({ min: a })],
  [
    String.raw`(?:at\s+most|maximum(?:\s+of)?|max\.?|no\s+more\s+than|not\s+more\s+than|up\s+to|fewer\s+than|less\s+than)\s+${number}\s+${words}`,
    (a, _, text) => ({ max: /(?:fewer|less)\s+than/i.test(text) ? a - 1 : a }),
  ],
  [
    String.raw`${number}\s+${words}\s+(?:or\s+(?:fewer|less)|maximum|at\s+most)`,
    (a) => ({ max: a }),
  ],
].map(([body, read]) => [new RegExp(String.raw`^\s*${lead}${body}${tail}\s*$`, 'i'), read]);

// Returns { min, max } when the whole point is a word count, otherwise null
export function wordCountRule(description) {
  if (typeof description !== 'string' || description.length > 120) return null;
  for (const [pattern, read] of patterns) {
    const match = description.match(pattern);
    if (!match) continue;
    const rule = read(Number(match[1]), match[2] && Number(match[2]), description);
    const min = rule.min ?? null;
    const max = rule.max ?? null;
    if ((min !== null && min < 1) || (max !== null && max < 1)) return null;
    if (min !== null && max !== null && min > max) return null;
    return { min, max };
  }
  return null;
}

export function describeWordCount({ min, max }) {
  if (min && max) return `${min} to ${max} words`;
  return min ? `at least ${min} words` : `at most ${max} words`;
}

// A point that states a word count, without a check of its own, gets it as a measured
// constraint. Its method is kept, so its content is still assessed
export function withMeasuredRules(criteria) {
  return criteria.map((criterion) => {
    if (criterion.check) return criterion;
    const rule = wordCountRule(criterion.description);
    if (!rule) return criterion;
    return {
      ...criterion,
      check: { kind: 'text_length', words: rule.min ?? 0, maxWords: rule.max ?? undefined },
    };
  });
}

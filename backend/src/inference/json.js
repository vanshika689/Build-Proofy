import { z } from 'zod';

export class InvalidModelOutput extends Error {
  constructor(message) {
    super(message);
    this.name = 'InvalidModelOutput';
  }
}

// Models sometimes wrap JSON in text or code fences, even when asked not to
export function extractJson(text) {
  if (text !== null && typeof text === 'object') return text;
  const value = String(text ?? '').trim();
  const fenced = /```(?:json)?\s*([\s\S]*?)```/.exec(value)?.[1];
  for (const candidate of [
    value,
    fenced,
    value.slice(value.indexOf('{'), value.lastIndexOf('}') + 1),
  ]) {
    if (!candidate) continue;
    try {
      const parsed = JSON.parse(candidate);
      if (parsed !== null && typeof parsed === 'object') return parsed;
    } catch {
      // Try the next form
    }
  }
  throw new InvalidModelOutput('the answer is not JSON');
}

export function validateOutput(schema, text) {
  const result = schema.safeParse(extractJson(text));
  if (result.success) return result.data;
  const problems = result.error.issues
    .slice(0, 5)
    .map((issue) => `${issue.path.join('.')}: ${issue.message}`);
  throw new InvalidModelOutput(`the answer has the wrong form: ${problems.join('; ')}`);
}

export const toJsonSchema = (schema) => {
  const { $schema, ...rest } = z.toJSONSchema(schema, { io: 'input' });
  void $schema;
  return rest;
};

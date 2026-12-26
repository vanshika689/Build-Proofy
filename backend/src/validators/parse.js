import { z } from 'zod';
import { AppError } from '../utils/errors.js';

export function parse(schema, value) {
  const result = schema.safeParse(value ?? {});
  if (result.success) return result.data;
  throw new AppError(
    400,
    'invalid_input',
    'Some values are not valid.',
    result.error.issues.slice(0, 20).map((issue) => ({
      field: issue.path.join('.'),
      problem: issue.message,
    })),
  );
}

export const uuid = z.uuid();
export const idParam = (req, name = 'id') => parse(z.object({ [name]: uuid }), req.params)[name];

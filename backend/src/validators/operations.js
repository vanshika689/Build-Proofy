import { z } from 'zod';

const uuid = z.uuid();
const date = z.iso.datetime({ offset: true });
const title = z.string().trim().min(1).max(160);
const name = (max) => z.string().trim().min(1).max(max);
const color = z.string().regex(/^#[0-9A-Fa-f]{6}$/);

export const taskFields = {
  title,
  description: z.string().max(5000),
  priority: z.enum(['low', 'medium', 'high', 'urgent']),
  dueAt: date.nullable(),
  remindAt: date.nullable(),
  recurrence: z.enum(['daily', 'weekdays', 'weekly', 'monthly']).nullable(),
  categoryId: uuid.nullable(),
  parentTaskId: uuid.nullable(),
  tagIds: z.array(uuid).max(20),
  requiresProof: z.boolean(),
};

// Each change carries the value it was based on, so edits to other fields can be merged
const changes = z
  .strictObject(
    Object.fromEntries(
      Object.entries(taskFields).map(([field, type]) => [
        field,
        z.strictObject({ from: type, to: type }).optional(),
      ]),
    ),
  )
  .refine((value) => Object.keys(value).length > 0, 'has no changes');

const operation = (type, payload) =>
  z.strictObject({ operationId: uuid, type: z.literal(type), entityId: uuid, ...payload });

export const operationSchema = z.discriminatedUnion('type', [
  operation('task.create', {
    data: z.strictObject({
      title,
      description: taskFields.description.default(''),
      priority: taskFields.priority.default('medium'),
      dueAt: taskFields.dueAt.default(null),
      remindAt: taskFields.remindAt.default(null),
      recurrence: taskFields.recurrence.default(null),
      categoryId: taskFields.categoryId.default(null),
      parentTaskId: taskFields.parentTaskId.default(null),
      tagIds: taskFields.tagIds.default([]),
      requiresProof: taskFields.requiresProof.default(false),
    }),
  }),
  operation('task.update', { changes }),
  operation('task.status', {
    status: z.enum([
      'pending',
      'in_progress',
      'awaiting_evidence',
      'archived',
      'restored',
      'done',
      'reopened',
    ]),
  }),
  operation('task.delete', {}),
  operation('category.create', { data: z.strictObject({ name: name(40), color }) }),
  operation('category.update', { data: z.strictObject({ name: name(40), color }) }),
  operation('category.delete', {}),
  operation('tag.create', { data: z.strictObject({ name: name(30) }) }),
  operation('tag.delete', {}),
]);

export const operationBatchSchema = z.strictObject({
  operations: z.array(z.unknown()).min(1).max(50),
});

export const changesQuerySchema = z.object({
  since: z.coerce.number().int().min(0).default(0),
  limit: z.coerce.number().int().min(1).max(500).default(200),
});

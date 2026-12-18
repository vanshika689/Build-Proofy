import { z } from 'zod';
import { isPublicHost } from '../utils/publicHost.js';

const wholeNumber = (min, max = Number.MAX_SAFE_INTEGER) =>
  z
    .string()
    .regex(/^\d{1,15}$/, 'must be a whole number')
    .transform(Number)
    .pipe(z.number().min(min).max(max));

const flag = (fallback) =>
  z
    .enum(['true', 'false'])
    .default(String(fallback))
    .transform((value) => value === 'true');

const schema = z
  .object({
    NODE_ENV: z.enum(['development', 'test', 'production']).default('development'),
    HOST: z.string().default('0.0.0.0'),
    PORT: wholeNumber(0, 65535).default(8080),
    LOG_LEVEL: z.enum(['fatal', 'error', 'warn', 'info', 'debug', 'silent']).default('info'),
    DATABASE_URL: z.url({ protocol: /^postgres(ql)?$/ }),
    DATABASE_SSL: z.enum(['disable', 'verify']).default('verify'),
    DATABASE_CA_CERT: z.string().optional(),
    DATABASE_POOL_MAX: wholeNumber(1, 15).default(5),
    RATE_LIMIT_PER_MINUTE: wholeNumber(1).default(120),
    TRUST_PROXY_HOPS: wholeNumber(0, 5).default(0),
    MINIMUM_APP_BUILD: wholeNumber(1).default(1),
    // Public address of this server, used for account linking redirects
    PUBLIC_URL: z.url({ protocol: /^https?$/ }).optional(),

    SUPABASE_URL: z.url({ protocol: /^https?$/ }).optional(),
    SUPABASE_SERVICE_KEY: z.string().min(20).optional(),

    INFERENCE_PROVIDER: z.enum(['none', 'cloudflare', 'ollama']).default('none'),
    INFERENCE_MODEL: z.string().default('@cf/google/gemma-4-26b-a4b-it'),
    INFERENCE_TIMEOUT_SECONDS: wholeNumber(5, 300).default(120),
    INFERENCE_INPUT_UNITS_PER_MILLION: wholeNumber(0).default(9091),
    INFERENCE_OUTPUT_UNITS_PER_MILLION: wholeNumber(0).default(27273),
    CLOUDFLARE_ACCOUNT_ID: z
      .string()
      .regex(/^[0-9a-f]{32}$/, 'must be 32 hexadecimal characters')
      .optional(),
    CLOUDFLARE_API_TOKEN: z.string().min(20).optional(),
    OLLAMA_URL: z.url().default('http://127.0.0.1:11434'),

    BROWSER_PROVIDER: z.enum(['none', 'cloudflare', 'local']).default('none'),

    GITHUB_CLIENT_ID: z.string().optional(),
    GITHUB_CLIENT_SECRET: z.string().optional(),
    TOKEN_ENCRYPTION_KEY: z
      .string()
      .regex(/^[A-Za-z0-9+/]{43}=$/, 'must be 32 random bytes written as base64')
      .optional(),
    FIREBASE_SERVICE_ACCOUNT: z.string().optional(),
    RELEASE_REPOSITORY: z
      .string()
      .regex(/^[\w.-]+\/[\w.-]+$/, 'must look like owner/name')
      .optional(),

    // Shown in the privacy policy
    SUPPORT_CONTACT: z.string().max(200).optional(),

    WORKER_ENABLED: flag(true),
    OCR_ENABLED: flag(true),
    OCR_TIMEOUT_SECONDS: wholeNumber(5, 300).default(60),
    IMAGE_SIMILARITY_DISTANCE: wholeNumber(0, 32).default(6),

    // Daily limits and shared allowances. The shared ones stay below the free allowances
    LIMIT_VERIFICATIONS_PER_DAY: wholeNumber(0).default(5),
    LIMIT_GENERATIONS_PER_DAY: wholeNumber(0).default(10),
    LIMIT_STORAGE_MB: wholeNumber(1).default(50),
    LIMIT_TOTAL_STORAGE_MB: wholeNumber(1).default(800),
    LIMIT_INFERENCE_UNITS_PER_DAY: wholeNumber(0).default(8000),
    LIMIT_BROWSER_SECONDS_PER_DAY: wholeNumber(0).default(480),

    // Set by the hosting service itself
    RENDER: z.string().optional(),
  })
  .superRefine((env, ctx) => {
    const needs = (condition, reason, ...settings) => {
      for (const setting of settings) {
        if (condition && !env[setting])
          ctx.addIssue({ code: 'custom', path: [setting], message: `is needed ${reason}` });
      }
    };
    needs(
      env.INFERENCE_PROVIDER === 'cloudflare' || env.BROWSER_PROVIDER === 'cloudflare',
      'for the Cloudflare services',
      'CLOUDFLARE_ACCOUNT_ID',
      'CLOUDFLARE_API_TOKEN',
    );
    needs(
      env.GITHUB_CLIENT_ID || env.GITHUB_CLIENT_SECRET,
      'for GitHub linking',
      'GITHUB_CLIENT_ID',
      'GITHUB_CLIENT_SECRET',
      'TOKEN_ENCRYPTION_KEY',
      'PUBLIC_URL',
    );
    needs(env.SUPABASE_URL, 'with SUPABASE_URL', 'SUPABASE_SERVICE_KEY');

    const refuse = (setting, message) =>
      ctx.addIssue({ code: 'custom', path: [setting], message: `${message} in production` });

    if (env.NODE_ENV !== 'production') {
      if (env.RENDER)
        ctx.addIssue({
          code: 'custom',
          path: ['NODE_ENV'],
          message: 'must be "production" when hosted',
        });
      return;
    }
    if (env.DATABASE_SSL === 'disable') refuse('DATABASE_SSL', 'must be "verify"');
    if (!isPublicHost(new URL(env.DATABASE_URL).hostname)) {
      refuse('DATABASE_URL', 'must be a public host');
    }
    if (['localhost', '127.0.0.1', '::1'].includes(env.HOST)) {
      refuse('HOST', 'must accept outside connections');
    }
    if (!env.SUPABASE_URL) refuse('SUPABASE_URL', 'is needed');
    for (const setting of ['SUPABASE_URL', 'PUBLIC_URL']) {
      if (!env[setting]) continue;
      const url = new URL(env[setting]);
      if (url.protocol !== 'https:' || !isPublicHost(url.hostname)) {
        refuse(setting, 'must be a public https address');
      }
    }
    if (env.INFERENCE_PROVIDER === 'ollama') refuse('INFERENCE_PROVIDER', 'cannot be local');
    if (env.BROWSER_PROVIDER === 'local') refuse('BROWSER_PROVIDER', 'cannot be local');
    if (env.PORT === 0) refuse('PORT', 'must be a fixed port');
    // Without this, every user behind the proxy would share one rate limit
    if (env.TRUST_PROXY_HOPS === 0) refuse('TRUST_PROXY_HOPS', 'must be at least 1');
  });

function withoutBlanks(source) {
  return Object.fromEntries(
    Object.entries(source)
      .map(([name, value]) => [name, value?.trim()])
      .filter(([, value]) => value),
  );
}

// Error messages name the setting but never include its value
export function loadEnv(source = process.env) {
  const result = schema.safeParse(withoutBlanks(source));
  if (!result.success) {
    const details = result.error.issues
      .map((issue) => `  ${issue.path.join('.')}: ${issue.message}`)
      .join('\n');
    throw new Error(`Invalid environment settings:\n${details}`);
  }
  return Object.freeze(result.data);
}

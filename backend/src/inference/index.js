import { ServiceUnavailable } from '../utils/errors.js';
import { metrics } from '../services/usageService.js';
import { createCloudflareProvider } from './cloudflare.js';
import { InvalidModelOutput, toJsonSchema, validateOutput } from './json.js';
import { createOllamaProvider } from './ollama.js';

const providers = { cloudflare: createCloudflareProvider, ollama: createOllamaProvider };
const tokensPerImage = 1200;

export function createInference({ env, usage, logger, provider }) {
  const active = provider ?? providers[env.INFERENCE_PROVIDER]?.(env);

  const units = (input, output) =>
    (input * env.INFERENCE_INPUT_UNITS_PER_MILLION +
      output * env.INFERENCE_OUTPUT_UNITS_PER_MILLION) /
    1_000_000;

  async function ask(request, schema) {
    const jsonSchema = toJsonSchema(schema);
    const length = request.system.length + request.text.length + JSON.stringify(jsonSchema).length;
    const guessedInput = Math.ceil(length / 3) + (request.images?.length ?? 0) * tokensPerImage;
    const started = Date.now();
    return usage.withShared(
      metrics.inference,
      units(guessedInput, request.maxTokens),
      env.LIMIT_INFERENCE_UNITS_PER_DAY,
      async (settle) => {
        let reply;
        try {
          reply = await active.complete({ ...request, jsonSchema });
        } catch (error) {
          // A refused request costs nothing; after a timeout the cost is unknown
          if (error instanceof ServiceUnavailable && !error.cause) settle(0);
          throw error;
        }
        const used = units(
          reply.inputTokens ?? guessedInput,
          reply.outputTokens ?? request.maxTokens,
        );
        settle(used);
        logger.info(
          {
            purpose: request.purpose,
            inputCount: reply.inputTokens,
            outputCount: reply.outputTokens,
            units: Math.ceil(used),
            ms: Date.now() - started,
          },
          'model request finished',
        );
        return validateOutput(schema, reply.output);
      },
    );
  }

  return {
    available: Boolean(active),
    provider: active?.name ?? null,
    model: active?.model ?? null,

    // Answers must match the schema; one repeat is allowed when they do not
    async generate(request, schema) {
      if (!active) {
        throw new ServiceUnavailable('provider_unavailable', 'no model is configured', {
          retryAt: new Date(Date.now() + 60 * 60_000),
        });
      }
      try {
        return await ask(request, schema);
      } catch (error) {
        if (!(error instanceof InvalidModelOutput)) throw error;
        logger.warn({ purpose: request.purpose, problem: error.message }, 'model answer refused');
        return ask(
          {
            ...request,
            text: `${request.text}\n\nYour previous answer was refused because ${error.message}. Answer again with valid JSON only.`,
          },
          schema,
        );
      }
    },
  };
}

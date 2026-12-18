import { defineConfig } from 'vitest/config';

export default defineConfig({
  test: {
    // Each file starts its own database, so too many at once only slow each other down
    maxWorkers: 4,
    include: ['tests/**/*.test.js'],
    testTimeout: 20_000,
    hookTimeout: 60_000,
  },
});

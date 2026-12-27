import { describe, expect, it } from 'vitest';
import { withMeasuredRules, wordCountRule } from '../../src/verification/measurable.js';

describe('word counts written as a point', () => {
  it('are recognised when the point is only a count', () => {
    expect(wordCountRule('At least 20 words')).toEqual({ min: 20, max: null });
    expect(wordCountRule('Minimum 20 words.')).toEqual({ min: 20, max: null });
    expect(wordCountRule('min 20 words')).toEqual({ min: 20, max: null });
    expect(wordCountRule('The text has at least 50 words')).toEqual({ min: 50, max: null });
    expect(wordCountRule('It must have 100 words or more')).toEqual({ min: 100, max: null });
    expect(wordCountRule('More than 10 words')).toEqual({ min: 11, max: null });
    expect(wordCountRule('No more than 300 words')).toEqual({ min: null, max: 300 });
    expect(wordCountRule('Fewer than 50 words')).toEqual({ min: null, max: 49 });
    expect(wordCountRule('Between 100 and 200 words')).toEqual({ min: 100, max: 200 });
    expect(wordCountRule('150-250 words long')).toEqual({ min: 150, max: 250 });
  });

  it('are left to the assessment when the point asks for more', () => {
    for (const text of [
      'A summary of chapter 1 with at least 200 words',
      'At least 20 words about photosynthesis',
      'Min',
      'Write 3 examples',
      'Between 200 and 100 words',
      '0 words or more',
    ]) {
      expect(wordCountRule(text), text).toBeNull();
    }
  });

  it('become a measured constraint only for points without a check of their own', () => {
    const own = {
      description: 'At least 5 words',
      method: 'hybrid',
      check: { kind: 'text_length', words: 9 },
    };
    const [plain, kept, other] = withMeasuredRules([
      { description: 'At most 30 words', method: 'hybrid' },
      own,
      { description: 'Explains the idea', method: 'hybrid' },
    ]);
    // The content is still assessed
    expect(plain).toMatchObject({
      method: 'hybrid',
      check: { kind: 'text_length', words: 0, maxWords: 30 },
    });
    expect(kept).toBe(own);
    expect(other.method).toBe('hybrid');
  });
});

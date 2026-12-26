// Documented in docs/VERIFICATION.md. Everything here is plain rules: no model output can skip them
export const passConfidence = 0.7;
export const reusedPassConfidence = 0.85;
export const failConfidence = 0.6;

const unique = (items) => [...new Set(items)];

function assess(criterion, { check, review, usable, suspicious, reused }) {
  const missing = unique(review?.missing ?? []);
  const result = (verdict, basis, reasoning, extra = {}) => ({
    criterionId: criterion.id,
    verdict,
    basis,
    reasoning,
    confidence: null,
    missing: verdict === 'passed' ? [] : missing,
    evidenceIds: [],
    ...extra,
  });

  if (!usable.length) {
    return result('uncertain', 'no_evidence', 'No suitable evidence was submitted for this.', {
      missing: [criterion.evidenceHint || `Submit: ${criterion.evidenceTypes.join(', ')}.`],
    });
  }
  const checked = check && check.result !== 'unavailable' ? check : null;

  if (criterion.method === 'deterministic') {
    if (!checked) {
      return result('uncertain', 'verified_fact', check?.detail ?? 'The check could not run.');
    }
    return result(checked.result, 'verified_fact', checked.detail, {
      confidence: 1,
      evidenceIds: check.evidenceIds,
    });
  }

  // A definite failed check cannot be outvoted by an assessment
  if (checked?.result === 'failed') {
    return result('failed', 'verified_fact', checked.detail, {
      confidence: 1,
      evidenceIds: check.evidenceIds,
    });
  }
  if (!review) {
    return result('uncertain', 'model_assessment', 'This requirement was not assessed.');
  }
  const cited = review.evidenceIds.filter((id) => usable.includes(id));
  const assessment = { confidence: review.confidence, evidenceIds: cited };

  if (review.verdict === 'not_satisfied' && review.confidence >= failConfidence) {
    // The check and the assessment disagree
    if (checked) return result('uncertain', 'combined', review.reasoning, assessment);
    return result('failed', 'model_assessment', review.reasoning, assessment);
  }
  if (review.verdict === 'satisfied') {
    const trusted = cited.filter((id) => !suspicious.has(id));
    if (!cited.length) {
      return result('uncertain', 'model_assessment', 'The assessment names no evidence for this.', {
        confidence: review.confidence,
      });
    }
    if (!trusted.length) {
      return result(
        'uncertain',
        'model_assessment',
        'The evidence contains text addressed to the verification, so it was not relied on.',
        assessment,
      );
    }
    // An interaction that could not be tested is never replaced by an impression
    if (check && !checked) return result('uncertain', 'combined', check.detail, assessment);
    const needed = trusted.every((id) => reused.has(id)) ? reusedPassConfidence : passConfidence;
    if (review.confidence >= needed) {
      return result('passed', checked ? 'combined' : 'model_assessment', review.reasoning, {
        ...assessment,
        evidenceIds: trusted,
      });
    }
  }
  return result(
    'uncertain',
    checked ? 'combined' : 'model_assessment',
    review.reasoning,
    assessment,
  );
}

/**
 * criteria: confirmed criteria
 * evidence: [{ id, type, usable, suspicious, reused }]
 * checks: Map(criterionId -> { result, detail, evidenceIds })
 * reviews: Map(criterionId -> { verdict, confidence, reasoning, missing, evidenceIds })
 * earlier: Map(criterionId -> { evidenceIds, reasoning }) passed before and still valid
 */
export function decide({ criteria, evidence, checks, reviews, earlier = new Map() }) {
  const suspicious = new Set(evidence.filter((item) => item.suspicious).map((item) => item.id));
  const reused = new Set(evidence.filter((item) => item.reused).map((item) => item.id));

  const results = criteria.map((criterion) => {
    const usable = evidence
      .filter((item) => item.usable && criterion.evidenceTypes.includes(item.type))
      .map((item) => item.id);
    const result = assess(criterion, {
      check: checks.get(criterion.id),
      review: reviews.get(criterion.id),
      usable,
      suspicious,
      reused,
    });
    const before = earlier.get(criterion.id);
    // Verified progress stays until new evidence clearly contradicts it
    if (before && result.verdict === 'uncertain') {
      return {
        ...result,
        verdict: 'passed',
        basis: 'carried_over',
        confidence: null,
        reasoning: 'Verified in an earlier attempt, and nothing new contradicts it.',
        missing: [],
        evidenceIds: before.evidenceIds,
      };
    }
    return result;
  });

  const verdictOf = new Map(results.map((result) => [result.criterionId, result]));
  const progress = criteria
    .filter((criterion) => verdictOf.get(criterion.id).verdict === 'passed')
    .reduce((sum, criterion) => sum + criterion.weight, 0);
  const mandatory = criteria
    .filter((criterion) => criterion.mandatory)
    .map((criterion) => verdictOf.get(criterion.id));

  let outcome;
  if (mandatory.length && mandatory.every((result) => result.verdict === 'passed')) {
    outcome = 'accepted';
  } else if (progress > 0) outcome = 'partially_completed';
  else if (mandatory.some((result) => result.verdict === 'failed')) outcome = 'rejected';
  else if (mandatory.some((result) => result.basis === 'no_evidence')) {
    outcome = 'additional_evidence_required';
  } else outcome = 'uncertain';
  return { outcome, progress, results };
}

export const taskStatusFor = {
  accepted: 'completed',
  partially_completed: 'partially_completed',
  rejected: 'rejected',
  uncertain: 'uncertain',
  additional_evidence_required: 'awaiting_evidence',
  infrastructure_error: 'awaiting_evidence',
};

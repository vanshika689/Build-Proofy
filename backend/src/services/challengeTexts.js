// Fixed wording, so a challenge is always safe, optional and free of pressure
const openings = {
  supportive: (n) =>
    `You have made a start, and ${n === 1 ? 'one requirement is' : `${n} requirements are`} still open. That is a normal part of finishing something.`,
  direct: (n) => `${n === 1 ? 'One requirement is' : `${n} requirements are`} not met yet.`,
  humorous: (n) =>
    `So close! ${n === 1 ? 'One requirement is' : `${n} requirements are`} still playing hide and seek.`,
  professional: (n) =>
    `The review found ${n === 1 ? 'one open requirement' : `${n} open requirements`}.`,
};

const prompts = {
  identify_gaps: (item) => `In your own words, what is still missing for "${item}"?`,
  explain_blocker: () =>
    'Is something in the way? Describe the obstacle and one small thing that would help.',
  completion_plan: (item) =>
    `Write one or two concrete next steps for "${item}", and when you would like to do them. Small steps are fine.`,
  extra_evidence: (item) => `What evidence would clearly show that "${item}" is done?`,
};

const shorten = (text) => (text.length > 200 ? `${text.slice(0, 197)}...` : text);

export function writeChallenge({ style, open, attemptNumber }) {
  const kinds = ['identify_gaps', 'extra_evidence', 'completion_plan', 'explain_blocker'];
  const kind = kinds[(attemptNumber - 1) % kinds.length];
  return {
    kind,
    feedback: openings[style](open.length),
    prompt: prompts[kind](shorten(open[0].description)),
  };
}

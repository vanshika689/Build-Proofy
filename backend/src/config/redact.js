const censor = '[redacted]';
const longestText = 10_000;

const secretNames =
  /password|passwd|passcode|secret|token|apikey|authorization|cookie|credential|privatekey|accesskey|signingkey|servicerole|servicekey|serviceaccount|encryptionkey|codeverifier|databaseurl|connectionstring|jwt/;

const secretWords =
  'password|passwd|passcode|secret|token|api[-_]?key|authorization|cookie|private[-_]?key|service[-_]?role|jwt';

const textRules = [
  [/-----BEGIN [A-Z ]{0,40}PRIVATE KEY-----[\s\S]*?(?:-----END [A-Z ]{0,40}-----|$)/g, censor],
  // Everything up to the last @, because a password can contain @ or /
  [/(:\/\/)[^\s"'<>]*@/g, `$1${censor}@`],
  [/\b(Bearer|Basic)\s+[\w.~+/=-]{6,}/gi, `$1 ${censor}`],
  [/\beyJ[\w-]+\.[\w-]+\.[\w-]*/g, censor],
  [/\b(?:gh[a-z]_|github_pat_|sb_secret_|sbp_)\w+/g, censor],
  [
    new RegExp(
      `([\\w-]{0,40}(?:${secretWords})[\\w-]{0,40}["']?\\s{0,5}[=:]\\s{0,5})("[^"]*"|'[^']*'|[^\\s"',;&}]+)`,
      'gi',
    ),
    `$1${censor}`,
  ],
];

export function redactText(text) {
  const shortened = text.length > longestText ? `${text.slice(0, longestText)}...` : text;
  return textRules.reduce((result, [rule, value]) => result.replace(rule, value), shortened);
}

function isSecret(name, value) {
  // Numbers such as token counts are not credentials
  if (value === null || typeof value === 'boolean') return false;
  const plain = name.toLowerCase().replace(/[^a-z0-9]/g, '');
  if (typeof value === 'number' && plain.includes('token')) return false;
  return secretNames.test(plain);
}

function redactValue(value) {
  if (typeof value === 'string') return redactText(value);
  if (Array.isArray(value)) return value.map(redactValue);
  if (value === null || typeof value !== 'object') return value;
  return Object.fromEntries(
    Object.entries(value).map(([name, item]) => [
      name,
      isSecret(name, item) ? censor : redactValue(item),
    ]),
  );
}

// Works on the finished line, so messages, errors and nested objects are all covered
export function redactLine(line) {
  try {
    return `${JSON.stringify(redactValue(JSON.parse(line)))}\n`;
  } catch {
    return `${JSON.stringify({ level: 50, time: Date.now(), msg: 'unreadable log entry removed' })}\n`;
  }
}

import { policyVersion } from '../services/accountService.js';

const escape = (text) =>
  String(text).replace(
    /[&<>"']/g,
    (character) =>
      ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[character],
  );

const page = (title, body, head = '') => `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>${escape(title)} - Build Proof</title>${head}
<style>
body{font:16px/1.6 system-ui,sans-serif;max-width:42rem;margin:0 auto;padding:2rem 1.25rem;color:#141a24;background:#f7f8fa}
h1{font-size:1.9rem;line-height:1.2}h2{font-size:1.15rem;margin-top:2rem}a{color:#2349c5}
.button{display:inline-block;padding:.8rem 1.2rem;border-radius:10px;background:#2349c5;color:#fff;text-decoration:none}
@media(prefers-color-scheme:dark){body{color:#e8ecf3;background:#0f131a}a{color:#9db4ff}.button{background:#9db4ff;color:#0b1b52}}
</style>
</head>
<body>${body}</body>
</html>`;

// The same text is shown inside the app; keep both in step
export const policySections = [
  [
    'What is stored',
    'Your email address, display name, time zone and settings. Your tasks, criteria, evidence, verification results, appeals and answers to challenges. If you link GitHub, your GitHub name, account number and an encrypted access token. If you allow notifications, an identifier of your phone for messages.',
  ],
  [
    'How evidence is analysed',
    'Only after you agree. When you generate criteria, the title and description of the task are sent to a hosted model. When you verify a task, its criteria and the submitted evidence are sent too: text, the content of documents, and smaller copies of images without their metadata. The server also reads image metadata, but never location data. You can withdraw your consent in Settings at any time. Your tasks stay, and analysis stops. Automatic checks, such as counting words or opening a website you submitted, run on the server without the model and need no consent.',
  ],
  [
    'Who processes the data',
    'Supabase stores accounts, the database and files. Render runs the server. Cloudflare runs the hosted model and the browser that tests websites. Google Firebase delivers notifications, which never contain task titles or evidence. GitHub is asked about commits and repositories you submit. Websites you submit receive a visit from the server. These companies may process data outside your country.',
  ],
  [
    'Who can see it',
    'Only you can see your tasks and evidence in the app. Files are private and are opened through links that expire after five minutes. The operator of this service can technically access the database, and uses that only to run and repair it. Nothing is sold or used for advertising.',
  ],
  [
    'How long it is kept',
    'Evidence is deleted after 90 days unless you choose another period in Settings. You can delete single items or your whole account at any time. Written results of earlier verifications stay until you delete the task, and they can describe what the evidence showed. Deleted files can take up to a day to disappear from storage, and provider backups can keep copies for a limited time.',
  ],
  [
    'What not to submit',
    'Do not submit passwords, identity documents, medical or financial records, or pictures of other people without their permission. Only submit websites that you own or are allowed to test.',
  ],
  [
    'Limits of the analysis',
    'An assessment can be wrong. Hashes, metadata and analysis cannot prove that a file is authentic. You can appeal every decision. Nothing in the app has legal or similar effects for you.',
  ],
  ['Age', 'The service is meant for people aged 16 and over.'],
];

export function createPublicPages({ env }) {
  const html = (res, content) => {
    res.set('Cache-Control', 'no-store').type('html').send(content);
  };

  return {
    privacy(req, res) {
      const contact = env.SUPPORT_CONTACT
        ? `<h2>Contact</h2><p>${escape(env.SUPPORT_CONTACT)}</p>`
        : '';
      const sections = policySections
        .map(([title, text]) => `<h2>${escape(title)}</h2><p>${escape(text)}</p>`)
        .join('');
      html(
        res,
        page(
          'Privacy policy',
          `<h1>Privacy policy</h1><p>Version ${policyVersion}</p>${sections}${contact}`,
        ),
      );
    },

    // Hands the answer from GitHub back to the app, where the signed-in user finishes the link
    githubCallback(req, res) {
      const { code, state, error } = req.query;
      const valid = (value) => typeof value === 'string' && /^[\w.~-]{1,256}$/.test(value);
      const target =
        !error && valid(code) && valid(state)
          ? `com.buildproof.app://app/github?${new URLSearchParams({ code, state })}`
          : 'com.buildproof.app://app/github?cancelled=1';
      const link = escape(target);
      res.set('Referrer-Policy', 'no-referrer');
      html(
        res,
        page(
          'Return to the app',
          `<h1>Almost done</h1><p>Return to Build Proof to finish linking your GitHub account.</p><p><a class="button" href="${link}">Open Build Proof</a></p>`,
          `\n<meta http-equiv="refresh" content="0;url=${link}">`,
        ),
      );
    },
  };
}

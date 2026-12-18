import { isIP } from 'node:net';

const localSuffixes = [
  'local',
  'localhost',
  'localdomain',
  'internal',
  'intranet',
  'private',
  'lan',
  'home',
  'corp',
  'home.arpa',
  'test',
  'invalid',
];

// Services that expose or point to a computer on a private network
const tunnelSuffixes = [
  'trycloudflare.com',
  'ngrok.io',
  'ngrok.app',
  'ngrok.dev',
  'ngrok-free.app',
  'ngrok-free.dev',
  'loca.lt',
  'localtunnel.me',
  'localhost.run',
  'lhr.life',
  'serveo.net',
  'pinggy.io',
  'pinggy.link',
  'bore.pub',
  'devtunnels.ms',
  'ts.net',
  'nip.io',
  'sslip.io',
  'xip.io',
  'lvh.me',
  'localtest.me',
];

// Accepts only named public hosts. The app has the same rules in app_config.dart
export function isPublicHost(host) {
  const name = host.toLowerCase();
  if (isIP(name.replace(/^\[|\]$/g, ''))) return false;
  if (!/^([a-z0-9_-]+\.)+[a-z][a-z0-9-]*$/.test(name)) return false;
  return ![...localSuffixes, ...tunnelSuffixes].some((suffix) => `.${name}`.endsWith(`.${suffix}`));
}

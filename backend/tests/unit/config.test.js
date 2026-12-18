import { Writable } from 'node:stream';
import pg from 'pg';
import { describe, expect, it } from 'vitest';
import { loadEnv } from '../../src/config/env.js';
import { createLogger } from '../../src/config/logger.js';
import { connectionOptions } from '../../src/db/database.js';

const valid = { DATABASE_URL: 'postgresql://user:s3cret@db.example.com:5432/postgres' };

describe('environment settings', () => {
  it('applies safe defaults', () => {
    expect(loadEnv(valid)).toMatchObject({
      NODE_ENV: 'development',
      PORT: 8080,
      DATABASE_SSL: 'verify',
    });
  });

  it('names missing settings', () => {
    expect(() => loadEnv({})).toThrow(/DATABASE_URL/);
  });

  it('does not print secret values in errors', () => {
    let message = '';
    try {
      loadEnv({ DATABASE_URL: 'mysql://user:s3cret@host/db' });
    } catch (error) {
      message = error.message;
    }
    expect(message).toContain('DATABASE_URL');
    expect(message).not.toContain('s3cret');
  });

  it('refuses an unencrypted database connection in production', () => {
    const settings = { ...valid, NODE_ENV: 'production', DATABASE_SSL: 'disable' };
    expect(() => loadEnv(settings)).toThrow(/DATABASE_SSL/);
  });
});

describe('production settings', () => {
  const production = {
    ...valid,
    NODE_ENV: 'production',
    TRUST_PROXY_HOPS: '1',
    SUPABASE_URL: 'https://project.supabase.co',
    SUPABASE_SERVICE_KEY: 'service-key-for-tests-only',
  };
  const withHost = (host) => ({
    ...production,
    DATABASE_URL: `postgresql://user:s3cret@${host}:5432/postgres`,
  });

  it.each([
    ['SUPABASE_URL', ''],
    ['SUPABASE_URL', 'http://project.supabase.co'],
    ['SUPABASE_URL', 'https://192.168.1.5'],
    ['SUPABASE_SERVICE_KEY', ''],
    ['PUBLIC_URL', 'https://laptop.local'],
    ['INFERENCE_PROVIDER', 'ollama'],
    ['BROWSER_PROVIDER', 'local'],
  ])('refuse %s set to "%s"', (name, value) => {
    expect(() => loadEnv({ ...production, [name]: value })).toThrow(new RegExp(name));
  });

  it('need credentials for every provider that is turned on', () => {
    expect(() => loadEnv({ ...production, INFERENCE_PROVIDER: 'cloudflare' })).toThrow(
      /CLOUDFLARE_ACCOUNT_ID[\s\S]*CLOUDFLARE_API_TOKEN/,
    );
    expect(() => loadEnv({ ...production, GITHUB_CLIENT_ID: 'id' })).toThrow(
      /GITHUB_CLIENT_SECRET[\s\S]*TOKEN_ENCRYPTION_KEY[\s\S]*PUBLIC_URL/,
    );
  });

  it('accept a hosted database', () => {
    expect(loadEnv(withHost('region.pooler.supabase.com')).NODE_ENV).toBe('production');
  });

  it.each([
    'localhost',
    '127.0.0.1',
    '192.168.1.20',
    '8.8.8.8',
    '[::1]',
    'laptop',
    'laptop.local',
    'db.internal',
    'x.trycloudflare.com',
    '0.tcp.ngrok.io',
    '192.168.1.20.nip.io',
    'LOCALHOST',
    'laptop.local.',
  ])('refuse a database on %s', (host) => {
    expect(() => loadEnv(withHost(host))).toThrow(/DATABASE_URL: must be a public host/);
  });

  it('refuse settings that only suit a local computer', () => {
    expect(() => loadEnv({ ...production, HOST: '127.0.0.1' })).toThrow(/HOST/);
    expect(() => loadEnv({ ...production, PORT: '0' })).toThrow(/PORT/);
    expect(() => loadEnv({ ...production, TRUST_PROXY_HOPS: '0' })).toThrow(/TRUST_PROXY_HOPS/);
  });

  it('cannot be skipped on the hosting service', () => {
    expect(() => loadEnv({ ...valid, RENDER: 'true' })).toThrow(/NODE_ENV/);
  });
});

describe('blank and malformed settings', () => {
  it('treats blank values as missing', () => {
    expect(loadEnv({ ...valid, PORT: '', RATE_LIMIT_PER_MINUTE: ' ', HOST: '' })).toMatchObject({
      PORT: 8080,
      RATE_LIMIT_PER_MINUTE: 120,
      HOST: '0.0.0.0',
    });
    expect(() => loadEnv({ DATABASE_URL: ' ' })).toThrow(/DATABASE_URL/);
  });

  it.each(['0x1F90', '1e3', '80.5', '-1', 'abc'])('refuses %s as a port', (PORT) => {
    expect(() => loadEnv({ ...valid, PORT })).toThrow(/PORT/);
  });
});

describe('database connection', () => {
  it.each(['ssl=false', 'ssl=0', 'sslmode=disable', 'host=127.0.0.1', 'port=1', 'user=x'])(
    'cannot be redirected or unencrypted by "%s" in the address',
    (option) => {
      const env = loadEnv({ DATABASE_URL: `${valid.DATABASE_URL}?${option}` });
      const client = new pg.Client(connectionOptions(env));
      expect(client.connectionParameters).toMatchObject({
        host: 'db.example.com',
        port: 5432,
        user: 'user',
        ssl: { rejectUnauthorized: true },
      });
    },
  );

  it('always verifies the certificate, whatever the URL asks for', () => {
    const env = loadEnv({
      DATABASE_URL: `${valid.DATABASE_URL}?sslmode=no-verify`,
      DATABASE_CA_CERT: 'line1\\nline2',
    });
    const options = connectionOptions(env);
    expect(options.connectionString).not.toContain('sslmode');
    expect(options.ssl).toEqual({ rejectUnauthorized: true, ca: 'line1\nline2' });
  });
});

describe('logger', () => {
  it('removes credentials', () => {
    const lines = [];
    const stream = new Writable({
      write(chunk, encoding, done) {
        lines.push(chunk.toString());
        done();
      },
    });
    createLogger({ stream }).info({
      req: { headers: { authorization: 'Bearer abc123' } },
      user: { token: 'abc123' },
      password: 'abc123',
    });
    expect(lines.join('')).not.toContain('abc123');
    expect(lines.join('')).toContain('[redacted]');
  });
});

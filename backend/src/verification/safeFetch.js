import { lookup as dnsLookup } from 'node:dns/promises';
import http from 'node:http';
import https from 'node:https';
import { createBrotliDecompress, createGunzip, createInflate } from 'node:zlib';
import ipaddr from 'ipaddr.js';
import { isPublicHost } from '../utils/publicHost.js';

export class BlockedAddress extends Error {
  constructor(message) {
    super(message);
    this.name = 'BlockedAddress';
  }
}

export function isPublicAddress(address) {
  try {
    return ipaddr.process(address).range() === 'unicast';
  } catch {
    return false;
  }
}

// Refuses anything that could reach a private network, before any request is sent
export function createAddressGuard({
  resolve = (host) => dnsLookup(host, { all: true, verbatim: true }),
  allowHost = isPublicHost,
  allowAddress = isPublicAddress,
  ports = ['', '80', '443'],
} = {}) {
  function checkUrl(value) {
    let url;
    try {
      url = new URL(value);
    } catch {
      throw new BlockedAddress('This is not a valid web address.');
    }
    if (url.protocol !== 'https:' && url.protocol !== 'http:') {
      throw new BlockedAddress('Only http and https addresses can be checked.');
    }
    if (url.username || url.password) {
      throw new BlockedAddress('Addresses with a user name or password cannot be checked.');
    }
    if (ports && !ports.includes(url.port)) {
      throw new BlockedAddress('Only the standard web ports can be checked.');
    }
    if (!allowHost(url.hostname)) {
      throw new BlockedAddress('Only public websites can be checked.');
    }
    return url;
  }

  // Every address of the name must be public, and the checked one is used for the connection
  async function resolvePublic(url) {
    const addresses = await resolve(url.hostname);
    if (!addresses.length) throw Object.assign(new Error('no address'), { code: 'ENOTFOUND' });
    if (!addresses.every(({ address }) => allowAddress(address))) {
      throw new BlockedAddress('This address leads to a private network.');
    }
    return addresses[0];
  }

  return { checkUrl, resolvePublic };
}

const decoders = { gzip: createGunzip, br: createBrotliDecompress, deflate: createInflate };

export function createSafeFetch({
  guard = createAddressGuard(),
  maxBytes = 2 * 1024 * 1024,
  timeoutMs = 15_000,
  maxRedirects = 4,
} = {}) {
  async function requestOnce(url, signal) {
    const target = await guard.resolvePublic(url);
    return new Promise((resolve, reject) => {
      const onResponse = (response) => {
        const { statusCode, headers } = response;
        if (statusCode >= 300 && statusCode < 400 && headers.location) {
          response.destroy();
          resolve({ redirect: headers.location, status: statusCode });
          return;
        }
        const decoder = decoders[headers['content-encoding']]?.();
        const stream = decoder ? response.pipe(decoder) : response;
        const chunks = [];
        let length = 0;
        let truncated = false;
        const finish = () =>
          resolve({
            status: statusCode,
            contentType: headers['content-type'] ?? '',
            body: Buffer.concat(chunks).toString('utf8'),
            truncated,
          });
        const fail = (error) => (truncated ? undefined : reject(error));
        stream.on('data', (chunk) => {
          if (truncated) return;
          chunks.push(chunk.subarray(0, maxBytes - length));
          length += chunk.length;
          // Counts unpacked data, so a small compressed file cannot fill the memory
          if (length > maxBytes) {
            truncated = true;
            response.destroy();
            finish();
          }
        });
        stream.on('end', finish);
        stream.on('error', fail);
        response.on('error', fail);
      };
      const client = url.protocol === 'https:' ? https : http;
      const options = {
        signal,
        agent: false,
        // The name is not resolved again, so a changing DNS answer has no effect
        lookup: (host, { all }, done) =>
          all ? done(null, [target]) : done(null, target.address, target.family),
        headers: {
          'user-agent': 'BuildProof-Verifier/1.0',
          accept: 'text/html,application/xhtml+xml,text/plain;q=0.8,*/*;q=0.1',
          'accept-encoding': 'gzip, br, deflate',
        },
      };
      client.get(url, options, onResponse).on('error', reject);
    });
  }

  return async function safeFetch(address) {
    const signal = AbortSignal.timeout(timeoutMs);
    const started = Date.now();
    let url = guard.checkUrl(address);
    for (let redirects = 0; ; redirects++) {
      const response = await requestOnce(url, signal);
      if (!response.redirect) {
        return { ...response, url: url.toString(), redirects, ms: Date.now() - started };
      }
      if (redirects === maxRedirects) throw new Error('too many redirects');
      const next = guard.checkUrl(new URL(response.redirect, url).toString());
      if (url.protocol === 'https:' && next.protocol === 'http:') {
        throw new BlockedAddress('This website redirects to an insecure address.');
      }
      url = next;
    }
  };
}

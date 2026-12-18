import { spawn } from 'node:child_process';
import { once } from 'node:events';
import { mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import net from 'node:net';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { checkPortsFree, claimDirectory } from '../../dev/singleInstance.js';

let directory;
let file;
beforeEach(async () => {
  directory = await mkdtemp(path.join(tmpdir(), 'single-instance-'));
  file = path.join(directory, 'running.pid');
});
afterEach(() => rm(directory, { recursive: true, force: true }));

describe('local backend lock', () => {
  it('lets one copy run and frees the lock on release', async () => {
    const release = await claimDirectory(file);
    expect(await readFile(file, 'utf8')).toBe(String(process.pid));
    await release();
    await (
      await claimDirectory(file)
    )();
  });

  it('refuses a second copy while the first one runs', async () => {
    const other = spawn(process.execPath, ['-e', 'setTimeout(() => {}, 30000)']);
    try {
      await once(other, 'spawn');
      await writeFile(file, String(other.pid));
      await expect(claimDirectory(file)).rejects.toThrow(`already running as process ${other.pid}`);
      expect(await readFile(file, 'utf8')).toBe(String(other.pid));
    } finally {
      other.kill();
    }
  });

  it('takes over a lock left by a copy that was ended', async () => {
    const other = spawn(process.execPath, ['-e', '']);
    await once(other, 'exit');
    await writeFile(file, String(other.pid));
    const release = await claimDirectory(file);
    expect(await readFile(file, 'utf8')).toBe(String(process.pid));
    await release();
  });
});

describe('port check', () => {
  for (const host of ['0.0.0.0', '127.0.0.1']) {
    it(`reports a port taken on ${host} and accepts it once free`, async () => {
      const server = net.createServer().listen(0, host);
      await once(server, 'listening');
      const { port } = server.address();
      try {
        await expect(checkPortsFree([port])).rejects.toThrow(`Port ${port} is already in use`);
      } finally {
        server.close();
      }
      await once(server, 'close');
      await expect(checkPortsFree([port])).resolves.toBeUndefined();
    });
  }
});

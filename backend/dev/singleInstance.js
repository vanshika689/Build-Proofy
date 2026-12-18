import { once } from 'node:events';
import { readFile, rm, writeFile } from 'node:fs/promises';
import net from 'node:net';

function isRunning(pid) {
  try {
    process.kill(pid, 0);
    return true;
  } catch (error) {
    return error.code === 'EPERM';
  }
}

// The embedded database has no lock of its own, so two copies would both write to it
export async function claimDirectory(file) {
  for (let attempt = 0; attempt < 2; attempt += 1) {
    try {
      await writeFile(file, String(process.pid), { flag: 'wx' });
      return () => rm(file, { force: true });
    } catch (error) {
      if (error.code !== 'EEXIST') throw error;
      const pid = Number(await readFile(file, 'utf8').catch(() => ''));
      if (pid && pid !== process.pid && isRunning(pid)) {
        throw new Error(
          `The local backend is already running as process ${pid}. Stop it with Ctrl+C in its window first.`,
          { cause: error },
        );
      }
      // Left behind by a copy that was ended without shutting down
      await rm(file, { force: true });
    }
  }
  throw new Error(`Could not claim ${file}.`);
}

async function canListen(port, host) {
  const server = net.createServer();
  try {
    server.listen(port, host);
    await Promise.race([
      once(server, 'listening'),
      once(server, 'error').then(([error]) => Promise.reject(error)),
    ]);
    return true;
  } catch (error) {
    if (error.code === 'EADDRINUSE') return false;
    throw error;
  } finally {
    server.close();
  }
}

// Each address is tried, because on Windows the default one does not see ports taken over IPv4
export async function checkPortsFree(ports) {
  for (const port of ports) {
    for (const host of ['0.0.0.0', '127.0.0.1']) {
      if (!(await canListen(port, host))) {
        throw new Error(`Port ${port} is already in use, probably by another copy of the backend.`);
      }
    }
  }
}

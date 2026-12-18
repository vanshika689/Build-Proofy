import { once } from 'node:events';
import net from 'node:net';
import { PGLiteSocketServer } from '@electric-sql/pglite-socket';

async function freePort() {
  const server = net.createServer().listen(0, '127.0.0.1');
  await once(server, 'listening');
  const { port } = server.address();
  await new Promise((resolve) => server.close(resolve));
  return port;
}

// Serves an embedded database over a real socket, through a proxy that can cut connections
export async function startDatabaseServer(db) {
  const port = await freePort();
  const server = new PGLiteSocketServer({ db, host: '127.0.0.1', port });
  await server.start();

  const open = new Set();
  let connections = 0;
  const proxy = net.createServer((client) => {
    connections += 1;
    const upstream = net.connect(port, '127.0.0.1');
    const pair = { client, upstream };
    open.add(pair);
    const end = () => {
      open.delete(pair);
      client.destroy();
      upstream.destroy();
    };
    for (const socket of [client, upstream]) socket.on('error', end).on('close', end);
    client.pipe(upstream).pipe(client);
  });
  proxy.listen(0, '127.0.0.1');
  await once(proxy, 'listening');

  return {
    url: `postgresql://postgres:postgres@127.0.0.1:${proxy.address().port}/postgres`,
    connections: () => connections,
    cutConnections() {
      for (const { client } of open) client.destroy();
    },
    async stop() {
      for (const { client } of open) client.destroy();
      await new Promise((resolve) => proxy.close(resolve));
      await server.stop();
    },
  };
}

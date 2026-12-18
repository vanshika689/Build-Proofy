import pg from 'pg';

export function sslOptions(env) {
  if (env.DATABASE_SSL === 'disable') return false;
  const ca = env.DATABASE_CA_CERT?.replaceAll('\\n', '\n');
  return { rejectUnauthorized: true, ...(ca ? { ca } : {}) };
}

// Options in the address could replace the checked host or turn encryption off
export function connectionOptions(env) {
  const url = new URL(env.DATABASE_URL);
  url.search = '';
  return { connectionString: url.toString(), ssl: sslOptions(env) };
}

export function createDatabase(env, logger) {
  const pool = new pg.Pool({
    ...connectionOptions(env),
    max: env.DATABASE_POOL_MAX,
    connectionTimeoutMillis: 8000,
    idleTimeoutMillis: 30000,
    query_timeout: 15000,
  });
  pool.on('error', (error) => logger.warn({ code: error.code }, 'idle database connection lost'));

  // The pool's own query method drops the connection after every refused statement
  async function query(text, params) {
    const client = await pool.connect();
    let broken;
    const onError = (error) => {
      broken = error;
    };
    client.on('error', onError);
    try {
      return await client.query(text, params);
    } catch (error) {
      const refused = error instanceof pg.DatabaseError && error.severity === 'ERROR';
      if (!refused) broken ??= error;
      throw error;
    } finally {
      client.release(broken);
      client.off('error', onError);
    }
  }

  return {
    query,
    ping: () => query('select 1'),
    close: () => pool.end(),
    async transaction(work) {
      const client = await pool.connect();
      // An unhandled connection error would stop the whole server
      let broken;
      const onError = (error) => {
        broken = error;
        logger.warn({ code: error.code }, 'database connection lost during a transaction');
      };
      client.on('error', onError);
      try {
        await client.query('begin');
        const result = await work(client);
        await client.query('commit');
        return result;
      } catch (error) {
        await client.query('rollback').catch((rollbackError) => {
          broken ??= rollbackError;
        });
        throw error;
      } finally {
        // Only a connection that could not be rolled back is discarded
        client.release(broken);
        client.off('error', onError);
      }
    },
  };
}

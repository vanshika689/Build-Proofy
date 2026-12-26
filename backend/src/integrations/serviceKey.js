// New secret keys (sb_secret_...) are not tokens: they go only in the apikey header, and the
// hosted gateway then acts with the service role. Legacy service_role keys are signed tokens
// and are also sent as the bearer token, as before.
export function serviceHeaders(key) {
  const isToken = typeof key === 'string' && key.split('.').length === 3;
  return isToken ? { apikey: key, authorization: `Bearer ${key}` } : { apikey: key };
}

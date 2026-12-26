// Details never contain task text or evidence
export function recordAudit(client, userId, entityType, entityId, action, details = {}) {
  return client.query(
    'insert into audit_logs (user_id, entity_type, entity_id, action, details) values ($1, $2, $3, $4, $5)',
    [userId, entityType, entityId, action, JSON.stringify(details)],
  );
}

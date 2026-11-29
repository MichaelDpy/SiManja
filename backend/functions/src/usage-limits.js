import { validateRequestId } from './deletion.js';

export const CALLABLE_RUNTIME_LIMITS = Object.freeze({
  minInstances: 0, maxInstances: 2, concurrency: 10,
  timeoutSeconds: 30, memory: '256MiB',
});

export const USAGE_POLICIES = Object.freeze({
  getAccountDeletionStatus: Object.freeze({ limit: 30, windowMs: 60_000 }),
  requestAccountDeletion: Object.freeze({ limit: 6, windowMs: 60_000 }),
  cancelAccountDeletion: Object.freeze({ limit: 12, windowMs: 60_000 }),
});

export class UsageError extends Error {
  constructor(code, reason, retryAfterMs = null) {
    super(reason);
    this.code = code;
    this.reason = reason;
    this.retryAfterMs = retryAfterMs;
  }
}

export function usagePolicy(operation) {
  const policy = Object.hasOwn(USAGE_POLICIES, operation) && USAGE_POLICIES[operation];
  if (!policy) throw new UsageError('invalid-argument', 'invalid-operation');
  return policy;
}

/** Parse only exact fields; invalid/oversized input never reaches a database. */
export function validateUsageInput(operation, data) {
  usagePolicy(operation);
  const payload = data ?? {};
  if (typeof payload !== 'object' || Array.isArray(payload) ||
      ![Object.prototype, null].includes(Object.getPrototypeOf(payload))) {
    throw new UsageError('invalid-argument', 'invalid-payload');
  }
  const keys = Object.keys(payload);
  if (operation === 'requestAccountDeletion') {
    if (keys.some((key) => key !== 'requestId')) {
      throw new UsageError('invalid-argument', 'invalid-payload');
    }
    validateRequestId(payload.requestId); // Existing 8..64 character contract.
  } else if (keys.length !== 0) {
    throw new UsageError('invalid-argument', 'invalid-payload');
  }
}

function enabled(env, name) {
  const value = env[name];
  if (value === undefined || value === 'true') return true;
  if (value === 'false') return false;
  throw new UsageError('unavailable', 'usage-config-invalid', 60_000);
}

/** Pausing new requests must still allow status reads and safe cancellation. */
export function assertUsageEnabled(operation, env = process.env) {
  usagePolicy(operation);
  if (operation === 'requestAccountDeletion' &&
      !enabled(env, 'SIMANJA_DELETION_REQUESTS_ENABLED')) {
    throw new UsageError('unavailable', 'usage-disabled', 60_000);
  }
}

export function deletionWorkerEnabled(env = process.env) {
  return enabled(env, 'SIMANJA_DELETION_WORKER_ENABLED');
}

/** Fixed UTC windows. At a boundary two adjacent windows can each admit a
 * full allowance; this is not a sliding-window or global spending cap.
 * One document per UID/operation is reused, never one document per request.
 */
export function planUsage(stored, operation, nowMs) {
  const policy = usagePolicy(operation);
  if (!Number.isSafeInteger(nowMs) || nowMs < 0) {
    throw new UsageError('unavailable', 'usage-clock-invalid', 60_000);
  }
  const windowStartMs = Math.floor(nowMs / policy.windowMs) * policy.windowMs;
  if (stored != null && (
    stored.schemaVersion !== 1 || stored.operation !== operation ||
    !Number.isSafeInteger(stored.count) || stored.count < 1 ||
    !Number.isSafeInteger(stored.windowStartMs) || stored.windowStartMs < 0 ||
    stored.windowStartMs % policy.windowMs !== 0 || stored.windowStartMs > windowStartMs
  )) {
    throw new UsageError('unavailable', 'usage-state-invalid', 60_000);
  }
  const count = stored?.windowStartMs === windowStartMs ? stored.count : 0;
  if (count >= policy.limit) {
    throw new UsageError('resource-exhausted', 'usage-rate-limit',
      windowStartMs + policy.windowMs - nowMs);
  }
  return {
    schemaVersion: 1, operation, windowStartMs, count: count + 1,
    expiresAtMs: windowStartMs + 2 * policy.windowMs,
  };
}

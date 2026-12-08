import { validateRequestId } from './deletion.js';

export const CALLABLE_RUNTIME_LIMITS = Object.freeze({
  minInstances: 0, maxInstances: 2, concurrency: 10,
  timeoutSeconds: 30, memory: '256MiB',
});

export const USAGE_POLICIES = Object.freeze({
  getAccountDeletionStatus: Object.freeze({ limit: 30, windowMs: 60_000 }),
  requestAccountDeletion: Object.freeze({ limit: 6, windowMs: 60_000 }),
  cancelAccountDeletion: Object.freeze({ limit: 12, windowMs: 60_000 }),
  // offsetMs = +7 jam (WIB). Indonesia tidak punya DST, jadi offset konstan
  // sudah benar dan tidak butuh Intl/tz database. Sengaja, bukan bug.
  aiChat: Object.freeze({ limit: 20, windowMs: 86_400_000, offsetMs: 25_200_000 }),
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
  } else if (operation === 'aiChat') {
    validateAiChat(payload, keys);
  } else if (keys.length !== 0) {
    throw new UsageError('invalid-argument', 'invalid-payload');
  }
}

const ID = /^[A-Za-z0-9_-]{1,64}$/;
const bad = () => new UsageError('invalid-argument', 'invalid-payload');
const textMax = (max) => (v) => typeof v === 'string' && v.trim().length >= 1 && v.trim().length <= max;
const text1000 = textMax(1000);
// Jawaban AI (history assistant) boleh lebih panjang dari prompt user.
const text4000 = textMax(4000);
const idOk = (v) => typeof v === 'string' && ID.test(v);

/** Kontrak sendAiChatMessage; hasil trim disimpan kembali ke payload. */
function validateAiChat(p, keys) {
  const allowed = ['requestId', 'conversationId', 'prompt', 'disclosureVersion', 'history'];
  if (keys.some((k) => !allowed.includes(k)) || !idOk(p.requestId) || !idOk(p.conversationId) ||
      !text1000(p.prompt) || typeof p.disclosureVersion !== 'string' ||
      p.disclosureVersion.length < 1 || p.disclosureVersion.length > 32 ||
      !Array.isArray(p.history) || p.history.length > 6 ||
      !p.history.every((m) => m && typeof m === 'object' && ['user', 'assistant'].includes(m.role) &&
        (m.role === 'assistant' ? text4000 : text1000)(m.text) && Object.keys(m).length === 2)) throw bad();
  p.prompt = p.prompt.trim();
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
  const off = policy.offsetMs ?? 0;
  const windowStartMs = Math.floor((nowMs + off) / policy.windowMs) * policy.windowMs - off;
  // Dokumen lama (jendela UTC) pada policy ber-offset tetap sah: tak harus
  // selaras & boleh > awal jendela WIB; cukup tidak di masa depan.
  const badWindow = off
    ? stored?.windowStartMs > nowMs
    : stored?.windowStartMs % policy.windowMs !== 0 || stored?.windowStartMs > windowStartMs;
  if (stored != null && (
    stored.schemaVersion !== 1 || stored.operation !== operation ||
    !Number.isSafeInteger(stored.count) || stored.count < 1 ||
    !Number.isSafeInteger(stored.windowStartMs) || stored.windowStartMs < 0 ||
    badWindow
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

import { createHash } from 'node:crypto';
import { callerUid } from './deletion.js';
import {
  UsageError, usagePolicy, planUsage, validateUsageInput, assertUsageEnabled,
} from './usage-limits.js';

export const USAGE_COLLECTION = 'accountUsageLimits';

/** Hashes are pseudonymous, not anonymous. No UID/email/requestId is stored. */
export function usageDocumentId(uid, operation) {
  usagePolicy(operation);
  if (typeof uid !== 'string' || uid.length < 1 || uid.length > 128) {
    throw new UsageError('unauthenticated', 'unauthenticated');
  }
  return createHash('sha256').update(`${operation}\0${uid}`).digest('hex');
}

/** Shared Firestore transaction, safe across processes/instances. A failed
 * quota read/write fails closed. maxAttempts bounds transaction contention;
 * there is no retry loop/sleep and no in-memory bypass for emulator or cloud.
 */
export async function consumeUsage(db, uid, operation, { clock = Date.now } = {}) {
  const ref = db.collection(USAGE_COLLECTION).doc(usageDocumentId(uid, operation));
  try {
    await db.runTransaction(async (tx) => {
      const snapshot = await tx.get(ref);
      const next = planUsage(snapshot.exists ? snapshot.data() : null, operation, clock());
      tx.set(ref, { ...next, expiresAt: new Date(next.expiresAtMs) });
    }, { maxAttempts: 3 });
  } catch (error) {
    if (error instanceof UsageError) throw error;
    throw new UsageError('unavailable', 'usage-store-unavailable', 2_000);
  }
}

/** Authorize before quota I/O: unauthenticated and invalid payloads cause no
 * quota/lifecycle reads or writes. Quota is still enforced on valid retries.
 */
export async function enforceUsage(db, request, operation, options = {}) {
  const uid = callerUid(request.auth);
  validateUsageInput(operation, request.data);
  assertUsageEnabled(operation, options.env);
  await consumeUsage(db, uid, operation, options);
  return uid;
}

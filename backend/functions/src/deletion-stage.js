// B2-10: helper bersama tahap cleanup job penghapusan (transaksi, profil, ...).
// Membaca job terpercaya dan menyeragamkan penanganan error lease/kegagalan.
import { DeletionError } from './deletion.js';
import { JOB_COLLECTION, STAGES, assertLease } from './deletion-job.js';
import { recordFailure } from './deletion-job-store.js';

const LEASE_REASONS = new Set(['lease-lost', 'lease-expired']);

/**
 * Membaca job [uid], memastikan lease masih milik pemanggil dan UID cocok,
 * lalu membandingkan tahap job dengan [stage].
 * @returns {Promise<{position: 'ahead'|'current'|'behind', job: object}>}
 */
export async function readStageJob(db, uid, lease, stage, nowMs) {
  const job = (await db.collection(JOB_COLLECTION).doc(uid).get()).data();
  assertLease(job, lease, nowMs);
  if (job.uid !== uid) throw new DeletionError('failed-precondition', 'job-uid-mismatch');
  const at = STAGES.indexOf(job.stage);
  const want = STAGES.indexOf(stage);
  if (at < 0 || want < 0) throw new DeletionError('failed-precondition', 'invalid-stage');
  const position = at > want ? 'ahead' : at === want ? 'current' : 'behind';
  return { position, job };
}

/**
 * Error tahap → hasil. Lease basi tidak dicatat atas nama worker lain;
 * error lain dicatat lewat recordFailure (backoff/batas B2-08).
 */
export async function stageFailure(db, uid, lease, error, nowMs, progress = {}) {
  if (LEASE_REASONS.has(error?.reason)) {
    return { outcome: 'lease-lost', reason: error.reason, ...progress };
  }
  const reason = String(error?.reason ?? error?.code ?? 'unknown');
  try {
    const failure = await recordFailure(db, uid, lease, { reason, nowMs });
    return { outcome: 'failed', reason, exhausted: failure.exhausted, ...progress };
  } catch (recordError) {
    if (LEASE_REASONS.has(recordError?.reason)) {
      return { outcome: 'lease-lost', reason: recordError.reason, ...progress };
    }
    throw recordError;
  }
}

// B2-13: pipeline worker penghapusan akun — klaim job lalu menjalankan tahap
// transaksi → profil → Auth → completed dengan satu lease, berhenti pada
// yield/failure/lease-lost (checkpoint dan freeze tetap). Dipanggil oleh
// scheduled function `sweepAccountDeletions` (index.js); tanpa loop tidur.
import { randomUUID } from 'node:crypto';
import { LIFECYCLE_COLLECTION, States } from './deletion.js';
import { cleanAuth } from './deletion-auth.js';
import { completeDeletion } from './deletion-complete.js';
import { JOB_COLLECTION, JobStatus } from './deletion-job.js';
import { claimJob, expireJob } from './deletion-job-store.js';
import { cleanProfile } from './deletion-profile.js';
import { cleanTransactions } from './deletion-transactions.js';

/** Maksimum akun yang diproses per sweep (scheduler tiap 10 menit). */
export const SWEEP_MAX_JOBS = 25;
/** Berhenti memulai akun baru setelah ini; di bawah timeout function 540 detik. */
export const SWEEP_TIME_BUDGET_MS = 6 * 60 * 1000;
/** Batas dokumen kandidat yang dibaca per query sweep. */
export const SWEEP_SCAN_LIMIT = 200;

/**
 * Satu putaran worker untuk [uid]. Hasil: completed / already-completed /
 * not-claimed / yielded / failed / lease-lost (dengan stage yang berhenti).
 */
export async function runDeletionJob(db, auth, uid, {
  workerId = `worker-${randomUUID()}`,
  clock = Date.now,
  revokers,
  transactionOptions = {},
} = {}) {
  const claim = await claimJob(db, uid, { workerId, nowMs: clock() });
  if (!claim.claimed) return { outcome: 'not-claimed', reason: claim.reason };

  let lease = claim.lease;
  const stages = [
    ['transactions', (l) => cleanTransactions(db, uid, l, { clock, ...transactionOptions })],
    ['profile', (l) => cleanProfile(db, uid, l, { clock })],
    ['auth', (l) => cleanAuth(db, auth, uid, l, { clock, revokers })],
  ];
  for (const [stage, run] of stages) {
    const result = await run(lease);
    if (result.outcome !== 'stage-complete') {
      return { outcome: result.outcome, stage, reason: result.reason ?? null };
    }
    lease = result.lease;
  }
  const done = await completeDeletion(db, uid, lease, { clock });
  return { ...done, stage: 'done' };
}

/**
 * Kandidat yang jatuh tempo: lifecycle `requested` (permintaan baru/ulang),
 * job `pending` yang backoff-nya habis atau yield, dan job `leased` yang
 * lease-nya kedaluwarsa (worker crash). Query satu field (tanpa index
 * komposit); filter waktu di memori.
 */
export async function dueDeletionUids(db, nowMs, { scanLimit = SWEEP_SCAN_LIMIT } = {}) {
  const [requested, jobs] = await Promise.all([
    db.collection(LIFECYCLE_COLLECTION).where('state', '==', States.requested).limit(scanLimit).get(),
    db.collection(JOB_COLLECTION).where('status', 'in', [JobStatus.pending, JobStatus.leased])
      .limit(scanLimit).get(),
  ]);
  const uids = new Set(requested.docs.map((d) => d.id));
  for (const d of jobs.docs) {
    const job = d.data();
    const due = job.status === JobStatus.pending
      ? job.nextAttemptAtMs <= nowMs
      : job.leaseExpiresAtMs <= nowMs;
    if (due) uids.add(d.id);
  }
  return [...uids];
}

/**
 * Satu sweep terbatas (jumlah akun dan waktu). Job yang lewat deadline
 * ditutup sebagai failed. Error per akun dicatat di hasil dan tidak
 * menghentikan akun lain; checkpoint/backoff ada di job.
 */
export async function sweepDeletionJobs(db, auth, {
  clock = Date.now,
  maxJobs = SWEEP_MAX_JOBS,
  timeBudgetMs = SWEEP_TIME_BUDGET_MS,
  revokers,
  transactionOptions,
  onError,
} = {}) {
  const startedAtMs = clock();
  const workerId = `sweep-${randomUUID()}`;
  const results = [];
  for (const uid of await dueDeletionUids(db, startedAtMs)) {
    if (results.length >= maxJobs || clock() - startedAtMs >= timeBudgetMs) break;
    try {
      let result = await runDeletionJob(db, auth, uid, { workerId, clock, revokers, transactionOptions });
      if (result.outcome === 'not-claimed' && result.reason === 'deadline-exceeded') {
        const expired = await expireJob(db, uid, { nowMs: clock() });
        if (expired.expired) result = { outcome: 'expired', reason: 'deadline-exceeded' };
      }
      results.push({ uid, ...result });
    } catch (error) {
      onError?.(uid, error);
      results.push({ uid, outcome: 'error', reason: String(error?.code ?? error?.name ?? 'unknown') });
    }
  }
  return results;
}

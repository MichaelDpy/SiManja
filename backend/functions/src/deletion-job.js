// B2-08: job penghapusan akun yang durable — klaim, lease berversi,
// checkpoint, dan retry terbatas. Modul murni (tanpa Firebase); akses
// Firestore ada di deletion-job-store.js. Pemicu otomatis baru dipasang B2-13.
import { DeletionError, States } from './deletion.js';

/** Koleksi admin-only (rules client default-deny untuk path tak dikenal). */
export const JOB_COLLECTION = 'accountDeletionJobs';

/**
 * Inventory nyata data milik UID, dibersihkan berurutan:
 * transaksi (B2-09) → profil (B2-10) → Auth (B2-11). `done` = siap completed.
 */
export const STAGES = Object.freeze(['transactions', 'profile', 'auth', 'done']);

export const LEASE_MS = 2 * 60 * 1000;
export const MAX_ATTEMPTS = 5;
export const BACKOFF_BASE_MS = 30 * 1000;
export const BACKOFF_CAP_MS = 30 * 60 * 1000;
/** Batas total sejak job dibuat; lewat dari ini → failed untuk operator. */
export const JOB_DEADLINE_MS = 24 * 60 * 60 * 1000;

export const JobStatus = Object.freeze({
  pending: 'pending', // menunggu klaim (termasuk menunggu backoff)
  leased: 'leased', // dipegang satu worker sampai leaseExpiresAtMs
  failed: 'failed', // butuh tindakan operator / permintaan ulang
  done: 'done', // semua tahap selesai (finalisasi B2-11/B2-13)
});

export function backoffMs(attempts) {
  return Math.min(BACKOFF_CAP_MS, BACKOFF_BASE_MS * 2 ** Math.max(0, attempts - 1));
}

function newJob(uid, lifecycle, nowMs) {
  return {
    uid,
    requestId: lifecycle.requestId,
    stage: STAGES[0],
    cursor: null,
    status: JobStatus.pending,
    attempts: 0,
    leaseOwner: null,
    leaseExpiresAtMs: 0,
    nextAttemptAtMs: 0,
    version: 0,
    createdAtMs: nowMs,
    updatedAtMs: nowMs,
    deadlineAtMs: nowMs + JOB_DEADLINE_MS,
    lastError: null,
  };
}

/**
 * Rencana klaim. Hanya lifecycle `requested` (job baru/ulang) atau
 * `processing` dengan lease kedaluwarsa (worker crash) yang dapat diklaim.
 * Klaim memindahkan lifecycle ke `processing`, sehingga cancel tidak lagi
 * mungkin dan write tetap beku.
 *
 * @returns {{claimed: false, reason: string} |
 *   {claimed: true, job: object, lifecycle: object, lease: {owner: string, version: number}}}
 */
export function planClaim(job, lifecycle, { uid, workerId, nowMs, leaseMs = LEASE_MS }) {
  if (!workerId) throw new DeletionError('invalid-argument', 'invalid-worker');
  const state = lifecycle?.state;
  if (state !== States.requested && state !== States.processing) {
    return { claimed: false, reason: `lifecycle-${state ?? 'none'}` };
  }

  // Permintaan (ulang) dengan requestId baru → job baru dari tahap awal
  // tanpa kehilangan riwayat attempt sebelumnya.
  let current = job;
  if (!current || current.requestId !== lifecycle.requestId) {
    if (state === States.processing && current) {
      // processing tetapi job milik permintaan lain: tidak konsisten.
      return { claimed: false, reason: 'job-request-mismatch' };
    }
    current = newJob(uid, lifecycle, nowMs);
  }

  if (current.status === JobStatus.failed || current.status === JobStatus.done) {
    return { claimed: false, reason: `job-${current.status}` };
  }
  if (current.status === JobStatus.leased && current.leaseExpiresAtMs > nowMs) {
    return { claimed: false, reason: 'lease-held' };
  }
  if (current.nextAttemptAtMs > nowMs) {
    return { claimed: false, reason: 'backoff' };
  }
  if (nowMs > current.deadlineAtMs) {
    return { claimed: false, reason: 'deadline-exceeded' };
  }

  const version = current.version + 1;
  const claimedJob = {
    ...current,
    status: JobStatus.leased,
    leaseOwner: workerId,
    leaseExpiresAtMs: nowMs + leaseMs,
    version,
    updatedAtMs: nowMs,
  };
  const nextLifecycle = state === States.processing
    ? lifecycle
    : {
      ...lifecycle,
      state: States.processing,
      previousState: state,
      updatedAtMs: nowMs,
      version: (lifecycle.version ?? 0) + 1,
    };
  return {
    claimed: true,
    job: claimedJob,
    lifecycle: nextLifecycle,
    lease: { owner: workerId, version },
  };
}

/** Lease masih milik worker ini dan versinya belum dilampaui klaim lain. */
export function assertLease(job, lease, nowMs) {
  if (!job || job.status !== JobStatus.leased
    || job.leaseOwner !== lease.owner || job.version !== lease.version) {
    throw new DeletionError('failed-precondition', 'lease-lost');
  }
  if (job.leaseExpiresAtMs <= nowMs) {
    throw new DeletionError('failed-precondition', 'lease-expired');
  }
}

/**
 * Checkpoint durable setelah satu batch berhasil. Memajukan cursor/tahap dan
 * memperpanjang lease; versi naik sehingga lease lama tidak berlaku lagi.
 */
export function planCheckpoint(job, lease, { stage, cursor, nowMs, leaseMs = LEASE_MS }) {
  assertLease(job, lease, nowMs);
  const from = STAGES.indexOf(job.stage);
  const to = STAGES.indexOf(stage);
  if (to < 0 || to < from) {
    throw new DeletionError('invalid-argument', 'invalid-stage');
  }
  const version = job.version + 1;
  return {
    job: {
      ...job,
      stage,
      cursor: to === from ? cursor ?? null : null,
      leaseExpiresAtMs: nowMs + leaseMs,
      version,
      updatedAtMs: nowMs,
      lastError: null,
    },
    lease: { owner: lease.owner, version },
  };
}

/**
 * B2-09: worker berhenti karena batas waktu/jumlah per invocation, bukan
 * gagal. Lease dilepas tanpa menambah attempt sehingga invocation berikutnya
 * dapat mengklaim dan melanjutkan dari cursor terakhir (dibatasi deadline).
 */
export function planRelease(job, lease, { nowMs }) {
  assertLease(job, lease, nowMs);
  return {
    job: {
      ...job,
      status: JobStatus.pending,
      leaseOwner: null,
      leaseExpiresAtMs: 0,
      nextAttemptAtMs: nowMs,
      version: job.version + 1,
      updatedAtMs: nowMs,
    },
  };
}

/**
 * Kegagalan satu attempt. Melepas lease dengan backoff; setelah MAX_ATTEMPTS
 * atau melewati deadline, job dan lifecycle menjadi `failed` (tetap beku,
 * tidak dapat dibatalkan) dengan pemilik pemulihan `operations`.
 */
export function planFailure(job, lease, { reason, nowMs }) {
  assertLease(job, lease, nowMs);
  const attempts = job.attempts + 1;
  const exhausted = attempts >= MAX_ATTEMPTS || nowMs > job.deadlineAtMs;
  return {
    exhausted,
    job: {
      ...job,
      attempts,
      status: exhausted ? JobStatus.failed : JobStatus.pending,
      leaseOwner: null,
      leaseExpiresAtMs: 0,
      nextAttemptAtMs: exhausted ? 0 : nowMs + backoffMs(attempts),
      version: job.version + 1,
      updatedAtMs: nowMs,
      lastError: { reason: String(reason ?? 'unknown'), atMs: nowMs },
      recoveryOwner: exhausted ? 'operations' : null,
    },
  };
}

/** Lifecycle setelah job habis percobaan: failed tetap beku. */
export function failedLifecycle(lifecycle, nowMs) {
  return {
    ...lifecycle,
    state: States.failed,
    previousState: lifecycle.state,
    updatedAtMs: nowMs,
    version: (lifecycle.version ?? 0) + 1,
  };
}

/**
 * B2-12: finalisasi setelah semua tahap (`done`). Lifecycle menjadi tombstone
 * `completed` dengan field minimum (tanpa data pribadi) dan job ditutup dalam
 * transaction yang sama. Tidak menulis TTL/kedaluwarsa: durasi retensi
 * tombstone mengikuti hold pengaman C12 (TOMBSTONE_RETENTION); jangan beri TTL.
 *
 * @returns {{completed: false, reason: 'already-completed'} |
 *   {completed: true, job: object, lifecycle: object}}
 */
export function planComplete(job, lifecycle, lease, { nowMs }) {
  if (job?.status === JobStatus.done && lifecycle?.state === States.completed
    && lifecycle.requestId === job.requestId) {
    return { completed: false, reason: 'already-completed' };
  }
  assertLease(job, lease, nowMs);
  if (job.stage !== 'done') throw new DeletionError('failed-precondition', 'stage-not-done');
  if (lifecycle?.state !== States.processing || lifecycle.requestId !== job.requestId) {
    throw new DeletionError('failed-precondition', 'lifecycle-mismatch');
  }
  return {
    completed: true,
    job: {
      ...job,
      status: JobStatus.done,
      cursor: null,
      leaseOwner: null,
      leaseExpiresAtMs: 0,
      nextAttemptAtMs: 0,
      lastError: null,
      recoveryOwner: null,
      completedAtMs: nowMs,
      version: job.version + 1,
      updatedAtMs: nowMs,
    },
    // Whitelist: hanya field yang dibutuhkan pengaman anti-rekreasi dan status.
    lifecycle: {
      state: States.completed,
      previousState: States.processing,
      requestId: lifecycle.requestId,
      requestedAtMs: lifecycle.requestedAtMs ?? null,
      completedAtMs: nowMs,
      updatedAtMs: nowMs,
      version: (lifecycle.version ?? 0) + 1,
    },
  };
}

/**
 * B2-13: job yang melewati deadline tanpa sempat diklaim lagi (menunggu
 * backoff atau lease worker crash) ditutup sebagai `failed` beserta
 * lifecycle-nya (tetap beku, pemilik pemulihan `operations`). Mencegah job
 * tertinggal pending selamanya dan disapu tanpa batas.
 *
 * @returns {{expired: false, reason: string} | {expired: true, job: object, lifecycle: object|null}}
 */
export function planExpire(job, lifecycle, { nowMs }) {
  if (!job || (job.status !== JobStatus.pending && job.status !== JobStatus.leased)) {
    return { expired: false, reason: `job-${job?.status ?? 'none'}` };
  }
  if (job.status === JobStatus.leased && job.leaseExpiresAtMs > nowMs) {
    return { expired: false, reason: 'lease-held' };
  }
  if (nowMs <= job.deadlineAtMs) return { expired: false, reason: 'within-deadline' };
  const sameRequest = lifecycle?.requestId === job.requestId
    && (lifecycle.state === States.processing || lifecycle.state === States.requested);
  return {
    expired: true,
    job: {
      ...job,
      status: JobStatus.failed,
      leaseOwner: null,
      leaseExpiresAtMs: 0,
      nextAttemptAtMs: 0,
      version: job.version + 1,
      updatedAtMs: nowMs,
      lastError: { reason: 'deadline-exceeded', atMs: nowMs },
      recoveryOwner: 'operations',
    },
    lifecycle: sameRequest ? failedLifecycle(lifecycle, nowMs) : null,
  };
}

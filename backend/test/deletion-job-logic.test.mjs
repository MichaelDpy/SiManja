// B2-08: aturan murni job penghapusan (tanpa emulator).
import assert from 'node:assert/strict';
import { test } from 'node:test';
import { DeletionError, States, TOMBSTONE_RETENTION, planCancel, planRequest } from '../functions/src/deletion.js';
import {
  BACKOFF_CAP_MS, JobStatus, LEASE_MS, MAX_ATTEMPTS, STAGES,
  backoffMs, failedLifecycle, planCheckpoint, planClaim, planComplete, planExpire, planFailure, planRelease,
} from '../functions/src/deletion-job.js';

const t0 = Date.UTC(2026, 10, 29, 3);
const requested = { state: States.requested, previousState: States.none, requestId: 'req_00000001', version: 1 };
const rejects = (fn, reason) => assert.throws(fn, (e) => e instanceof DeletionError && e.reason === reason);
const claim = (job, lifecycle, workerId, nowMs) => planClaim(job, lifecycle, { uid: 'A', workerId, nowMs });

test('inventory nyata berurutan', () => {
  assert.deepEqual(STAGES, ['transactions', 'profile', 'auth', 'done']);
});

test('klaim requested membuat job, lease, dan lifecycle processing', () => {
  const plan = claim(null, requested, 'w1', t0);
  assert.equal(plan.claimed, true);
  assert.equal(plan.job.status, JobStatus.leased);
  assert.equal(plan.job.leaseOwner, 'w1');
  assert.equal(plan.job.leaseExpiresAtMs, t0 + LEASE_MS);
  assert.equal(plan.job.stage, 'transactions');
  assert.deepEqual(plan.lease, { owner: 'w1', version: 1 });
  assert.equal(plan.lifecycle.state, States.processing);
  // Setelah processing, cancel tidak lagi mungkin (write tetap beku).
  assert.throws(() => planCancel(plan.lifecycle, { nowMs: t0 }));
});

test('worker kedua tidak dapat mengklaim selama lease berlaku', () => {
  const first = claim(null, requested, 'w1', t0);
  const second = claim(first.job, first.lifecycle, 'w2', t0 + 1000);
  assert.deepEqual(second, { claimed: false, reason: 'lease-held' });
});

test('lease kedaluwarsa (crash) dapat diambil alih; lease lama ditolak', () => {
  const first = claim(null, requested, 'w1', t0);
  const later = t0 + LEASE_MS + 1;
  const second = claim(first.job, first.lifecycle, 'w2', later);
  assert.equal(second.claimed, true);
  assert.equal(second.lease.version, 2);
  // Checkpoint worker lama setelah diambil alih tidak menimpa progres baru.
  rejects(() => planCheckpoint(second.job, first.lease, { stage: 'profile', nowMs: later }), 'lease-lost');
});

test('checkpoint memajukan cursor/tahap dan menaikkan versi', () => {
  const { job, lease } = claim(null, requested, 'w1', t0);
  const a = planCheckpoint(job, lease, { stage: 'transactions', cursor: 'tx_100', nowMs: t0 + 10 });
  assert.equal(a.job.cursor, 'tx_100');
  assert.equal(a.lease.version, job.version + 1);
  rejects(() => planCheckpoint(a.job, lease, { stage: 'transactions', nowMs: t0 + 20 }), 'lease-lost');
  const b = planCheckpoint(a.job, a.lease, { stage: 'profile', nowMs: t0 + 30 });
  assert.equal(b.job.stage, 'profile');
  assert.equal(b.job.cursor, null);
  rejects(() => planCheckpoint(b.job, b.lease, { stage: 'transactions', nowMs: t0 + 40 }), 'invalid-stage');
  rejects(() => planCheckpoint(b.job, b.lease, { stage: 'profile', nowMs: b.job.leaseExpiresAtMs }), 'lease-expired');
});

test('kegagalan melepas lease dengan backoff bertambah lalu berhenti di batas', () => {
  let { job, lease, lifecycle } = claim(null, requested, 'w1', t0);
  let now = t0;
  for (let attempt = 1; attempt < MAX_ATTEMPTS; attempt++) {
    const fail = planFailure(job, lease, { reason: 'transient', nowMs: now });
    assert.equal(fail.exhausted, false);
    assert.equal(fail.job.status, JobStatus.pending);
    assert.equal(fail.job.nextAttemptAtMs, now + backoffMs(attempt));
    assert.deepEqual(claim(fail.job, lifecycle, 'w1', now + 1), { claimed: false, reason: 'backoff' });
    now = fail.job.nextAttemptAtMs;
    ({ job, lease } = claim(fail.job, lifecycle, 'w1', now));
  }
  const last = planFailure(job, lease, { reason: 'transient', nowMs: now });
  assert.equal(last.exhausted, true);
  assert.equal(last.job.status, JobStatus.failed);
  assert.equal(last.job.recoveryOwner, 'operations');
  assert.equal(failedLifecycle(lifecycle, now).state, States.failed);
  assert.deepEqual(claim(last.job, lifecycle, 'w2', now + 1), { claimed: false, reason: 'job-failed' });
  assert.ok(backoffMs(20) <= BACKOFF_CAP_MS);
});

test('melewati deadline: tidak diklaim lagi dan kegagalan langsung habis', () => {
  const { job, lease, lifecycle } = claim(null, requested, 'w1', t0);
  const late = job.deadlineAtMs + 1;
  const fail = planFailure({ ...job, leaseExpiresAtMs: late + LEASE_MS }, lease, { reason: 'x', nowMs: late });
  assert.equal(fail.exhausted, true);
  const pending = { ...job, status: JobStatus.pending, leaseExpiresAtMs: 0 };
  assert.deepEqual(claim(pending, lifecycle, 'w2', late), { claimed: false, reason: 'deadline-exceeded' });
});

test('lifecycle selain requested/processing tidak diklaim', () => {
  for (const state of [States.cancelled, States.completed, States.failed]) {
    assert.equal(claim(null, { ...requested, state }, 'w1', t0).claimed, false, state);
  }
  assert.equal(claim(null, null, 'w1', t0).claimed, false);
});

test('permintaan ulang setelah failed membuat job baru dari awal', () => {
  const failedJob = { ...claim(null, requested, 'w1', t0).job, status: JobStatus.failed };
  const retry = { ...requested, requestId: 'req_00000002', previousState: States.failed };
  const plan = claim(failedJob, retry, 'w1', t0 + 5);
  assert.equal(plan.claimed, true);
  assert.equal(plan.job.requestId, 'req_00000002');
  assert.equal(plan.job.attempts, 0);
  assert.equal(plan.job.stage, 'transactions');
});

test('B2-09: release karena batas invocation tanpa attempt; dapat diklaim lagi dari cursor', () => {
  const first = claim(null, requested, 'w1', t0);
  const saved = planCheckpoint(first.job, first.lease, { stage: 'transactions', cursor: 'tx_009', nowMs: t0 + 1 });
  const released = planRelease(saved.job, saved.lease, { nowMs: t0 + 2 }).job;
  assert.equal(released.status, JobStatus.pending);
  assert.equal(released.attempts, 0);
  assert.equal(released.leaseOwner, null);
  assert.equal(released.cursor, 'tx_009');
  rejects(() => planRelease(released, saved.lease, { nowMs: t0 + 3 }), 'lease-lost');
  const again = claim(released, first.lifecycle, 'w2', t0 + 3);
  assert.equal(again.claimed, true);
  assert.equal(again.job.cursor, 'tx_009');
});

test('B2-12: completed hanya setelah tahap done; tombstone minimum tanpa TTL; idempoten', () => {
  const first = claim(null, requested, 'w1', t0);
  rejects(() => planComplete(first.job, first.lifecycle, first.lease, { nowMs: t0 + 1 }), 'stage-not-done');
  const atDone = planCheckpoint(first.job, first.lease, { stage: 'done', nowMs: t0 + 1 });
  const lifecycle = { ...first.lifecycle, email: 'tidak-boleh-ikut@example.test', cancelledAtMs: 1 };
  const plan = planComplete(atDone.job, lifecycle, atDone.lease, { nowMs: t0 + 2 });
  assert.equal(plan.completed, true);
  assert.deepEqual(Object.keys(plan.lifecycle).sort(), [
    'completedAtMs', 'previousState', 'requestId', 'requestedAtMs', 'state', 'updatedAtMs', 'version',
  ]);
  assert.equal(plan.lifecycle.state, States.completed);
  assert.equal(plan.job.status, JobStatus.done);
  assert.equal(plan.job.leaseOwner, null);
  // Durasi retensi belum diputuskan: tidak ada TTL tebakan.
  assert.equal(TOMBSTONE_RETENTION.status, 'RETAIN_FOR_REPLAY_PROTECTION');
  assert.equal(TOMBSTONE_RETENTION.durationMs, null);
  assert.deepEqual(planComplete(plan.job, plan.lifecycle, atDone.lease, { nowMs: t0 + 3 }),
    { completed: false, reason: 'already-completed' });
  // Setelah completed: tidak dapat diklaim, dibatalkan, atau dimulai ulang.
  assert.equal(claim(plan.job, plan.lifecycle, 'w2', t0 + 4).claimed, false);
  assert.throws(() => planCancel(plan.lifecycle, { nowMs: t0 + 4 }));
  assert.equal(planRequest(plan.lifecycle, { requestId: 'req_00000009', nowMs: t0 + 4 }).write, null);
});

test('B2-12: lifecycle tidak cocok (bukan processing / requestId lain) ditolak', () => {
  const first = claim(null, requested, 'w1', t0);
  const atDone = planCheckpoint(first.job, first.lease, { stage: 'done', nowMs: t0 + 1 });
  rejects(() => planComplete(atDone.job, { ...first.lifecycle, requestId: 'req_lain_0001' }, atDone.lease,
    { nowMs: t0 + 2 }), 'lifecycle-mismatch');
  rejects(() => planComplete(atDone.job, { ...first.lifecycle, state: States.failed }, atDone.lease,
    { nowMs: t0 + 2 }), 'lifecycle-mismatch');
});

test('B2-13: job lewat deadline ditutup failed (job + lifecycle); dalam deadline/lease aktif tidak', () => {
  const first = claim(null, requested, 'w1', t0);
  const pending = planFailure(first.job, first.lease, { reason: 'transient', nowMs: t0 + 1 }).job;
  assert.equal(planExpire(pending, first.lifecycle, { nowMs: t0 + 2 }).reason, 'within-deadline');
  assert.equal(planExpire(first.job, first.lifecycle, { nowMs: t0 + 2 }).reason, 'lease-held');
  const late = pending.deadlineAtMs + 1;
  const plan = planExpire(pending, first.lifecycle, { nowMs: late });
  assert.equal(plan.expired, true);
  assert.equal(plan.job.status, JobStatus.failed);
  assert.equal(plan.job.recoveryOwner, 'operations');
  assert.equal(plan.job.lastError.reason, 'deadline-exceeded');
  assert.equal(plan.lifecycle.state, States.failed);
  assert.equal(planExpire(plan.job, plan.lifecycle, { nowMs: late + 1 }).expired, false);
  // Lifecycle milik permintaan lain tidak ikut diubah.
  const other = planExpire(pending, { ...first.lifecycle, requestId: 'req_lain_0001' }, { nowMs: late });
  assert.equal(other.lifecycle, null);
});

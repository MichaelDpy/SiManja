// B2-08: job penghapusan pada Firestore Emulator (transaction sungguhan).
// Data QA terisolasi per UID acak; tidak menghapus data lain.
import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { after, before, test } from 'node:test';
import { claimJob, checkpointJob, recordFailure } from '../functions/src/deletion-job-store.js';
import { JOB_COLLECTION, JobStatus, LEASE_MS, MAX_ATTEMPTS } from '../functions/src/deletion-job.js';
import { adminFirestore } from './support/admin.mjs';

let admin;
before(() => { admin = adminFirestore(); });
after(() => admin.close());

const t0 = Date.UTC(2026, 10, 29, 3);

async function requestedAccount() {
  const uid = `qa-${randomUUID()}`;
  await admin.db.collection('accountLifecycle').doc(uid).set({
    state: 'requested', previousState: 'none', requestId: 'req_00000001',
    requestedAtMs: t0, updatedAtMs: t0, version: 1,
  });
  return uid;
}

const job = async (uid) => (await admin.db.collection(JOB_COLLECTION).doc(uid).get()).data();
const lifecycle = async (uid) => (await admin.db.collection('accountLifecycle').doc(uid).get()).data();

test('B2-08: lima worker berebut — tepat satu memperoleh lease', async () => {
  const uid = await requestedAccount();
  const results = await Promise.all([1, 2, 3, 4, 5].map((n) =>
    claimJob(admin.db, uid, { workerId: `w${n}`, nowMs: t0 })));
  const winners = results.filter((r) => r.claimed);
  assert.equal(winners.length, 1);
  assert.ok(results.filter((r) => !r.claimed).every((r) => r.reason === 'lease-held'));
  const stored = await job(uid);
  assert.equal(stored.leaseOwner, winners[0].lease.owner);
  assert.equal((await lifecycle(uid)).state, 'processing');
});

test('B2-08: lease basi tidak menimpa checkpoint worker baru', async () => {
  const uid = await requestedAccount();
  const first = await claimJob(admin.db, uid, { workerId: 'w1', nowMs: t0 });
  const later = t0 + LEASE_MS + 1;
  const second = await claimJob(admin.db, uid, { workerId: 'w2', nowMs: later });
  assert.equal(second.claimed, true);
  await checkpointJob(admin.db, uid, second.lease, { stage: 'transactions', cursor: 'tx_baru', nowMs: later + 1 });
  await assert.rejects(
    checkpointJob(admin.db, uid, first.lease, { stage: 'profile', nowMs: later + 2 }),
    (e) => e.reason === 'lease-lost',
  );
  const stored = await job(uid);
  assert.equal(stored.leaseOwner, 'w2');
  assert.equal(stored.stage, 'transactions');
  assert.equal(stored.cursor, 'tx_baru');
});

test('B2-08: crash setelah checkpoint dilanjutkan dari cursor terakhir', async () => {
  const uid = await requestedAccount();
  const first = await claimJob(admin.db, uid, { workerId: 'w1', nowMs: t0 });
  await checkpointJob(admin.db, uid, first.lease, { stage: 'transactions', cursor: 'tx_050', nowMs: t0 + 10 });
  // w1 crash tanpa melepas lease; setelah kedaluwarsa w2 mengambil alih.
  const resumed = await claimJob(admin.db, uid, { workerId: 'w2', nowMs: t0 + 10 + LEASE_MS + 1 });
  assert.equal(resumed.claimed, true);
  assert.equal(resumed.job.cursor, 'tx_050');
  assert.equal(resumed.job.stage, 'transactions');
});

test('B2-08: kegagalan berulang terbatas → job & lifecycle failed (tetap beku)', async () => {
  const uid = await requestedAccount();
  let now = t0;
  let plan = await claimJob(admin.db, uid, { workerId: 'w1', nowMs: now });
  for (let i = 1; i <= MAX_ATTEMPTS; i++) {
    const fail = await recordFailure(admin.db, uid, plan.lease, { reason: 'transient', nowMs: now });
    if (i < MAX_ATTEMPTS) {
      assert.equal(fail.exhausted, false);
      now = fail.job.nextAttemptAtMs;
      plan = await claimJob(admin.db, uid, { workerId: 'w1', nowMs: now });
      assert.equal(plan.claimed, true);
    } else {
      assert.equal(fail.exhausted, true);
    }
  }
  const stored = await job(uid);
  assert.equal(stored.status, JobStatus.failed);
  assert.equal(stored.recoveryOwner, 'operations');
  assert.equal(stored.attempts, MAX_ATTEMPTS);
  assert.equal((await lifecycle(uid)).state, 'failed');
  const again = await claimJob(admin.db, uid, { workerId: 'w9', nowMs: now + 1 });
  assert.equal(again.claimed, false);
});

test('B2-08: job per UID terisolasi; lifecycle cancelled tidak diklaim', async () => {
  const a = await requestedAccount();
  const b = await requestedAccount();
  await claimJob(admin.db, a, { workerId: 'w1', nowMs: t0 });
  assert.equal(await job(b), undefined);
  assert.equal((await lifecycle(b)).state, 'requested');

  await admin.db.collection('accountLifecycle').doc(b).update({ state: 'cancelled' });
  const plan = await claimJob(admin.db, b, { workerId: 'w2', nowMs: t0 });
  assert.deepEqual(plan, { claimed: false, reason: 'lifecycle-cancelled' });
  assert.equal(await job(b), undefined);
});

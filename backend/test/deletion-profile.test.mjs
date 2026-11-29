// B2-10: tahap profil job penghapusan pada Firestore Emulator (Admin SDK).
// Data QA terisolasi per UID acak; tanpa reset database.
import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { after, before, test } from 'node:test';
import { claimJob } from '../functions/src/deletion-job-store.js';
import { JOB_COLLECTION, JobStatus } from '../functions/src/deletion-job.js';
import { cleanProfile } from '../functions/src/deletion-profile.js';
import { cleanTransactions } from '../functions/src/deletion-transactions.js';
import { adminFirestore } from './support/admin.mjs';

let admin;
before(() => { admin = adminFirestore(); });
after(() => admin.close());

const t0 = Date.UTC(2026, 10, 29, 3);
const ticking = (start) => { let now = start; return () => ++now; };

async function seedAccount({ profile = true, transactions = 0, nested = false } = {}) {
  const uid = `qa-${randomUUID()}`;
  const db = admin.db;
  const user = db.collection('users').doc(uid);
  const writes = db.batch();
  writes.set(db.collection('accountLifecycle').doc(uid), {
    state: 'requested', previousState: 'none', requestId: 'req_00000001',
    requestedAtMs: t0, updatedAtMs: t0, version: 1,
  });
  if (profile) writes.set(user, { name: 'QA', revision: 1 });
  for (let i = 0; i < transactions; i++) {
    writes.set(user.collection('transactions').doc(`tx_${i}`), { amount: 1000, revision: 1 });
  }
  if (nested) writes.set(user.collection('transactions').doc('tx_0').collection('attachments').doc('a1'), { n: 1 });
  await writes.commit();
  return uid;
}

/** Klaim + tahap transaksi selesai → lease pada tahap profil. */
async function atProfileStage(uid, clock) {
  const claim = await claimJob(admin.db, uid, { workerId: 'w1', nowMs: clock() });
  assert.equal(claim.claimed, true);
  const tx = await cleanTransactions(admin.db, uid, claim.lease, { clock });
  assert.equal(tx.outcome, 'stage-complete');
  return tx.lease;
}

const userRef = (uid) => admin.db.collection('users').doc(uid);
const job = async (uid) => (await admin.db.collection(JOB_COLLECTION).doc(uid).get()).data();
const lifecycle = async (uid) => (await admin.db.collection('accountLifecycle').doc(uid).get()).data();

/** Orphan check: dokumen profil DAN subkoleksi apa pun di bawahnya. */
async function assertNothingUnder(uid) {
  assert.equal((await userRef(uid).get()).exists, false);
  assert.deepEqual((await userRef(uid).listCollections()).map((c) => c.id), []);
}

test('B2-10: inventory lengkap bersih; UID lain, tombstone, dan job tetap', async () => {
  const a = await seedAccount({ transactions: 7, nested: true });
  const b = await seedAccount({ transactions: 2 });
  const clock = ticking(t0);
  const lease = await atProfileStage(a, clock);

  const result = await cleanProfile(admin.db, a, lease, { clock });
  assert.equal(result.outcome, 'stage-complete');
  assert.equal(result.deleted, true);
  await assertNothingUnder(a);
  const stored = await job(a);
  assert.equal(stored.stage, 'auth');
  assert.equal(stored.status, JobStatus.leased);
  assert.deepEqual(result.lease, { owner: 'w1', version: stored.version });
  // Lifecycle tetap processing (tombstone/beku) sampai tahap akhir.
  assert.equal((await lifecycle(a)).state, 'processing');
  // UID lain utuh.
  assert.equal((await userRef(b).get()).exists, true);
  assert.equal((await userRef(b).collection('transactions').get()).size, 2);
});

test('B2-10: profil sudah terhapus sebagian sebelumnya → retry aman, tetap diverifikasi', async () => {
  const uid = await seedAccount({ profile: false, transactions: 3 });
  const clock = ticking(t0);
  const lease = await atProfileStage(uid, clock);
  const result = await cleanProfile(admin.db, uid, lease, { clock });
  assert.equal(result.outcome, 'stage-complete');
  assert.equal(result.deleted, false);
  await assertNothingUnder(uid);
  assert.equal((await job(uid)).stage, 'auth');
});

test('B2-10: gagal setelah delete sebelum checkpoint → retry dokumen hilang aman', async () => {
  const uid = await seedAccount({ transactions: 1 });
  const clock = ticking(t0);
  const lease = await atProfileStage(uid, clock);
  const failed = await cleanProfile(admin.db, uid, lease, {
    clock, onProfileDeleted: () => { throw new Error('crash'); },
  });
  assert.equal(failed.outcome, 'failed');
  let stored = await job(uid);
  assert.equal(stored.stage, 'profile');
  assert.equal(stored.attempts, 1);
  assert.equal(stored.status, JobStatus.pending);

  const retryAt = stored.nextAttemptAtMs;
  const again = await claimJob(admin.db, uid, { workerId: 'w2', nowMs: retryAt });
  assert.equal(again.claimed, true);
  const done = await cleanProfile(admin.db, uid, again.lease, { clock: ticking(retryAt) });
  assert.equal(done.outcome, 'stage-complete');
  assert.equal(done.deleted, false);
  await assertNothingUnder(uid);
  stored = await job(uid);
  assert.equal(stored.stage, 'auth');
});

test('B2-10: induk hilang tidak dianggap bukti — subkoleksi tak dikenal menghentikan tahap', async () => {
  const uid = await seedAccount({ profile: false });
  const clock = ticking(t0);
  const lease = await atProfileStage(uid, clock);
  // Data baru di luar inventory (mis. fitur yang belum masuk kontrak).
  const note = userRef(uid).collection('notes').doc('n1');
  await note.set({ text: 'di luar inventory' });

  const result = await cleanProfile(admin.db, uid, lease, { clock });
  assert.equal(result.outcome, 'failed');
  assert.equal(result.reason, 'unknown-subcollection:notes');
  const stored = await job(uid);
  assert.equal(stored.stage, 'profile');
  assert.equal(stored.lastError.reason, 'unknown-subcollection:notes');
  // Tidak dihapus diam-diam dan tidak diklaim selesai.
  assert.equal((await note.get()).exists, true);
});

test('B2-10: transaksi muncul lagi setelah tahap transaksi → profil tidak dihapus', async () => {
  const uid = await seedAccount({ transactions: 2 });
  const clock = ticking(t0);
  const lease = await atProfileStage(uid, clock);
  await userRef(uid).collection('transactions').doc('late').set({ amount: 1, revision: 1 });

  const result = await cleanProfile(admin.db, uid, lease, { clock });
  assert.equal(result.outcome, 'failed');
  assert.equal(result.reason, 'transactions-remaining');
  assert.equal((await userRef(uid).get()).exists, true);
  assert.equal((await job(uid)).stage, 'profile');
});

test('B2-10: tahap transaksi belum selesai → profil tidak disentuh, tanpa attempt', async () => {
  const uid = await seedAccount({ transactions: 2 });
  const clock = ticking(t0);
  const claim = await claimJob(admin.db, uid, { workerId: 'w1', nowMs: clock() });
  const result = await cleanProfile(admin.db, uid, claim.lease, { clock });
  assert.deepEqual(result, { outcome: 'stage-not-reached', stage: 'transactions' });
  assert.equal((await userRef(uid).get()).exists, true);
  assert.equal((await job(uid)).attempts, 0);
});

test('B2-10: lease basi ditolak tanpa mencatat kegagalan; event duplikat no-op', async () => {
  const uid = await seedAccount({ transactions: 1 });
  const clock = ticking(t0);
  const claim = await claimJob(admin.db, uid, { workerId: 'w1', nowMs: clock() });
  const tx = await cleanTransactions(admin.db, uid, claim.lease, { clock });

  const stale = await cleanProfile(admin.db, uid, claim.lease, { clock });
  assert.equal(stale.outcome, 'lease-lost');
  assert.equal((await userRef(uid).get()).exists, true);
  assert.equal((await job(uid)).attempts, 0);

  const done = await cleanProfile(admin.db, uid, tx.lease, { clock });
  assert.equal(done.outcome, 'stage-complete');
  const duplicate = await cleanProfile(admin.db, uid, done.lease, { clock });
  assert.deepEqual(duplicate, { outcome: 'stage-complete', lease: done.lease, deleted: false });
});

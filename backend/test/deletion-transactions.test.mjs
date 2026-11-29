// B2-09: tahap transaksi job penghapusan pada Firestore Emulator (Admin SDK).
// Data QA terisolasi per UID acak; tidak ada reset database. Freeze write
// client selama processing dibuktikan oleh account-lifecycle-rules.test.mjs (C09).
import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { after, before, test } from 'node:test';
import { claimJob } from '../functions/src/deletion-job-store.js';
import { JOB_COLLECTION, JobStatus, LEASE_MS } from '../functions/src/deletion-job.js';
import { cleanTransactions } from '../functions/src/deletion-transactions.js';
import { adminFirestore } from './support/admin.mjs';

let admin;
before(() => { admin = adminFirestore(); });
after(() => admin.close());

const t0 = Date.UTC(2026, 10, 29, 3);
const ids = (n) => Array.from({ length: n }, (_, i) => `tx_${String(i).padStart(3, '0')}`);

/** Jam uji yang maju 1 ms per panggilan (tetap di dalam lease). */
const ticking = (start) => { let now = start; return () => ++now; };

async function seedAccount({ transactions = 0, nested = [], orphanNested = [] } = {}) {
  const uid = `qa-${randomUUID()}`;
  const db = admin.db;
  const user = db.collection('users').doc(uid);
  const writes = db.batch();
  writes.set(db.collection('accountLifecycle').doc(uid), {
    state: 'requested', previousState: 'none', requestId: 'req_00000001',
    requestedAtMs: t0, updatedAtMs: t0, version: 1,
  });
  writes.set(user, { name: 'QA', revision: 1 });
  for (const id of ids(transactions)) {
    writes.set(user.collection('transactions').doc(id), { amount: 1000, isIncome: false, revision: 1 });
  }
  for (const id of nested) {
    writes.set(user.collection('transactions').doc(id).collection('attachments').doc('a1'), { note: 'nested' });
  }
  // Subkoleksi di bawah transaksi yang dokumennya tidak ada (tak terlihat query koleksi).
  for (const id of orphanNested) {
    writes.set(user.collection('transactions').doc(id).collection('notes').doc('n1'), { note: 'orphan' });
  }
  await writes.commit();
  return uid;
}

const txCollection = (uid) => admin.db.collection('users').doc(uid).collection('transactions');
const job = async (uid) => (await admin.db.collection(JOB_COLLECTION).doc(uid).get()).data();

/** Semua dokumen tersisa di bawah transaksi, termasuk subkoleksi dan induk yang hilang. */
async function remainingUnder(uid) {
  const found = [];
  for (const ref of await txCollection(uid).listDocuments()) {
    if ((await ref.get()).exists) found.push(ref.path);
    for (const sub of await ref.listCollections()) {
      for (const child of await sub.listDocuments()) found.push(child.path);
    }
  }
  return found;
}

test('B2-09: multi-batch + nested + induk hilang bersih tanpa menyentuh UID lain atau profil', async () => {
  const a = await seedAccount({ transactions: 23, nested: ['tx_004', 'tx_017'], orphanNested: ['ghost'] });
  const b = await seedAccount({ transactions: 3, nested: ['tx_001'] });
  const clock = ticking(t0);
  const claim = await claimJob(admin.db, a, { workerId: 'w1', nowMs: clock() });
  assert.equal(claim.claimed, true);

  const result = await cleanTransactions(admin.db, a, claim.lease, { pageSize: 5, clock });
  assert.equal(result.outcome, 'stage-complete');
  assert.equal(result.deleted, 23);
  assert.equal(result.pages, 5);
  assert.deepEqual(await remainingUnder(a), []);

  const stored = await job(a);
  assert.equal(stored.stage, 'profile');
  assert.equal(stored.cursor, null);
  assert.equal(stored.status, JobStatus.leased);
  assert.deepEqual(result.lease, { owner: 'w1', version: stored.version });
  // Profil milik tahap B2-10; UID lain utuh termasuk nested-nya.
  assert.equal((await admin.db.collection('users').doc(a).get()).exists, true);
  assert.equal((await txCollection(b).get()).size, 3);
  assert.equal((await txCollection(b).doc('tx_001').collection('attachments').doc('a1').get()).exists, true);
  assert.equal(await job(b), undefined);
});

test('B2-09: gagal setelah delete sebelum checkpoint → retry idempoten dari cursor lama', async () => {
  const uid = await seedAccount({ transactions: 12, nested: ['tx_007'] });
  const clock = ticking(t0);
  let plan = await claimJob(admin.db, uid, { workerId: 'w1', nowMs: clock() });
  const failed = await cleanTransactions(admin.db, uid, plan.lease, {
    pageSize: 5, clock,
    onPageDeleted: ({ pages }) => { if (pages === 2) throw new Error('crash'); },
  });
  assert.equal(failed.outcome, 'failed');
  assert.equal(failed.exhausted, false);
  let stored = await job(uid);
  assert.equal(stored.status, JobStatus.pending);
  assert.equal(stored.attempts, 1);
  assert.equal(stored.stage, 'transactions');
  assert.equal(stored.cursor, 'tx_004'); // halaman 2 sudah terhapus tetapi belum di-checkpoint
  assert.equal((await txCollection(uid).get()).size, 2);

  const retryAt = stored.nextAttemptAtMs;
  plan = await claimJob(admin.db, uid, { workerId: 'w2', nowMs: retryAt });
  assert.equal(plan.claimed, true);
  const done = await cleanTransactions(admin.db, uid, plan.lease, { pageSize: 5, clock: ticking(retryAt) });
  assert.equal(done.outcome, 'stage-complete');
  assert.equal(done.deleted, 2);
  assert.deepEqual(await remainingUnder(uid), []);
  stored = await job(uid);
  assert.equal(stored.stage, 'profile');
  assert.equal(stored.attempts, 1);
});

test('B2-09: crash worker tanpa catatan → worker baru melanjutkan, worker lama tidak menyelesaikan', async () => {
  const uid = await seedAccount({ transactions: 8 });
  const first = await claimJob(admin.db, uid, { workerId: 'w1', nowMs: t0 });
  // w1 sempat menghapus sebagian halaman lalu mati (tanpa checkpoint/recordFailure).
  await Promise.all(['tx_000', 'tx_001', 'tx_002'].map((id) => txCollection(uid).doc(id).delete()));

  const later = t0 + LEASE_MS + 1;
  const second = await claimJob(admin.db, uid, { workerId: 'w2', nowMs: later });
  assert.equal(second.claimed, true);
  assert.equal(second.job.cursor, null);
  const done = await cleanTransactions(admin.db, uid, second.lease, { pageSize: 3, clock: ticking(later) });
  assert.equal(done.outcome, 'stage-complete');
  assert.equal(done.deleted, 5);

  // w1 "hidup lagi" dengan lease lama: ditolak, tidak mencatat kegagalan.
  const stale = await cleanTransactions(admin.db, uid, first.lease, { clock: ticking(later + 10) });
  assert.equal(stale.outcome, 'lease-lost');
  const stored = await job(uid);
  assert.equal(stored.attempts, 0);
  assert.equal(stored.leaseOwner, 'w2');
  assert.equal(stored.stage, 'profile');
});

test('B2-09: event duplikat tidak menghapus ulang dan tidak merebut lease', async () => {
  const uid = await seedAccount({ transactions: 4 });
  const clock = ticking(t0);
  const plan = await claimJob(admin.db, uid, { workerId: 'w1', nowMs: clock() });
  const first = await cleanTransactions(admin.db, uid, plan.lease, { clock });
  assert.equal(first.outcome, 'stage-complete');

  const duplicate = await claimJob(admin.db, uid, { workerId: 'w2', nowMs: clock() });
  assert.deepEqual(duplicate, { claimed: false, reason: 'lease-held' });
  const again = await cleanTransactions(admin.db, uid, first.lease, { clock });
  assert.equal(again.outcome, 'stage-complete');
  assert.equal(again.deleted, 0);
  assert.equal((await job(uid)).stage, 'profile');
});

test('B2-09: batas halaman per invocation melepas lease tanpa attempt lalu dilanjutkan', async () => {
  const uid = await seedAccount({ transactions: 11 });
  const clock = ticking(t0);
  let plan = await claimJob(admin.db, uid, { workerId: 'w1', nowMs: clock() });
  const partial = await cleanTransactions(admin.db, uid, plan.lease, { pageSize: 3, maxPages: 2, clock });
  assert.equal(partial.outcome, 'yielded');
  assert.equal(partial.cursor, 'tx_005');
  let stored = await job(uid);
  assert.equal(stored.status, JobStatus.pending);
  assert.equal(stored.attempts, 0);
  assert.equal(stored.cursor, 'tx_005');
  assert.equal(stored.stage, 'transactions');
  assert.equal((await txCollection(uid).get()).size, 5);

  plan = await claimJob(admin.db, uid, { workerId: 'w1', nowMs: clock() });
  assert.equal(plan.claimed, true);
  const done = await cleanTransactions(admin.db, uid, plan.lease, { pageSize: 3, clock });
  assert.equal(done.outcome, 'stage-complete');
  assert.equal(done.deleted, 5);
  stored = await job(uid);
  assert.equal(stored.stage, 'profile');
});

test('B2-09: akun tanpa transaksi langsung maju ke tahap profil', async () => {
  const uid = await seedAccount();
  const clock = ticking(t0);
  const plan = await claimJob(admin.db, uid, { workerId: 'w1', nowMs: clock() });
  const done = await cleanTransactions(admin.db, uid, plan.lease, { clock });
  assert.equal(done.outcome, 'stage-complete');
  assert.equal(done.deleted, 0);
  assert.equal((await job(uid)).stage, 'profile');
});

// B2-11: tahap Auth job penghapusan pada Auth + Firestore Emulator (Admin SDK).
// User QA dibuat per tes dengan UID acak; tidak ada reset emulator.
import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { after, before, test } from 'node:test';
import { cleanAuth } from '../functions/src/deletion-auth.js';
import { claimJob } from '../functions/src/deletion-job-store.js';
import { JOB_COLLECTION, JobStatus } from '../functions/src/deletion-job.js';
import { cleanProfile } from '../functions/src/deletion-profile.js';
import { cleanTransactions } from '../functions/src/deletion-transactions.js';
import { adminServices } from './support/admin.mjs';

let admin;
before(() => { admin = adminServices(); });
after(() => admin.close());

const t0 = Date.UTC(2026, 10, 29, 3);
const ticking = (start) => { let now = start; return () => ++now; };
const QA_PASSWORD = `qa-${randomUUID()}`; // hanya Auth Emulator demo

async function seedAccount({ providers = ['password'] } = {}) {
  const uid = `qa-${randomUUID()}`;
  const email = `${uid}@example.test`;
  const withPassword = providers.includes('password');
  await admin.auth.createUser({ uid, email, ...(withPassword ? { password: QA_PASSWORD } : {}) });
  for (const providerId of providers.filter((p) => p !== 'password')) {
    await admin.auth.updateUser(uid, { providerToLink: { providerId, uid: `${providerId}-${uid}`, email } });
  }
  const db = admin.db;
  const writes = db.batch();
  writes.set(db.collection('accountLifecycle').doc(uid), {
    state: 'requested', previousState: 'none', requestId: 'req_00000001',
    requestedAtMs: t0, updatedAtMs: t0, version: 1,
  });
  writes.set(db.collection('users').doc(uid), { name: 'QA', revision: 1 });
  writes.set(db.collection('users').doc(uid).collection('transactions').doc('tx_1'), { amount: 1, revision: 1 });
  await writes.commit();
  return { uid, email };
}

/** Klaim + transaksi + profil selesai → lease pada tahap auth. */
async function atAuthStage(uid, clock) {
  const claim = await claimJob(admin.db, uid, { workerId: 'w1', nowMs: clock() });
  assert.equal(claim.claimed, true);
  const tx = await cleanTransactions(admin.db, uid, claim.lease, { clock });
  const profile = await cleanProfile(admin.db, uid, tx.lease, { clock });
  assert.equal(profile.outcome, 'stage-complete');
  return profile.lease;
}

const job = async (uid) => (await admin.db.collection(JOB_COLLECTION).doc(uid).get()).data();
const lifecycle = async (uid) => (await admin.db.collection('accountLifecycle').doc(uid).get()).data();
async function authUser(uid) {
  try { return await admin.auth.getUser(uid); } catch (e) {
    if (e.code === 'auth/user-not-found') return null;
    throw e;
  }
}

/** Admin Auth yang mencatat urutan panggilan dan dapat disuntik kegagalan. */
function recordingAuth(fail = {}) {
  const calls = [];
  const wrap = (name) => async (uid) => {
    calls.push(name);
    if (fail[name]) throw fail[name];
    return admin.auth[name](uid);
  };
  return {
    calls,
    getUser: wrap('getUser'), revokeRefreshTokens: wrap('revokeRefreshTokens'), deleteUser: wrap('deleteUser'),
  };
}

test('B2-11: urutan revoke → delete; freeze tetap; UID lain dan job aman dari data sensitif', async () => {
  const a = await seedAccount();
  const b = await seedAccount();
  const clock = ticking(t0);
  const lease = await atAuthStage(a.uid, clock);
  const auth = recordingAuth();

  const result = await cleanAuth(admin.db, auth, a.uid, lease, { clock });
  assert.equal(result.outcome, 'stage-complete');
  assert.equal(result.deleted, true);
  assert.deepEqual(auth.calls, ['getUser', 'revokeRefreshTokens', 'deleteUser', 'getUser']);
  assert.equal(await authUser(a.uid), null);
  const stored = await job(a.uid);
  assert.equal(stored.stage, 'done');
  assert.equal(stored.attempts, 0);
  // Completion milik B2-12: lifecycle tetap beku (processing).
  assert.equal((await lifecycle(a.uid)).state, 'processing');
  assert.ok(!JSON.stringify(stored).includes(a.email));
  assert.ok(!JSON.stringify(stored).includes(QA_PASSWORD));
  assert.notEqual(await authUser(b.uid), null);
});

test('B2-11: akun Google (OAuth) dihapus tanpa password; grant Google tidak diklaim server', async () => {
  const { uid } = await seedAccount({ providers: ['google.com'] });
  const clock = ticking(t0);
  const lease = await atAuthStage(uid, clock);
  const result = await cleanAuth(admin.db, admin.auth, uid, lease, { clock });
  assert.equal(result.outcome, 'stage-complete');
  assert.equal(await authUser(uid), null);
});

test('B2-11: revoke gagal tidak ditelan — user tidak dihapus, retry berhasil', async () => {
  const { uid } = await seedAccount();
  const clock = ticking(t0);
  const lease = await atAuthStage(uid, clock);
  const internal = Object.assign(new Error('boom'), { code: 'auth/internal-error' });
  const flaky = recordingAuth({ revokeRefreshTokens: internal });

  const failed = await cleanAuth(admin.db, flaky, uid, lease, { clock });
  assert.equal(failed.outcome, 'failed');
  assert.equal(failed.reason, 'auth/internal-error');
  assert.ok(!flaky.calls.includes('deleteUser'));
  assert.notEqual(await authUser(uid), null);
  let stored = await job(uid);
  assert.equal(stored.stage, 'auth');
  assert.equal(stored.cursor, null);
  assert.equal(stored.status, JobStatus.pending);

  const retryAt = stored.nextAttemptAtMs;
  const again = await claimJob(admin.db, uid, { workerId: 'w2', nowMs: retryAt });
  const done = await cleanAuth(admin.db, admin.auth, uid, again.lease, { clock: ticking(retryAt) });
  assert.equal(done.outcome, 'stage-complete');
  assert.equal(await authUser(uid), null);
  stored = await job(uid);
  assert.equal(stored.stage, 'done');
});

test('B2-11: crash setelah Auth delete sebelum checkpoint → retry user-not-found idempoten', async () => {
  const { uid } = await seedAccount();
  const clock = ticking(t0);
  const lease = await atAuthStage(uid, clock);
  const crashed = await cleanAuth(admin.db, admin.auth, uid, lease, {
    clock, onAuthDeleted: () => { throw new Error('crash'); },
  });
  assert.equal(crashed.outcome, 'failed');
  let stored = await job(uid);
  assert.equal(stored.stage, 'auth');
  assert.equal(stored.cursor, 'revoked');
  assert.equal(await authUser(uid), null);

  const retryAt = stored.nextAttemptAtMs;
  const again = await claimJob(admin.db, uid, { workerId: 'w2', nowMs: retryAt });
  const auth = recordingAuth();
  const done = await cleanAuth(admin.db, auth, uid, again.lease, { clock: ticking(retryAt) });
  assert.equal(done.outcome, 'stage-complete');
  assert.equal(done.deleted, false);
  // Retry tidak membuat user baru dan tidak memanggil revoke/delete lagi.
  assert.deepEqual(auth.calls, ['getUser', 'getUser']);
  assert.equal(await authUser(uid), null);
  stored = await job(uid);
  assert.equal(stored.stage, 'done');
  assert.equal((await lifecycle(uid)).state, 'processing');
});

test('B2-11: user Auth sudah tidak ada sejak awal → selesai tanpa error', async () => {
  const { uid } = await seedAccount();
  await admin.auth.deleteUser(uid);
  const clock = ticking(t0);
  const lease = await atAuthStage(uid, clock);
  const result = await cleanAuth(admin.db, admin.auth, uid, lease, { clock });
  assert.equal(result.outcome, 'stage-complete');
  assert.equal(result.deleted, false);
  assert.equal((await job(uid)).stage, 'done');
});

test('B2-11: provider tanpa adapter revoke server (apple.com) → gagal, user tetap; dengan adapter → lanjut', async () => {
  const { uid } = await seedAccount({ providers: ['apple.com'] });
  const clock = ticking(t0);
  const lease = await atAuthStage(uid, clock);
  const failed = await cleanAuth(admin.db, admin.auth, uid, lease, { clock });
  assert.equal(failed.outcome, 'failed');
  assert.equal(failed.reason, 'provider-revoke-unavailable:apple.com');
  assert.notEqual(await authUser(uid), null);

  const stored = await job(uid);
  const again = await claimJob(admin.db, uid, { workerId: 'w2', nowMs: stored.nextAttemptAtMs });
  const revoked = [];
  const done = await cleanAuth(admin.db, admin.auth, uid, again.lease, {
    clock: ticking(stored.nextAttemptAtMs),
    revokers: { 'apple.com': async ({ uid: target }) => { revoked.push(target); } },
  });
  assert.equal(done.outcome, 'stage-complete');
  assert.deepEqual(revoked, [uid]);
  assert.equal(await authUser(uid), null);
});

test('B2-11: tahap profil belum selesai → Auth tidak disentuh; lease basi ditolak', async () => {
  const { uid } = await seedAccount();
  const clock = ticking(t0);
  const claim = await claimJob(admin.db, uid, { workerId: 'w1', nowMs: clock() });
  const early = await cleanAuth(admin.db, admin.auth, uid, claim.lease, { clock });
  assert.deepEqual(early, { outcome: 'stage-not-reached', stage: 'transactions' });
  assert.notEqual(await authUser(uid), null);

  const tx = await cleanTransactions(admin.db, uid, claim.lease, { clock });
  await cleanProfile(admin.db, uid, tx.lease, { clock });
  const stale = await cleanAuth(admin.db, admin.auth, uid, tx.lease, { clock });
  assert.equal(stale.outcome, 'lease-lost');
  assert.notEqual(await authUser(uid), null);
  assert.equal((await job(uid)).attempts, 0);
});

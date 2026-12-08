// B2-13: E2E pipeline penghapusan — permintaan lewat callable di Functions
// Emulator, worker = scheduled function `sweepAccountDeletions` (handler yang
// sama), Auth/Firestore Emulator. Failure injection memakai data nyata
// (subkoleksi di luar inventory), bukan endpoint uji. Data QA UID acak.
import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { after, afterEach, before, test } from 'node:test';
import { initializeApp, deleteApp } from 'firebase/app';
import { getAuth, connectAuthEmulator, createUserWithEmailAndPassword } from 'firebase/auth';
import { getFirestore, connectFirestoreEmulator, doc, setDoc, terminate } from 'firebase/firestore';
import { getFunctions, connectFunctionsEmulator, httpsCallable } from 'firebase/functions';
import { JOB_COLLECTION, JobStatus } from '../functions/src/deletion-job.js';
import { sweepDeletionJobs } from '../functions/src/deletion-pipeline.js';
import { emulatorAddress, projectId, profile, transaction } from './support/emulator.mjs';
import { adminServices } from './support/admin.mjs';

const REGION = 'us-central1';
const password = `qa-${randomUUID()}`; // hanya Auth Emulator demo
const clients = [];
let admin;
let functionsModule;
before(async () => {
  admin = adminServices();
  // Entry point produksi (default app Admin terhubung ke emulator via env).
  functionsModule = await import('../functions/src/index.js');
});
after(() => admin.close());
afterEach(async () => {
  for (const { app, db } of clients.splice(0)) {
    try { await terminate(db); } finally { await deleteApp(app); }
  }
});

function functionsAddress() {
  const raw = process.env.FUNCTIONS_EMULATOR_HOST ?? process.env.FIREBASE_FUNCTIONS_EMULATOR_HOST ?? '127.0.0.1:5001';
  const url = new URL(raw.startsWith('http') ? raw : `http://${raw}`);
  assert.ok(['127.0.0.1', 'localhost'].includes(url.hostname), 'Tes hanya memakai emulator lokal.');
  return { host: url.hostname, port: Number(url.port) };
}

async function device() {
  const app = initializeApp({ projectId, apiKey: 'emulator-only', appId: 'emulator-only' }, `b213-${randomUUID()}`);
  const auth = getAuth(app);
  connectAuthEmulator(auth, emulatorAddress('FIREBASE_AUTH_EMULATOR_HOST').origin, { disableWarnings: true });
  const db = getFirestore(app);
  const fs = emulatorAddress('FIRESTORE_EMULATOR_HOST');
  connectFirestoreEmulator(db, fs.host, fs.port);
  const functions = getFunctions(app, REGION);
  const fn = functionsAddress();
  connectFunctionsEmulator(functions, fn.host, fn.port);
  const call = (name, data) => httpsCallable(functions, name)(data).then((r) => r.data);
  clients.push({ app, db });
  const { user } = await createUserWithEmailAndPassword(auth, `${randomUUID()}@example.test`, password);
  return { db, call, uid: user.uid };
}

const rid = () => `req_${randomUUID().replaceAll('-', '')}`;
const userRef = (uid) => admin.db.collection('users').doc(uid);
const lifecycle = async (uid) => (await admin.db.collection('accountLifecycle').doc(uid).get()).data();
const job = async (uid) => (await admin.db.collection(JOB_COLLECTION).doc(uid).get()).data();
async function authUser(uid) {
  try { return await admin.auth.getUser(uid); } catch (e) {
    if (e.code === 'auth/user-not-found') return null;
    throw e;
  }
}

async function seedData(uid, { transactions = 0, nested = false, unknown = false } = {}) {
  const user = userRef(uid);
  let batch = admin.db.batch();
  let n = 0;
  const add = async (ref, data) => {
    batch.set(ref, data);
    if (++n % 400 === 0) { await batch.commit(); batch = admin.db.batch(); }
  };
  await add(user, { name: 'QA', revision: 1 });
  for (let i = 0; i < transactions; i++) {
    await add(user.collection('transactions').doc(`tx_${String(i).padStart(4, '0')}`), { amount: 1, revision: 1 });
  }
  if (nested) await add(user.collection('transactions').doc('tx_0001').collection('attachments').doc('a1'), { n: 1 });
  if (unknown) await add(user.collection('notes').doc('n1'), { text: 'di luar inventory' });
  await batch.commit();
}

/** Sweep berulang (sisa data uji lain ikut tersapu) sampai [uid] diproses. */
async function sweepFor(uid, options = {}, rounds = 6) {
  for (let i = 0; i < rounds; i++) {
    const result = (await sweepDeletionJobs(admin.db, admin.auth, options)).find((r) => r.uid === uid);
    if (result) return result;
  }
  return null;
}

async function assertGone(uid) {
  assert.equal((await userRef(uid).get()).exists, false);
  assert.deepEqual((await userRef(uid).listCollections()).map((c) => c.id), []);
  assert.equal(await authUser(uid), null);
}

test('B2-13: permintaan nyata → scheduled function → completed (multi-batch + nested + Auth)', async () => {
  const a = await device();
  const other = await device();
  await setDoc(doc(other.db, 'users', other.uid), profile());
  await seedData(a.uid, { transactions: 450, nested: true });
  await a.call('requestAccountDeletion', { requestId: rid() });
  assert.equal((await lifecycle(a.uid)).state, 'requested'); // belum diproses sampai sweep

  for (let i = 0; i < 6 && (await lifecycle(a.uid)).state !== 'completed'; i++) {
    await functionsModule.sweepAccountDeletions.run({ scheduleTime: new Date().toISOString() });
  }
  assert.equal((await lifecycle(a.uid)).state, 'completed');
  await assertGone(a.uid);
  const stored = await job(a.uid);
  assert.equal(stored.status, JobStatus.done);
  assert.equal(stored.attempts, 0);
  // Akun lain tidak tersentuh.
  assert.equal((await userRef(other.uid).get()).exists, true);
  assert.notEqual(await authUser(other.uid), null);
});

test('B2-13: kegagalan tahap → pause beku dengan checkpoint, backoff dihormati, lalu resume sampai selesai', async () => {
  const a = await device();
  await seedData(a.uid, { transactions: 30, unknown: true });
  await a.call('requestAccountDeletion', { requestId: rid() });

  const failed = await sweepFor(a.uid);
  assert.equal(failed.outcome, 'failed');
  assert.equal(failed.stage, 'profile');
  assert.equal(failed.reason, 'unknown-subcollection:notes');
  let stored = await job(a.uid);
  assert.equal(stored.stage, 'profile'); // transaksi sudah bersih dan di-checkpoint
  assert.equal(stored.attempts, 1);
  assert.equal((await lifecycle(a.uid)).state, 'processing');
  assert.equal((await userRef(a.uid).collection('transactions').get()).size, 0);
  assert.equal((await userRef(a.uid).get()).exists, true);
  assert.notEqual(await authUser(a.uid), null);
  // Freeze tetap: perangkat tidak dapat menulis selama pause.
  await assert.rejects(setDoc(doc(a.db, 'users', a.uid, 'transactions', 'x'), transaction()),
    { code: 'permission-denied' });

  // Sebelum backoff habis: tidak diproses.
  const early = await sweepDeletionJobs(admin.db, admin.auth, { clock: () => stored.nextAttemptAtMs - 1000 });
  assert.equal(early.find((r) => r.uid === a.uid), undefined);
  assert.equal((await job(a.uid)).attempts, 1);

  // Operator/pemilik data menyelesaikan penyebabnya; sweep berikutnya melanjutkan.
  await userRef(a.uid).collection('notes').doc('n1').delete();
  const at = stored.nextAttemptAtMs;
  const resumed = await sweepFor(a.uid, { clock: () => at });
  assert.equal(resumed.outcome, 'completed');
  await assertGone(a.uid);
  stored = await job(a.uid);
  assert.equal(stored.attempts, 1);
});

test('B2-13: yield karena batas per invocation dilanjutkan sweep berikutnya', async () => {
  const a = await device();
  await seedData(a.uid, { transactions: 12 });
  await a.call('requestAccountDeletion', { requestId: rid() });
  const transactionOptions = { pageSize: 5, maxPages: 1 };
  const outcomes = [];
  for (let i = 0; i < 6; i++) {
    const r = await sweepFor(a.uid, { transactionOptions });
    outcomes.push(r.outcome);
    if (r.outcome === 'completed') break;
  }
  // 12 transaksi, 1 halaman (5) per invocation: 5 + 5 + 2, lalu halaman kosong → selesai.
  assert.deepEqual(outcomes, ['yielded', 'yielded', 'yielded', 'completed']);
  await assertGone(a.uid);
  assert.equal((await job(a.uid)).attempts, 0);
});

test('B2-13: race cancel vs sweep — hasil selalu konsisten', async () => {
  const a = await device();
  await seedData(a.uid, { transactions: 3 });
  await a.call('requestAccountDeletion', { requestId: rid() });
  const [cancel] = await Promise.allSettled([
    a.call('cancelAccountDeletion', {}),
    sweepFor(a.uid, {}, 2),
  ]);
  if (cancel.status === 'fulfilled') {
    // Batal menang: tidak ada data yang dihapus, write terbuka lagi.
    assert.equal((await lifecycle(a.uid)).state, 'cancelled');
    assert.equal((await userRef(a.uid).collection('transactions').get()).size, 3);
    assert.notEqual(await authUser(a.uid), null);
    await setDoc(doc(a.db, 'users', a.uid, 'transactions', 'after-cancel'), transaction());
  } else {
    // Worker menang: cancel ditolak dan proses berjalan sampai selesai.
    assert.equal(cancel.reason.details?.reason, 'deletion-not-cancellable');
    for (let i = 0; i < 3 && (await lifecycle(a.uid)).state !== 'completed'; i++) await sweepFor(a.uid);
    assert.equal((await lifecycle(a.uid)).state, 'completed');
    await assertGone(a.uid);
  }
});

test('B2-13: sweep ganda bersamaan (duplikat) — satu proses, tanpa kegagalan', async () => {
  const a = await device();
  await seedData(a.uid, { transactions: 20 });
  await a.call('requestAccountDeletion', { requestId: rid() });
  const runs = await Promise.all([1, 2, 3].map(() => sweepDeletionJobs(admin.db, admin.auth)));
  const mine = runs.flat().filter((r) => r.uid === a.uid);
  assert.ok(mine.every((r) => ['completed', 'not-claimed', 'lease-lost'].includes(r.outcome)), JSON.stringify(mine));
  for (let i = 0; i < 3 && (await lifecycle(a.uid)).state !== 'completed'; i++) await sweepFor(a.uid);
  assert.equal((await lifecycle(a.uid)).state, 'completed');
  assert.equal((await job(a.uid)).attempts, 0);
  await assertGone(a.uid);
});

test('B2-13: job lewat deadline ditutup failed (beku, owner operations) dan tidak disapu ulang', async () => {
  const uid = `qa-${randomUUID()}`;
  const old = Date.now() - 2 * 24 * 60 * 60 * 1000;
  await admin.db.collection('accountLifecycle').doc(uid).set({
    state: 'processing', previousState: 'requested', requestId: 'req_00000001',
    requestedAtMs: old, updatedAtMs: old, version: 2,
  });
  await admin.db.collection(JOB_COLLECTION).doc(uid).set({
    uid, requestId: 'req_00000001', stage: 'transactions', cursor: null, status: JobStatus.pending,
    attempts: 2, leaseOwner: null, leaseExpiresAtMs: 0, nextAttemptAtMs: old + 1000, version: 5,
    createdAtMs: old, updatedAtMs: old, deadlineAtMs: old + 24 * 60 * 60 * 1000, lastError: null,
  });
  const result = await sweepFor(uid);
  assert.deepEqual({ outcome: result.outcome, reason: result.reason }, { outcome: 'expired', reason: 'deadline-exceeded' });
  const stored = await job(uid);
  assert.equal(stored.status, JobStatus.failed);
  assert.equal(stored.recoveryOwner, 'operations');
  assert.equal((await lifecycle(uid)).state, 'failed');
  const again = await sweepDeletionJobs(admin.db, admin.auth);
  assert.equal(again.find((r) => r.uid === uid), undefined);
});

test('B2-13: entry point hanya callable + scheduler; tidak ada endpoint reset/force-complete', () => {
  const exported = Object.keys(functionsModule).sort();
  assert.deepEqual(exported, [
    'REGION', 'cancelAccountDeletion', 'getAccountDeletionStatus', 'requestAccountDeletion', 'sendAiChatMessage', 'sweepAccountDeletions',
  ]);
});

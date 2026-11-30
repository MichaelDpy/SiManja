// B2-12: pipeline penghapusan sampai tombstone `completed`, lalu replay token
// lama dan pending write lewat client sungguhan (Firestore + callable) pada
// Auth/Firestore/Functions Emulator. Emulator bukan bukti rules/IAM deployed.
import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { after, afterEach, before, test } from 'node:test';
import { initializeApp, deleteApp } from 'firebase/app';
import { getAuth, connectAuthEmulator, createUserWithEmailAndPassword } from 'firebase/auth';
import {
  getFirestore, connectFirestoreEmulator, doc, setDoc, disableNetwork, enableNetwork, terminate,
} from 'firebase/firestore';
import { getFunctions, connectFunctionsEmulator, httpsCallable } from 'firebase/functions';
import { cleanAuth } from '../functions/src/deletion-auth.js';
import { completeDeletion } from '../functions/src/deletion-complete.js';
import { claimJob } from '../functions/src/deletion-job-store.js';
import { JOB_COLLECTION, JobStatus } from '../functions/src/deletion-job.js';
import { cleanProfile } from '../functions/src/deletion-profile.js';
import { cleanTransactions } from '../functions/src/deletion-transactions.js';
import { emulatorAddress, projectId, profile, transaction } from './support/emulator.mjs';
import { adminServices } from './support/admin.mjs';

const REGION = 'us-central1';
const password = `qa-${randomUUID()}`; // hanya Auth Emulator demo
const t0 = Date.UTC(2026, 10, 29, 3);
const ticking = (start) => { let now = start; return () => ++now; };
const clients = [];
let admin;
before(() => { admin = adminServices(); });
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

/** Perangkat pengguna: sesi Auth + Firestore + callable dengan token yang tersimpan. */
async function device() {
  const app = initializeApp({ projectId, apiKey: 'emulator-only', appId: 'emulator-only' }, `b212-${randomUUID()}`);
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
  return { app, db, call, uid: user.uid };
}

const rid = () => `req_${randomUUID().replaceAll('-', '')}`;
const denied = (promise) => assert.rejects(promise, { code: 'permission-denied' });
const fails = (promise, code, reason) => assert.rejects(promise, (error) => {
  assert.equal(error.code, `functions/${code}`);
  if (reason) assert.equal(error.details?.reason, reason);
  return true;
});

/** Worker Admin menjalankan semua tahap sampai completed (pemicu = B2-13). */
async function runPipeline(uid) {
  const clock = ticking(t0);
  const claim = await claimJob(admin.db, uid, { workerId: 'w1', nowMs: clock() });
  assert.equal(claim.claimed, true);
  const tx = await cleanTransactions(admin.db, uid, claim.lease, { clock });
  const prof = await cleanProfile(admin.db, uid, tx.lease, { clock });
  const auth = await cleanAuth(admin.db, admin.auth, uid, prof.lease, { clock });
  assert.equal(auth.outcome, 'stage-complete');
  const done = await completeDeletion(admin.db, uid, auth.lease, { clock });
  return { done, lease: auth.lease, clock };
}

const lifecycle = async (uid) => (await admin.db.collection('accountLifecycle').doc(uid).get()).data();

test('B2-12: pipeline sampai completed; tombstone minimum dipertahankan', async () => {
  const a = await device();
  await setDoc(doc(a.db, 'users', a.uid), profile());
  await setDoc(doc(a.db, 'users', a.uid, 'transactions', 't1'), transaction());
  await a.call('requestAccountDeletion', { requestId: rid() });

  const { done, lease, clock } = await runPipeline(a.uid);
  assert.equal(done.outcome, 'completed');
  const tomb = await lifecycle(a.uid);
  assert.equal(tomb.state, 'completed');
  assert.deepEqual(Object.keys(tomb).sort(), [
    'completedAtMs', 'previousState', 'requestId', 'requestedAtMs', 'state', 'updatedAtMs', 'version',
  ]);
  const job = (await admin.db.collection(JOB_COLLECTION).doc(a.uid).get()).data();
  assert.equal(job.status, JobStatus.done);
  // Retry/event duplikat: tidak mengubah tombstone.
  assert.deepEqual(await completeDeletion(admin.db, a.uid, lease, { clock }), { outcome: 'already-completed' });
  assert.equal((await lifecycle(a.uid)).version, tomb.version);
  assert.deepEqual(await claimJob(admin.db, a.uid, { workerId: 'w9', nowMs: clock() }),
    { claimed: false, reason: 'lifecycle-completed' });
});

test('B2-12: token lama dan pending write tidak merekreasi users/transactions setelah completed', async () => {
  const a = await device();
  await setDoc(doc(a.db, 'users', a.uid), profile());
  await a.call('requestAccountDeletion', { requestId: rid() });

  // Perangkat offline menumpuk write sebelum worker berjalan.
  await disableNetwork(a.db);
  const pendingProfile = setDoc(doc(a.db, 'users', a.uid), profile());
  const pendingTx = setDoc(doc(a.db, 'users', a.uid, 'transactions', 'offline'), transaction());

  const { done } = await runPipeline(a.uid);
  assert.equal(done.outcome, 'completed');

  // Online lagi dengan token lama (user Auth sudah dihapus): semua ditolak rules.
  await enableNetwork(a.db);
  await denied(pendingProfile);
  await denied(pendingTx);
  await denied(setDoc(doc(a.db, 'users', a.uid), profile()));
  await denied(setDoc(doc(a.db, 'users', a.uid, 'transactions', 'replay'), transaction()));
  assert.equal((await admin.db.collection('users').doc(a.uid).get()).exists, false);
  assert.deepEqual((await admin.db.collection('users').doc(a.uid).listCollections()).map((c) => c.id), []);
});

test('B2-12: callable dengan token lama tidak membuka ulang dan status tidak membocorkan akun lain', async () => {
  const a = await device();
  const b = await device();
  const requestId = rid();
  await a.call('requestAccountDeletion', { requestId });
  await runPipeline(a.uid);

  await fails(a.call('requestAccountDeletion', { requestId: rid() }), 'permission-denied', 'account-not-found');
  await fails(a.call('cancelAccountDeletion', {}), 'failed-precondition', 'deletion-not-cancellable');
  await fails(a.call('getAccountDeletionStatus', { uid: b.uid }), 'invalid-argument', 'invalid-payload');
  const status = await a.call('getAccountDeletionStatus', {});
  assert.equal(status.state, 'completed');
  assert.equal(status.requestId, requestId);
  assert.equal((await lifecycle(a.uid)).state, 'completed');
  // Field uid tambahan ditolak; setiap akun hanya mendapat status token sendiri.
  await fails(b.call('getAccountDeletionStatus', { uid: a.uid }), 'invalid-argument', 'invalid-payload');
  assert.deepEqual(await b.call('getAccountDeletionStatus', {}), { state: 'none' });
});

test('B2-12: completed tidak ditulis sebelum semua tahap selesai', async () => {
  const a = await device();
  await setDoc(doc(a.db, 'users', a.uid), profile());
  await a.call('requestAccountDeletion', { requestId: rid() });
  const clock = ticking(t0);
  const claim = await claimJob(admin.db, a.uid, { workerId: 'w1', nowMs: clock() });
  const tx = await cleanTransactions(admin.db, a.uid, claim.lease, { clock });
  const early = await completeDeletion(admin.db, a.uid, tx.lease, { clock });
  assert.deepEqual(early, { outcome: 'stage-not-reached' });
  assert.equal((await lifecycle(a.uid)).state, 'processing');
  const job = (await admin.db.collection(JOB_COLLECTION).doc(a.uid).get()).data();
  assert.equal(job.attempts, 0);
  assert.equal(job.stage, 'profile');
});

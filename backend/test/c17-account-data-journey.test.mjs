// C17: composed real SDK journeys, not proof of deployed/cloud/native AI.
import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { before, after, afterEach, test } from 'node:test';
import { initializeApp, deleteApp } from 'firebase/app';
import { getAuth, connectAuthEmulator, createUserWithEmailAndPassword,
  signInWithEmailAndPassword, signOut } from 'firebase/auth';
import { getFirestore, connectFirestoreEmulator, doc, collection, setDoc,
  getDocFromServer, getDocsFromServer, updateDoc, deleteDoc, serverTimestamp,
  Timestamp, disableNetwork, enableNetwork, terminate } from 'firebase/firestore';
import { getFunctions, connectFunctionsEmulator, httpsCallable } from 'firebase/functions';
import { emulatorAddress, projectId, profile } from './support/emulator.mjs';
import { adminServices } from './support/admin.mjs';
import { historyQuery } from './support/transaction-query.mjs';
import { claimJob } from '../functions/src/deletion-job-store.js';
import { JOB_COLLECTION } from '../functions/src/deletion-job.js';
import { cleanTransactions } from '../functions/src/deletion-transactions.js';
import { cleanProfile } from '../functions/src/deletion-profile.js';
import { cleanAuth } from '../functions/src/deletion-auth.js';
import { completeDeletion } from '../functions/src/deletion-complete.js';

const password = 'C17-Synthetic-Password123!';
const clients = [];
const owners = new Set();
let admin;
before(() => {
  // Fail before constructing clients/Admin SDK if any host is not loopback.
  for (const name of ['FIREBASE_AUTH_EMULATOR_HOST', 'FIRESTORE_EMULATOR_HOST', 'FUNCTIONS_EMULATOR_HOST']) emulatorAddress(name);
  assert.ok(projectId.startsWith('demo-'));
  admin = adminServices();
});
afterEach(async () => {
  for (const client of clients.splice(0)) {
    await terminate(client.db);
    await deleteApp(client.app);
  }
  for (const uid of owners) {
    await admin.db.recursiveDelete(admin.db.doc(`users/${uid}`));
    try { await admin.auth.deleteUser(uid); }
    catch (error) { if (error.code !== 'auth/user-not-found') throw error; }
  }
  owners.clear();
});
after(async () => admin?.close());

async function device() {
  const app = initializeApp({ projectId, apiKey: 'emulator-only', appId: 'emulator-only' }, `c17-${randomUUID()}`);
  const auth = getAuth(app);
  connectAuthEmulator(auth, emulatorAddress('FIREBASE_AUTH_EMULATOR_HOST').origin, { disableWarnings: true });
  const db = getFirestore(app);
  const fs = emulatorAddress('FIRESTORE_EMULATOR_HOST');
  connectFirestoreEmulator(db, fs.host, fs.port);
  const functions = getFunctions(app, 'us-central1');
  const fn = emulatorAddress('FUNCTIONS_EMULATOR_HOST');
  connectFunctionsEmulator(functions, fn.host, fn.port);
  const client = { app, auth, db,
    call: (name, data) => httpsCallable(functions, name)(data).then((r) => r.data),
  };
  clients.push(client);
  const email = `c17-${randomUUID()}@example.test`;
  const { user } = await createUserWithEmailAndPassword(auth, email, password);
  owners.add(user.uid);
  return { ...client, uid: user.uid, email };
}
function transaction(amount, income = true, day = 29) {
  return { amount, isIncome: income, category: income ? 'Gaji' : 'Makanan',
    description: 'C17 synthetic fixture', date: Timestamp.fromDate(new Date(Date.UTC(2026, 10, day))),
    dateVersion: 2, revision: 1, createdAt: serverTimestamp(), updatedAt: serverTimestamp() };
}
const txRef = (client, id) => doc(client.db, 'users', client.uid, 'transactions', id);
const denied = (promise) => assert.rejects(promise, { code: 'permission-denied' });

test('C17: Auth/profile/CRUD/query/version/offline A→B→A preserve ownership and legacy visibility', async () => {
  const a = await device();
  const b = await device();
  await setDoc(doc(a.db, 'users', a.uid), { ...profile(), name: 'Owner A' });
  await setDoc(doc(b.db, 'users', b.uid), { ...profile(), name: 'Owner B' });
  await setDoc(txRef(a, 'income'), transaction(1000));
  await setDoc(txRef(a, 'expense'), transaction(250, false, 30));
  await setDoc(txRef(b, 'private-b'), transaction(73));
  const base = (await getDocFromServer(txRef(a, 'expense'))).data();
  await updateDoc(txRef(a, 'expense'), { amount: 300, revision: 2, updatedAt: serverTimestamp() });
  await denied(updateDoc(txRef(a, 'expense'), { amount: 999, revision: 2, updatedAt: serverTimestamp() }));
  const edited = (await getDocFromServer(txRef(a, 'expense'))).data();
  assert.ok(edited.createdAt.isEqual(base.createdAt));
  assert.equal(edited.amount, 300);
  const canonical = await getDocsFromServer(historyQuery(a.db, a.uid,
    { from: '2026-11-01', until: '2026-12-01', pageSize: 50 }));
  assert.equal(canonical.size, 2);
  assert.equal(canonical.docs.reduce((sum, row) => sum + BigInt(row.data().isIncome ? row.data().amount : -row.data().amount), 0n), 700n);

  // Historical Admin fixture bypasses today's writer schema intentionally.
  await admin.db.doc(`users/${a.uid}/transactions/legacy`).set({ amount: 13,
    isIncome: true, category: 'Gaji', description: 'Historical fixture',
    date: new Date('2020-01-01T08:15:00Z'), createdAt: new Date(), updatedAt: new Date() });
  assert.equal((await getDocsFromServer(collection(a.db, 'users', a.uid, 'transactions'))).size, 3);
  assert.equal((await getDocsFromServer(historyQuery(a.db, a.uid, { pageSize: 50 }))).size, 2);
  await assert.rejects(b.call('getAccountDeletionStatus', { uid: a.uid }), { code: 'functions/invalid-argument' });
  await denied(getDocFromServer(doc(b.db, 'users', a.uid)));
  await disableNetwork(a.db);
  const queued = setDoc(txRef(a, 'offline-a'), transaction(77)).then(
    () => 'accepted', (error) => error.code);
  await signOut(a.auth);
  await signInWithEmailAndPassword(a.auth, b.email, password);
  await enableNetwork(a.db);
  await denied(getDocFromServer(doc(a.db, 'users', a.uid)));
  const bRows = await getDocsFromServer(collection(a.db, 'users', b.uid, 'transactions'));
  assert.deepEqual(bRows.docs.map((row) => row.id), ['private-b']);
  assert.equal((await getDocFromServer(doc(a.db, 'users', b.uid))).data().name, 'Owner B');
  await signOut(a.auth);
  await signInWithEmailAndPassword(a.auth, a.email, password);
  // Logout is not cancellation: the SDK may resume A's own queued mutation.
  assert.equal(await queued, 'accepted');
  assert.equal((await getDocFromServer(txRef(a, 'offline-a'))).data().amount, 77);
  await deleteDoc(txRef(a, 'expense'));
  assert.equal((await getDocFromServer(txRef(a, 'expense'))).exists(), false);
  assert.equal((await getDocFromServer(doc(a.db, 'users', a.uid))).data().name, 'Owner A');
  assert.equal((await getDocFromServer(txRef(b, 'private-b'))).data().amount, 73);
});

test('C17: nested/orphan deletion resumes after checkpoint failure without touching the other UID', async () => {
  const a = await device();
  const b = await device();
  await setDoc(doc(a.db, 'users', a.uid), profile());
  await setDoc(doc(b.db, 'users', b.uid), profile());
  await setDoc(txRef(b, 'survivor'), transaction(73));
  for (let i = 0; i < 7; i++) await setDoc(txRef(a, `row-${i}`), transaction(i + 1));
  const nested = `users/${a.uid}/transactions/row-0/attachments/file/notes/deep`;
  const orphan = `users/${a.uid}/transactions/ghost/notes/orphan`;
  await admin.db.doc(nested).set({ synthetic: true });
  await admin.db.doc(orphan).set({ synthetic: true });
  const bBefore = (await admin.db.doc(`users/${b.uid}/transactions/survivor`).get()).data();
  await disableNetwork(a.db);
  const queued = setDoc(txRef(a, 'queued-before-freeze'), transaction(77)).then(
    () => 'accepted', (error) => error.code);
  await a.call('requestAccountDeletion', { requestId: `req_${randomUUID().replaceAll('-', '')}` });
  await assert.rejects(b.call('cancelAccountDeletion', { uid: a.uid }), { code: 'functions/invalid-argument' });
  let now = Date.now();
  let clock = () => ++now;
  let claim = await claimJob(admin.db, a.uid, { workerId: 'c17-first', nowMs: clock() });
  assert.equal(claim.claimed, true);
  const failure = await cleanTransactions(admin.db, a.uid, claim.lease, {
    pageSize: 2, clock, onPageDeleted: () => { throw new Error('injected-after-delete-before-checkpoint'); },
  });
  assert.equal(failure.outcome, 'failed');
  const pending = (await admin.db.collection(JOB_COLLECTION).doc(a.uid).get()).data();
  assert.equal(pending.attempts, 1);
  now = pending.nextAttemptAtMs;
  claim = await claimJob(admin.db, a.uid, { workerId: 'c17-retry', nowMs: clock() });
  assert.equal(claim.claimed, true);
  const transactions = await cleanTransactions(admin.db, a.uid, claim.lease, { pageSize: 2, clock });
  assert.equal(transactions.outcome, 'stage-complete');
  const profileResult = await cleanProfile(admin.db, a.uid, transactions.lease, { clock });
  assert.equal(profileResult.outcome, 'stage-complete');
  const authResult = await cleanAuth(admin.db, admin.auth, a.uid, profileResult.lease, { clock });
  assert.equal(authResult.outcome, 'stage-complete');
  assert.equal((await completeDeletion(admin.db, a.uid, authResult.lease, { clock })).outcome, 'completed');
  assert.equal((await completeDeletion(admin.db, a.uid, authResult.lease, { clock })).outcome, 'already-completed');
  assert.equal((await admin.db.doc(nested).get()).exists, false);
  assert.equal((await admin.db.doc(orphan).get()).exists, false);
  assert.equal((await admin.db.doc(`users/${a.uid}`).get()).exists, false);
  await assert.rejects(admin.auth.getUser(a.uid), { code: 'auth/user-not-found' });
  assert.deepEqual((await admin.db.doc(`users/${b.uid}/transactions/survivor`).get()).data(), bBefore);
  assert.ok(await admin.auth.getUser(b.uid));
  assert.equal((await b.call('getAccountDeletionStatus', {})).state, 'none');
  await enableNetwork(a.db);
  assert.equal(await queued, 'permission-denied');
  // Existing rules allow an owner's read even with a retained old token;
  // after cleanup that read must be empty, while recreating data stays denied.
  assert.equal((await getDocFromServer(doc(a.db, 'users', a.uid))).exists(), false);
  await denied(setDoc(txRef(a, 'resurrection'), transaction(88)));
  assert.equal((await getDocFromServer(txRef(b, 'survivor'))).data().amount, 73);
});

// B2-16: alur web hapus akun dengan Firebase JS SDK sungguhan (adapter yang
// sama bentuknya dengan main.js) terhadap Auth + Functions Emulator.
import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { afterEach, test } from 'node:test';
import { initializeApp, deleteApp } from 'firebase/app';
import {
  getAuth, connectAuthEmulator, createUserWithEmailAndPassword, signInWithEmailAndPassword, signOut,
} from 'firebase/auth';
import { getFunctions, connectFunctionsEmulator, httpsCallable } from 'firebase/functions';
import { createDeletionFlow } from '../hosting/account-deletion/deletion-web.js';
import { emulatorAddress, projectId } from './support/emulator.mjs';

const REGION = 'us-central1';
const password = `Qa-${randomUUID()}`; // hanya Auth Emulator demo
const apps = [];
afterEach(async () => {
  for (const app of apps.splice(0)) await deleteApp(app);
});

function functionsAddress() {
  const raw = process.env.FUNCTIONS_EMULATOR_HOST ?? process.env.FIREBASE_FUNCTIONS_EMULATOR_HOST ?? '127.0.0.1:5001';
  const url = new URL(raw.startsWith('http') ? raw : `http://${raw}`);
  assert.ok(['127.0.0.1', 'localhost'].includes(url.hostname), 'Tes hanya memakai emulator lokal.');
  return { host: url.hostname, port: Number(url.port) };
}

/** Browser baru (tanpa sesi) + adapter seperti main.js. */
function browser() {
  const app = initializeApp({ projectId, apiKey: 'emulator-only', appId: 'emulator-only' }, `web-${randomUUID()}`);
  apps.push(app);
  const auth = getAuth(app);
  connectAuthEmulator(auth, emulatorAddress('FIREBASE_AUTH_EMULATOR_HOST').origin, { disableWarnings: true });
  const functions = getFunctions(app, REGION);
  const fn = functionsAddress();
  connectFunctionsEmulator(functions, fn.host, fn.port);
  const calls = [];
  const flow = createDeletionFlow({
    signInWithPassword: (email, pw) => signInWithEmailAndPassword(auth, email, pw),
    signInWithGoogle: () => Promise.reject(Object.assign(new Error('n/a'), { code: 'auth/operation-not-supported-in-this-environment' })),
    signOut: () => signOut(auth),
    currentUser: () => auth.currentUser,
    call: async (name, data) => {
      calls.push(name);
      return (await httpsCallable(functions, name)(data)).data;
    },
  });
  return { app, auth, flow, calls };
}

async function account() {
  const email = `${randomUUID()}@example.test`;
  const setup = browser();
  const { user } = await createUserWithEmailAndPassword(setup.auth, email, password);
  await signOut(setup.auth);
  return { email, uid: user.uid };
}

test('B2-16: tanpa login tidak ada panggilan; kredensial salah/akun tak ada → pesan sama, tanpa sesi', async () => {
  const { email } = await account();
  const web = browser();
  assert.equal((await web.flow.refresh()).ok, false);
  assert.equal((await web.flow.request(true)).ok, false);
  assert.deepEqual(web.calls, []);

  const wrong = await web.flow.signIn(email, 'salah-sekali-123');
  const missing = await web.flow.signIn(`${randomUUID()}@example.test`, password);
  assert.equal(wrong.ok, false);
  assert.equal(missing.ok, false);
  assert.equal(wrong.message, missing.message);
  assert.equal(web.auth.currentUser, null);
  assert.deepEqual(web.calls, []);
});

test('B2-16: pemilik akun login → status none → kirim (setelah centang) → requested → batal', async () => {
  const { email, uid } = await account();
  const web = browser();
  const signedIn = await web.flow.signIn(email, password);
  assert.equal(signedIn.ok, true);
  assert.equal(signedIn.status.state, 'none');
  assert.equal(web.auth.currentUser.uid, uid);

  assert.equal((await web.flow.request(false)).ok, false);
  const requested = await web.flow.request(true);
  assert.equal(requested.ok, true);
  assert.equal(requested.status.state, 'requested');
  assert.equal(requested.status.requestId, web.flow.attemptId);

  // Kirim ulang (mis. klik lagi setelah jaringan putus) = proses yang sama.
  const again = await web.flow.request(true);
  assert.equal(again.status.requestId, requested.status.requestId);
  assert.equal(again.status.created, false);

  const cancelled = await web.flow.cancel();
  assert.equal(cancelled.status.state, 'cancelled');
  assert.equal((await web.flow.refresh()).status.state, 'cancelled');
});

test('B2-16: status tidak membocorkan akun lain', async () => {
  const a = await account();
  const b = await account();
  const webA = browser();
  await webA.flow.signIn(a.email, password);
  await webA.flow.request(true);

  const webB = browser();
  const statusB = await webB.flow.signIn(b.email, password);
  assert.deepEqual(statusB.status, { state: 'none' });
});

test('B2-16: akun dinonaktifkan tidak dapat meminta penghapusan lewat web', async () => {
  const { email, uid } = await account();
  const web = browser();
  await web.flow.signIn(email, password);
  const { origin } = emulatorAddress('FIREBASE_AUTH_EMULATOR_HOST');
  const response = await fetch(`${origin}/identitytoolkit.googleapis.com/v1/projects/${projectId}/accounts:update`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', Authorization: 'Bearer owner' },
    body: JSON.stringify({ localId: uid, disableUser: true }),
    signal: AbortSignal.timeout(5000),
  });
  assert.equal(response.status, 200);
  const refused = await web.flow.request(true);
  assert.equal(refused.ok, false);
  assert.match(refused.message, /dinonaktifkan/);
});

test('B2-16: keluar menghapus sesi; tindakan berikutnya tidak memanggil server', async () => {
  const { email } = await account();
  const web = browser();
  await web.flow.signIn(email, password);
  const before = web.calls.length;
  await web.flow.signOut();
  assert.equal(web.auth.currentUser, null);
  assert.equal((await web.flow.request(true)).ok, false);
  assert.equal(web.calls.length, before);
});

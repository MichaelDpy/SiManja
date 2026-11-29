import assert from 'node:assert/strict';
import { createRequire } from 'node:module';
import { randomUUID } from 'node:crypto';
import { projectId } from './emulator.mjs';

// firebase-admin dipasang di backend/functions (bukan di tooling tes).
const require = createRequire(new URL('../../functions/package.json', import.meta.url));
const { initializeApp, deleteApp } = require('firebase-admin/app');
const { getFirestore } = require('firebase-admin/firestore');
const { getAuth } = require('firebase-admin/auth');

/** Admin Firestore khusus Firestore Emulator project demo. */
export function adminFirestore() {
  assert.ok(projectId.startsWith('demo-'), 'Hanya project demo.');
  assert.ok(process.env.FIRESTORE_EMULATOR_HOST, 'Jalankan lewat npm.cmd test (emulator).');
  const app = initializeApp({ projectId }, `admin-${randomUUID()}`);
  return { app, db: getFirestore(app), close: () => deleteApp(app) };
}

/** Admin Firestore + Auth khusus emulator project demo (B2-11). */
export function adminServices() {
  assert.ok(process.env.FIREBASE_AUTH_EMULATOR_HOST, 'Jalankan dengan Auth Emulator.');
  const services = adminFirestore();
  return { ...services, auth: getAuth(services.app) };
}

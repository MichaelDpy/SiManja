import assert from 'node:assert/strict';
import { test } from 'node:test';
import { createServer } from 'node:http';
import { createRequire } from 'node:module';
import { callableAppCheckOptions } from '../functions/src/app-check.js';

test('App Check cloud is enforced; only a complete loopback demo emulator can skip attestation', () => {
  const local = { FUNCTIONS_EMULATOR: 'true', GCLOUD_PROJECT: 'demo-simanja',
    FIREBASE_AUTH_EMULATOR_HOST: '127.0.0.1:9198', FIRESTORE_EMULATOR_HOST: 'localhost:8488' };
  assert.equal(callableAppCheckOptions(local).enforceAppCheck, false);
  assert.equal(callableAppCheckOptions({}).enforceAppCheck, true);
  for (const changes of [
    { FUNCTIONS_EMULATOR: 'false' }, { FUNCTIONS_EMULATOR: undefined },
    { GCLOUD_PROJECT: 'simanja-staging' }, { GCP_PROJECT: 'different' },
    { FIREBASE_AUTH_EMULATOR_HOST: 'remote.example:9198' },
    { FIRESTORE_EMULATOR_HOST: '127.0.0.1:99999' },
    { FIREBASE_AUTH_EMULATOR_HOST: undefined },
    { FIRESTORE_EMULATOR_HOST: 'http://localhost:8488' },
  ]) assert.equal(callableAppCheckOptions({ ...local, ...changes }).enforceAppCheck, true);
  assert.equal(callableAppCheckOptions({ ...local, SIMANJA_APP_CHECK_ENABLED: 'false',
    FUNCTIONS_EMULATOR: undefined }).enforceAppCheck, true);
});

test('actual callable HTTP middleware rejects missing/invalid attestation before handler I/O', async () => {
  const require = createRequire(new URL('../functions/package.json', import.meta.url));
  const { onCall } = require('firebase-functions/v2/https');
  const express = require('express');
  const { initializeApp, deleteApp } = require('firebase-admin/app');
  const app = initializeApp({ projectId: 'demo-app-check-local-test' });
  let handlerCalls = 0;
  const callable = onCall(callableAppCheckOptions({}), () => { handlerCalls++; return { accepted: true }; });
  const web = express();
  web.use(express.json({ limit: '4kb' }));
  web.post('/', callable);
  const server = createServer(web);
  try {
    await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
    const url = `http://127.0.0.1:${server.address().port}/`;
    for (const token of [null, 'synthetic-invalid-jwt']) {
      const response = await fetch(url, { method: 'POST',
        headers: { 'Content-Type': 'application/json', ...(token ? { 'X-Firebase-AppCheck': token } : {}) },
        body: JSON.stringify({ data: {} }),
      });
      assert.equal(response.status, 401);
      assert.equal((await response.json()).error.status, 'UNAUTHENTICATED');
    }
    assert.equal(handlerCalls, 0);
  } finally {
    await new Promise((resolve, reject) => server.close((error) => error ? reject(error) : resolve()));
    await deleteApp(app);
  }
});

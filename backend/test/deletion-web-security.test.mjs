// B2-17: uji negatif endpoint yang dipakai halaman web hapus akun, lewat HTTP
// mentah ke Functions Emulator (seperti penyerang tanpa SDK). Callable memakai
// header Authorization (bukan cookie), jadi CSRF lintas situs tidak membawa
// identitas; yang diuji: token hilang/palsu/basi, metode/JSON/payload invalid,
// error tanpa detail internal, dan replay yang tidak membuat proses kedua.
import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { test } from 'node:test';
import { emulatorAddress, projectId } from './support/emulator.mjs';

const REGION = 'us-central1';

function functionsOrigin() {
  const raw = process.env.FUNCTIONS_EMULATOR_HOST ?? process.env.FIREBASE_FUNCTIONS_EMULATOR_HOST ?? '127.0.0.1:5001';
  const url = new URL(raw.startsWith('http') ? raw : `http://${raw}`);
  assert.ok(['127.0.0.1', 'localhost'].includes(url.hostname), 'Tes hanya memakai emulator lokal.');
  return url.origin;
}

const endpoint = (name) => `${functionsOrigin()}/${projectId}/${REGION}/${name}`;
const rid = () => `req_${randomUUID().replaceAll('-', '')}`;

async function call(name, { body = { data: {} }, token, method = 'POST', headers = {}, raw } = {}) {
  const response = await fetch(endpoint(name), {
    method,
    headers: {
      'Content-Type': 'application/json',
      ...(token ? { Authorization: `Bearer ${token}` } : {}),
      ...headers,
    },
    body: method === 'GET' ? undefined : raw ?? JSON.stringify(body),
    signal: AbortSignal.timeout(15000),
  });
  const text = await response.text();
  let json = null;
  try { json = JSON.parse(text); } catch { /* bukan JSON */ }
  return { status: response.status, text, json, headers: response.headers };
}

async function signUp() {
  const { origin } = emulatorAddress('FIREBASE_AUTH_EMULATOR_HOST');
  const response = await fetch(`${origin}/identitytoolkit.googleapis.com/v1/accounts:signUp?key=emulator-only`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ email: `${randomUUID()}@example.test`, password: `Qa-${randomUUID()}`, returnSecureToken: true }),
    signal: AbortSignal.timeout(5000),
  });
  assert.equal(response.status, 200);
  const { idToken, localId } = await response.json();
  return { token: idToken, uid: localId };
}

/** Token emulator dengan klaim diubah (emulator tidak menandatangani token). */
function withClaims(token, patch) {
  const [header, payload] = token.split('.');
  const claims = { ...JSON.parse(Buffer.from(payload, 'base64url').toString()), ...patch };
  return `${header}.${Buffer.from(JSON.stringify(claims)).toString('base64url')}.`;
}

/** Error callable: kode stabil tanpa stack/detail internal. */
function assertSafeError(result, status) {
  assert.equal(result.json?.error?.status, status, result.text);
  assert.doesNotMatch(result.text, /\bat [\w.<>]+ \(|node_modules|\.js:\d+|stack/i);
}

test('B2-17: tanpa token / token palsu → UNAUTHENTICATED; Origin asing tanpa token tidak membawa identitas', async () => {
  for (const name of ['getAccountDeletionStatus', 'requestAccountDeletion', 'cancelAccountDeletion']) {
    assertSafeError(await call(name, { body: { data: { requestId: rid() } } }), 'UNAUTHENTICATED');
  }
  const forged = await call('requestAccountDeletion', { token: 'bukan.token.valid', body: { data: { requestId: rid() } } });
  assert.equal(forged.status, 401);
  // Simulasi CSRF: halaman lain mengirim dari browser korban — tanpa header
  // Authorization (cookie tidak dipakai callable), permintaan tidak terautentikasi.
  const csrf = await call('requestAccountDeletion', {
    headers: { Origin: 'https://penyerang.example', Cookie: 'session=apa-saja' },
    body: { data: { requestId: rid() } },
  });
  assertSafeError(csrf, 'UNAUTHENTICATED');
});

test('B2-17: metode/JSON/payload invalid ditolak dengan error aman', async () => {
  const { token } = await signUp();
  const get = await call('getAccountDeletionStatus', { method: 'GET', token });
  assert.ok(get.status >= 400 && get.status < 500, `GET → ${get.status}`);
  const badJson = await call('requestAccountDeletion', { token, raw: '{"data": ' });
  assert.ok(badJson.status >= 400 && badJson.status < 500, `JSON rusak → ${badJson.status}`);
  // Isi halaman error JSON rusak berasal dari body-parser Functions Emulator
  // (firebase-tools), sebelum kode function berjalan; isi respons di Cloud
  // Functions asli diperiksa pada target hosted (B2-17 hosted: BLOCKED).
  const noData = await call('requestAccountDeletion', { token, body: { bukanData: 1 } });
  assert.ok(noData.status >= 400 && noData.status < 500, `tanpa data → ${noData.status}`);

  for (const requestId of [123, '', 'pendek', 'x'.repeat(65), '<script>alert(1)</script>', "req_' OR 1=1 --", null, ['req_00000001']]) {
    const result = await call('requestAccountDeletion', { token, body: { data: { requestId } } });
    assertSafeError(result, 'INVALID_ARGUMENT');
    assert.equal(result.json.error.details?.reason, 'invalid-request-id');
    assert.doesNotMatch(result.text, /<script>/);
  }
  // Tidak ada permintaan yang tercipta dari payload invalid.
  const status = await call('getAccountDeletionStatus', { token });
  assert.deepEqual(status.json.result, { state: 'none' });
});

test('B2-17: token basi (login > 5 menit) ditolak requires-recent-login, tanpa membuat permintaan', async () => {
  const { token } = await signUp();
  const stale = withClaims(token, { auth_time: Math.floor(Date.now() / 1000) - 10 * 60 });
  const result = await call('requestAccountDeletion', { token: stale, body: { data: { requestId: rid() } } });
  assertSafeError(result, 'FAILED_PRECONDITION');
  assert.equal(result.json.error.details?.reason, 'requires-recent-login');
  assert.deepEqual((await call('getAccountDeletionStatus', { token })).json.result, { state: 'none' });
});

test('C11: replay tidak membuat proses kedua; field uid tambahan ditolak', async () => {
  const a = await signUp();
  const b = await signUp();
  const invalid = await call('requestAccountDeletion', { token: a.token, body: { data: { requestId: rid(), uid: b.uid } } });
  assertSafeError(invalid, 'INVALID_ARGUMENT');
  assert.equal(invalid.json.error.details?.reason, 'invalid-payload');
  const first = await call('requestAccountDeletion', { token: a.token, body: { data: { requestId: rid() } } });
  assert.equal(first.status, 200);
  assert.equal(first.json.result.created, true);
  const replays = await Promise.all([1, 2, 3].map(() =>
    call('requestAccountDeletion', { token: a.token, body: { data: { requestId: rid() } } })));
  for (const replay of replays) {
    assert.equal(replay.json.result.created, false);
    assert.equal(replay.json.result.requestId, first.json.result.requestId);
  }
  // Akun B tidak tersentuh walau uid-nya dikirim di payload.
  assert.deepEqual((await call('getAccountDeletionStatus', { token: b.token })).json.result, { state: 'none' });
});

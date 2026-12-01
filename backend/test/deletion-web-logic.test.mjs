// B2-16: logika jalur web hapus akun (tanpa emulator) + pemeriksaan resource
// statis Hosting (tanpa token/password di URL/HTML/log, endpoint nyata ada).
import assert from 'node:assert/strict';
import { existsSync, readFileSync } from 'node:fs';
import { test } from 'node:test';
import {
  APP_CHECK_UNCONFIGURED, allowedActions, appCheckPlan, createDeletionFlow,
  describeStatus, errorMessage, newRequestId,
} from '../hosting/account-deletion/deletion-web.js';

test('C11: hosted account flow has safe quota/kill-switch messages', () => {
  assert.match(errorMessage({code:'functions/resource-exhausted',message:'private token',
    details:{reason:'usage-rate-limit',retryAfterMs:1201}}), /2 detik/);
  for(const retryAfterMs of [-1,Infinity,600001,'private-token']) {
    const message=errorMessage({code:'functions/resource-exhausted',details:{reason:'usage-rate-limit',retryAfterMs}});
    assert.match(message,/Terlalu banyak permintaan/);
    assert.doesNotMatch(message,/private|Infinity/);
  }
  assert.match(errorMessage({code:'functions/unavailable',details:{reason:'usage-disabled'}}),/Status dan pembatalan tetap tersedia/);
});

const read = (path) => readFileSync(new URL(`../${path}`, import.meta.url), 'utf8');

function fakeApi({ uid = 'A' } = {}) {
  const calls = [];
  const api = {
    user: uid ? { uid, email: `${uid}@example.test` } : null,
    calls,
    failNext: null,
    responses: {},
    currentUser: () => api.user,
    signInWithPassword: async () => {},
    signInWithGoogle: async () => {},
    signOut: async () => { api.user = null; },
    call: async (name, data) => {
      calls.push({ name, data });
      if (api.failNext) { const e = api.failNext; api.failNext = null; throw e; }
      if (api.hold) await api.hold;
      return api.responses[name] ?? { state: 'requested', requestId: data.requestId ?? null };
    },
  };
  return api;
}

test('request butuh persetujuan; payload hanya requestId (tanpa UID)', async () => {
  const api = fakeApi();
  const flow = createDeletionFlow(api);
  const refused = await flow.request(false);
  assert.equal(refused.ok, false);
  assert.equal(api.calls.length, 0);

  const ok = await flow.request(true);
  assert.equal(ok.ok, true);
  assert.deepEqual(Object.keys(api.calls[0].data), ['requestId']);
  assert.match(api.calls[0].data.requestId, /^req_[A-Za-z0-9]{24}$/);
});

test('klik ganda saat sibuk = satu panggilan; error → kirim ulang memakai ID sama', async () => {
  const api = fakeApi();
  const flow = createDeletionFlow(api);
  let release;
  api.hold = new Promise((r) => { release = r; });
  const first = flow.request(true);
  const second = await flow.request(true);
  assert.equal(second.busy, true);
  release();
  await first;
  api.hold = null;
  assert.equal(api.calls.length, 1);

  const api2 = fakeApi();
  const f = createDeletionFlow(api2);
  api2.failNext = Object.assign(new Error('x'), { code: 'functions/unavailable' });
  const failed = await f.request(true);
  assert.equal(failed.ok, false);
  assert.match(failed.message, /Layanan belum dapat dihubungi/);
  await f.request(true);
  assert.equal(api2.calls[0].data.requestId, api2.calls[1].data.requestId);
});

test('status failed/cancelled → ID percobaan baru untuk kirim ulang', async () => {
  const api = fakeApi();
  const flow = createDeletionFlow(api);
  await flow.request(true);
  const old = api.calls[0].data.requestId;
  api.responses.getAccountDeletionStatus = { state: 'failed', requestId: old };
  await flow.refresh();
  assert.equal(flow.attemptId, null);
  await flow.request(true);
  assert.notEqual(api.calls.at(-1).data.requestId, old);
});

test('hasil untuk sesi yang berganti dibuang', async () => {
  const api = fakeApi();
  const flow = createDeletionFlow(api);
  let release;
  api.hold = new Promise((r) => { release = r; });
  const pending = flow.refresh();
  api.user = { uid: 'B', email: 'b@example.test' };
  release();
  assert.deepEqual(await pending, { ok: false, stale: true });
});

test('tanpa sesi: status/request/cancel tidak memanggil server', async () => {
  const api = fakeApi({ uid: null });
  const flow = createDeletionFlow(api);
  for (const result of [await flow.refresh(), await flow.request(true), await flow.cancel()]) {
    assert.equal(result.ok, false);
  }
  assert.equal(api.calls.length, 0);
});

test('pesan login tidak membedakan email tak terdaftar dan password salah', () => {
  const codes = ['auth/user-not-found', 'auth/wrong-password', 'auth/invalid-credential', 'auth/invalid-login-credentials'];
  const messages = new Set(codes.map((code) => errorMessage({ code })));
  assert.equal(messages.size, 1);
  assert.match(errorMessage({ code: 'functions/failed-precondition', details: { reason: 'deletion-not-cancellable' } }),
    /tidak dapat dibatalkan/);
});

test('status: diterima bukan selesai; aksi sesuai status', () => {
  assert.match(describeStatus({ state: 'requested' }), /belum selesai/);
  assert.doesNotMatch(describeStatus({ state: 'requested' }), /telah dihapus/);
  assert.deepEqual(allowedActions({ state: 'requested' }), { request: false, cancel: true });
  assert.deepEqual(allowedActions({ state: 'processing' }), { request: false, cancel: false });
  assert.deepEqual(allowedActions({ state: 'failed' }), { request: true, cancel: false });
  assert.deepEqual(allowedActions({ state: 'completed' }), { request: false, cancel: false });
  assert.match(newRequestId(), /^req_[A-Za-z0-9]{24}$/);
});

test('resource Hosting: form aman, tanpa token/password di URL/storage/log, endpoint nyata', () => {
  const html = read('hosting/account-deletion/index.html');
  const main = read('hosting/account-deletion/main.js');
  assert.match(html, /<form id="signin-form" method="post"/);
  assert.match(html, /type="password" autocomplete="current-password"/);
  assert.doesNotMatch(html, /<script(?![^>]*src=)[^>]*>/); // tanpa script inline
  for (const forbidden of [/innerHTML/, /location\.(search|hash|href\s*=)/, /localStorage|sessionStorage/,
    /console\./, /document\.cookie/, /[?&](token|password|uid)=/i]) {
    assert.doesNotMatch(main, forbidden, String(forbidden));
  }
  // Callable yang dipanggil benar-benar diekspor backend.
  const index = read('functions/src/index.js');
  for (const name of ['getAccountDeletionStatus', 'requestAccountDeletion', 'cancelAccountDeletion']) {
    assert.match(index, new RegExp(`export const ${name}`));
  }
  for (const file of ['main.js', 'style.css', 'deletion-web.js']) {
    assert.ok(existsSync(new URL(`../hosting/account-deletion/${file}`, import.meta.url)), file);
  }
  const hosting = JSON.parse(read('firebase.json')).hosting;
  assert.equal(hosting.public, 'hosting');
  const headers = hosting.headers.flatMap((h) => h.headers.map((x) => x.key));
  for (const key of ['X-Frame-Options', 'Referrer-Policy', 'X-Content-Type-Options', 'Cache-Control']) {
    assert.ok(headers.includes(key), key);
  }
});

test('B2-17: CSP header produksi + meta lokal ketat (tanpa unsafe-*, anti-framing di header)', () => {
  const hosting = JSON.parse(read('firebase.json')).hosting;
  const header = hosting.headers.flatMap((h) => h.headers)
    .find((h) => h.key === 'Content-Security-Policy')?.value;
  assert.ok(header, 'CSP header ada');
  const html = read('hosting/account-deletion/index.html');
  const meta = /http-equiv="Content-Security-Policy" content="([^"]+)"/.exec(html)?.[1];
  assert.ok(meta, 'meta CSP ada');
  for (const policy of [header, meta]) {
    assert.doesNotMatch(policy, /unsafe-inline|unsafe-eval|\*;|data: https:/);
    for (const directive of ["default-src 'self'", "object-src 'none'", "base-uri 'none'", "form-action 'self'"]) {
      assert.ok(policy.includes(directive), directive);
    }
  }
  assert.ok(header.includes("frame-ancestors 'none'"));
  // Produksi tidak mengizinkan koneksi ke localhost (hanya meta untuk emulator).
  assert.doesNotMatch(header, /127\.0\.0\.1|localhost/);
});

// ── B2-19: App Check halaman web ─────────────────────────────────────────
test('B2-19: rencana App Check per lingkungan (emulator / reCAPTCHA v3 / belum dikonfigurasi)', () => {
  assert.equal(appCheckPlan({ local: true, config: { siteKey: 'x'.repeat(40) } }).mode, 'emulator');
  const key = '6Lc_abcdefghijklmnopqrstuvwxyz0123456789';
  assert.deepEqual({ ...appCheckPlan({ local: false, config: { siteKey: ` ${key} ` } }) },
    { mode: 'recaptcha-v3', siteKey: key });
  for (const config of [null, {}, { siteKey: '' }, { siteKey: 'pendek' }, { siteKey: 42 },
    { siteKey: 'kunci dengan spasi yang cukup panjang sekali' }, { siteKey: '<script>alert(1)</script>xxxxxxxx' },
    { siteKey: 'x'.repeat(201) }, { debugToken: 'apa-saja' }]) {
    assert.equal(appCheckPlan({ local: false, config }).mode, 'missing', JSON.stringify(config));
  }
});

test('B2-19: tanpa konfigurasi App Check → pesan jujur, bukan pesan sesi/login', async () => {
  const message = errorMessage({ code: APP_CHECK_UNCONFIGURED });
  assert.match(message, /belum dikonfigurasi/);
  assert.doesNotMatch(message, /Sesi berakhir|password/i);
  // Adapter glue melempar error ini tanpa memanggil server; flow meneruskan pesannya.
  const api = fakeApi();
  api.failNext = Object.assign(new Error(APP_CHECK_UNCONFIGURED), { code: APP_CHECK_UNCONFIGURED });
  const result = await createDeletionFlow(api).refresh();
  assert.equal(result.ok, false);
  assert.equal(result.message, message);
});

test('B2-19: glue memasang App Check sebelum Auth/Functions, tanpa debug token, CSP reCAPTCHA', () => {
  const main = read('hosting/account-deletion/main.js');
  const init = main.indexOf('initializeAppCheck(');
  assert.ok(init > 0, 'initializeAppCheck dipanggil');
  assert.ok(init < main.indexOf('getAuth('), 'sebelum getAuth');
  assert.ok(init < main.indexOf('getFunctions('), 'sebelum getFunctions');
  assert.ok(main.indexOf('initializeApp(') < init, 'setelah initializeApp');
  assert.match(main, /ReCaptchaV3Provider\(appCheck\.siteKey\)/);
  assert.match(main, /isTokenAutoRefreshEnabled: true/);
  assert.match(main, /if \(appCheck\.mode === 'missing'\) \{\s*throw/);
  for (const file of ['main.js', 'deletion-web.js', 'index.html']) {
    const text = read(`hosting/account-deletion/${file}`);
    assert.doesNotMatch(text, /FIREBASE_APPCHECK_DEBUG_TOKEN|getToken\(|console\.(log|info|debug)/, file);
  }
  assert.ok(read('hosting/account-deletion/index.html').includes('id="appcheck-missing"'));
  // B2-20: reCAPTCHA diungkapkan saat App Check web aktif.
  assert.match(read('hosting/account-deletion/index.html'), /id="appcheck-active"[^>]*hidden>[^<]*reCAPTCHA/);
  assert.match(main, /\$\('appcheck-active'\)\.hidden = false/);
  const header = JSON.parse(read('firebase.json')).hosting.headers.flatMap((h) => h.headers)
    .find((h) => h.key === 'Content-Security-Policy').value;
  const meta = /http-equiv="Content-Security-Policy" content="([^"]+)"/
    .exec(read('hosting/account-deletion/index.html'))[1];
  for (const policy of [header, meta]) {
    const directive = (name) => policy.split(';').map((d) => d.trim()).find((d) => d.startsWith(`${name} `)) ?? '';
    assert.ok(directive('script-src').includes('https://www.google.com/recaptcha/'));
    assert.ok(directive('script-src').includes('https://www.gstatic.com/recaptcha/'));
    assert.ok(directive('frame-src').includes('https://www.google.com/recaptcha/'));
    assert.ok(directive('frame-src').includes('https://recaptcha.google.com/recaptcha/'));
    assert.ok(directive('connect-src').includes('https://www.google.com/recaptcha/'));
  }
});

import assert from 'node:assert/strict';
import { after, before, test } from 'node:test';
import { randomUUID } from 'node:crypto';
import { runAiChat } from '../functions/src/ai-chat.js';
import { adminServices } from './support/admin.mjs';

let admin;
before(() => { admin = adminServices(); });
after(() => admin.close());

const T = Date.UTC(2026, 11, 7, 3);
const req = (uid, over = {}) => ({ auth: { uid }, data: {
  requestId: 'req_1', conversationId: 'c-1', prompt: '  halo  ', disclosureVersion: 'v1',
  history: [{ role: 'user', text: 'a' }, { role: 'assistant', text: 'b' }], ...over } });
const ok = (calls) => async (url, init) => {
  calls.push({ url, init });
  return { ok: true, json: async () => ({ candidates: [{ content: { parts: [{ text: 'Jawaban' }] } }] }) };
};
const opts = (fetchImpl, extra = {}) => ({ apiKey: 'test-key', fetchImpl, clock: () => T, ...extra });
const code = (c, reason) => (e) => e.code === c && (!reason || e.reason === reason);

test('sukses: kuota turun, hanya prompt+history dikirim, key di header', async () => {
  const calls = [];
  const out = await runAiChat(admin.db, req(randomUUID()), opts(ok(calls)));
  assert.equal(out.text, 'Jawaban');
  assert.equal(out.requestId, 'req_1');
  assert.equal(out.quota.remaining, 19);
  assert.equal(out.quota.resetAt, Date.UTC(2026, 11, 7, 17));
  const sent = JSON.parse(calls[0].init.body);
  assert.deepEqual(sent.contents.map((c) => [c.role, c.parts[0].text]),
    [['user', 'a'], ['model', 'b'], ['user', 'halo']]);
  assert.match(calls[0].url, /gemini-3\.5-flash-lite:generateContent$/);
  assert.equal(calls[0].init.headers['x-goog-api-key'], 'test-key');
  assert.ok(!calls[0].url.includes('test-key'));
});

test('input tidak valid ditolak tanpa memotong kuota / memanggil AI', async () => {
  const uid = randomUUID(); const calls = [];
  const h = (n) => Array.from({ length: n }, () => ({ role: 'user', text: 'x' }));
  for (const over of [{ prompt: '   ' }, { prompt: 'x'.repeat(1001) }, { requestId: 'a b' },
    { conversationId: 'x'.repeat(65) }, { disclosureVersion: 'v'.repeat(33) }, { history: h(7) },
    { history: [{ role: 'system', text: 'x' }] }, { history: [{ role: 'user', text: '' }] },
    { history: 'x' }, { extra: 1 }]) {
    await assert.rejects(runAiChat(admin.db, req(uid, over), opts(ok(calls))), code('invalid-argument'));
  }
  await assert.rejects(runAiChat(admin.db, { data: req(uid).data }, opts(ok(calls))), code('unauthenticated'));
  assert.equal(calls.length, 0);
  const out = await runAiChat(admin.db, req(uid), opts(ok(calls)));
  assert.equal(out.quota.remaining, 19);
});

test('kuota 20/hari habis → resource-exhausted + details, AI tidak dipanggil', async () => {
  const uid = randomUUID(); const calls = [];
  for (let i = 0; i < 20; i++) await runAiChat(admin.db, req(uid), opts(ok(calls)));
  await assert.rejects(runAiChat(admin.db, req(uid), opts(ok(calls))), (e) => {
    assert.equal(e.code, 'resource-exhausted');
    assert.deepEqual(e.details, { remaining: 0, resetAt: Date.UTC(2026, 11, 7, 17) });
    return true;
  });
  assert.equal(calls.length, 20);
});

test('fail-closed: penyimpanan kuota error → ditolak, AI tidak dipanggil', async () => {
  const calls = [];
  const brokenDb = { collection: () => ({ doc: () => ({}) }), runTransaction: async () => { throw new Error('boom'); } };
  await assert.rejects(runAiChat(brokenDb, req('u1'), opts(ok(calls))), code('unavailable', 'usage-store-unavailable'));
  assert.equal(calls.length, 0);
});

test('secret kosong → unavailable tanpa panggilan jaringan', async () => {
  const calls = [];
  await assert.rejects(runAiChat(admin.db, req(randomUUID()), { ...opts(ok(calls)), apiKey: '' }), code('unavailable', 'ai-unavailable'));
  assert.equal(calls.length, 0);
});

test('AI error HTTP, jaringan, JSON rusak, jawaban kosong, timeout → unavailable', async () => {
  const cases = [
    async () => { throw new Error('net'); },
    async () => ({ ok: true, json: async () => { throw new Error('bad'); } }),
    async () => ({ ok: true, json: async () => ({ candidates: [] }) }),
    (url, init) => new Promise((_, reject) => init.signal.addEventListener('abort', () => reject(new Error('aborted')))),
  ];
  for (const f of cases) {
    await assert.rejects(runAiChat(admin.db, req(randomUUID()), opts(f, { timeoutMs: 50 })), code('unavailable', 'ai-unavailable'));
  }
});

test('B5: status HTTP Gemini non-2xx → ai-upstream-status membawa status saja', async () => {
  for (const status of [401, 403, 429, 500]) {
    await assert.rejects(runAiChat(admin.db, req(randomUUID()), opts(async () => ({ ok: false, status, json: async () => ({}) }))),
      (e) => e.code === 'unavailable' && e.reason === 'ai-upstream-status' && e.status === status);
  }
});

test('B1: history jawaban assistant 3000 karakter DITERIMA, prompt user 1001 DITOLAK; kirim 7 pesan + 1 system', async () => {
  const uid = randomUUID(); const calls = [];
  const long = [{ role: 'assistant', text: 'j'.repeat(3000) }];
  await runAiChat(admin.db, req(uid, { history: long }), opts(ok(calls)));
  await assert.rejects(runAiChat(admin.db, req(uid, { prompt: 'p'.repeat(1001) }), opts(ok(calls))), code('invalid-argument'));
  await assert.rejects(runAiChat(admin.db, req(uid, { history: [{ role: 'user', text: 'u'.repeat(1001) }] }), opts(ok(calls))), code('invalid-argument'));
  await assert.rejects(runAiChat(admin.db, req(uid, { history: [{ role: 'assistant', text: 'j'.repeat(4001) }] }), opts(ok(calls))), code('invalid-argument'));
  assert.equal(calls.length, 1);
  const six = Array.from({ length: 6 }, (_, i) => ({ role: i % 2 ? 'assistant' : 'user', text: 'x' }));
  await runAiChat(admin.db, req(uid, { history: six }), opts(ok(calls)));
  const sent = JSON.parse(calls[1].init.body);
  assert.equal(sent.contents.length, 7); // 6 history + prompt
  assert.ok(sent.systemInstruction.parts[0].text.length > 0); // + 1 instruksi sistem
});

test('B4: akun nonaktif ditolak sebelum kuota dipotong & AI dipanggil', async () => {
  const uid = randomUUID(); const calls = [];
  const denied = async () => { throw Object.assign(new Error('x'), { code: 'permission-denied', reason: 'account-disabled' }); };
  await assert.rejects(runAiChat(admin.db, req(uid), opts(ok(calls), { assertActive: denied })), code('permission-denied', 'account-disabled'));
  assert.equal(calls.length, 0);
  const out = await runAiChat(admin.db, req(uid), opts(ok(calls)));
  assert.equal(out.quota.remaining, 19);
});

test('AI gagal tetap memotong jatah', async () => {
  const uid = randomUUID();
  await assert.rejects(runAiChat(admin.db, req(uid), opts(async () => { throw new Error('x'); })));
  const out = await runAiChat(admin.db, req(uid), opts(ok([])));
  assert.equal(out.quota.remaining, 18);
});

test('model dari opsi/env; 404 → ai-model-not-found', async () => {
  const calls = [];
  await runAiChat(admin.db, req(randomUUID()), opts(ok(calls), { model: 'model-x' }));
  assert.match(calls[0].url, /models\/model-x:generateContent$/);
  await assert.rejects(runAiChat(admin.db, req(randomUUID()),
    opts(async () => ({ ok: false, status: 404, json: async () => ({}) }))), code('unavailable', 'ai-model-not-found'));
});

test('jendela kuota mengikuti WIB: tengah malam WIB memisahkan, 07:00 WIB tidak', async () => {
  const uid = randomUUID(); const calls = [];
  const at = (ms) => runAiChat(admin.db, req(uid), opts(ok(calls), { clock: () => ms }));
  const midnight = Date.UTC(2026, 11, 7, 17); // 00:00 WIB 8 Des
  const a = await at(midnight - 1);
  const b = await at(midnight);
  assert.equal(a.quota.remaining, 19);
  assert.equal(b.quota.remaining, 19); // jendela baru
  assert.equal(b.quota.resetAt, midnight + 86_400_000);
  const c = await at(Date.UTC(2026, 11, 7, 23, 59)); // 06:59 WIB 8 Des
  const d = await at(Date.UTC(2026, 11, 8, 0, 1)); // 07:01 WIB, lewat 00:00 UTC
  assert.equal(c.quota.remaining, 18);
  assert.equal(d.quota.remaining, 17); // tetap jendela sama
});

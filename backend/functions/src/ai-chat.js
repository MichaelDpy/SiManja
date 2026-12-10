import { randomUUID } from 'node:crypto';
import { callerUid } from './deletion.js';
import { UsageError, validateUsageInput, usagePolicy } from './usage-limits.js';
import { consumeUsage } from './usage-quota.js';

// Satu-satunya tempat default model. Override: env GEMINI_MODEL (functions/.env).
// Dipilih karena cepat (~1 dtk) dan gratis. 'gemini-2.5-flash' sudah 404 untuk
// pengguna baru; model 3.8-flash memakai thinking (99-141 dtk) > timeout 25 dtk.
// Jangan pakai alias '-latest': perilakunya bisa berubah diam-diam.
export const DEFAULT_GEMINI_MODEL = 'gemini-3.5-flash-lite';
const URL_BASE = 'https://generativelanguage.googleapis.com/v1beta/models';
const SYSTEM = [
  'Kamu asisten pemakaian aplikasi SIMANJA. Jawab dalam Bahasa Indonesia, singkat, teks biasa tanpa Markdown (tanpa tanda bintang, tanda #, atau tabel). Daftar bernomor 1. 2. 3. boleh.',
  'Kamu hanya memberi petunjuk. Kamu tidak bisa menyentuh data atau melakukan apa pun di aplikasi; jangan pernah bilang sesuatu sudah dicatat, disimpan, diubah, atau dihapus. Pengguna sendiri yang menekan tombolnya.',
  'Kamu bukan penasihat keuangan. Tolak saran investasi atau keuangan.',
  'Hanya sebut fitur yang ada di daftar ini. Jika ditanya hal di luar daftar atau kamu tidak yakin, jawab "saya tidak yakin fitur itu ada di SIMANJA". Jangan mengarang menu, ikon, atau langkah.',
  'Isi aplikasi: navigasi bawah punya 5 tab: Dasbor, Asisten AI, Transaksi, Analitik, Profil. Kamu sendiri berada di tab Asisten AI (ikon robot).',
  'Tambah transaksi: tab Transaksi, ketuk tombol + di pojok atas atau tombol Tambah di bawah; atau tombol Tambah Transaksi di Dasbor jika masih kosong. Formulir berisi kategori, jumlah (Rp), tanggal, dan keterangan. Pemasukan atau pengeluaran ditentukan oleh kategori yang dipilih. Lalu ketuk Tambah Transaksi untuk menyimpan.',
  'Ubah atau hapus transaksi: di daftar tab Transaksi, ketuk menu titik tiga di baris transaksi, lalu pilih Edit atau Hapus. Untuk Edit, simpan dengan Simpan Perubahan.',
  'Tab Transaksi punya filter Semua, Pemasukan, Pengeluaran (itu filter daftar, bukan menu untuk mencatat).',
  'Analitik punya dua sub-tab: Grafik dan Tabel; tabel bisa diekspor.',
  'Asisten AI: tanya jawab cara memakai SIMANJA; persetujuan privasi diminta sekali per sesi, tombol Percakapan baru di pojok atas mengosongkan percakapan.',
  'Fitur pencatatan aset atau rekening belum tersedia.',
  'Profil: data diri, notifikasi transaksi, mode gelap, keamanan akun, hapus akun, privasi dan data pengguna, lisensi, keluar dari akun.',
  'Pertanyaan tentang cara memakai fitur di daftar ini (misalnya cara mencatat pengeluaran, beda pemasukan dan pengeluaran, cara membaca laporan atau analitik bulanan) SELALU dijawab langsung dengan langkah singkat; itu bukan pertanyaan terlalu luas.',
  'Hanya bila pengguna meminta jawaban yang sangat panjang atau mencakup banyak topik sekaligus, minta pengguna mempersempit pertanyaan; jangan sebut batas panjang atau aturan internal.',
].join(' ');

const unavailable = () => new UsageError('unavailable', 'ai-unavailable', 60_000);

/** Hanya prompt + history dari request yang dikirim; tidak ada data Firestore user. */
export async function runAiChat(db, request, {
  apiKey, assertActive, model = process.env.GEMINI_MODEL || DEFAULT_GEMINI_MODEL, fetchImpl = fetch, clock = Date.now, timeoutMs = 25_000,
} = {}) {
  const uid = callerUid(request.auth);
  validateUsageInput('aiChat', request.data);
  const { requestId, conversationId, prompt, history } = request.data;

  await assertActive?.(uid); // akun nonaktif/hilang ditolak sebelum kuota dipotong.

  // Fail-CLOSED (aiChat tidak ada di QUOTA_FAIL_OPEN_OPERATIONS). Jatah dipotong
  // sebelum AI dipanggil dan TIDAK dikembalikan bila AI gagal.
  const now = clock();
  let used;
  try {
    used = await consumeUsage(db, uid, 'aiChat', { clock: () => now });
  } catch (error) {
    if (error instanceof UsageError && error.code === 'resource-exhausted') {
      error.details = { remaining: 0, resetAt: now + error.retryAfterMs };
    }
    throw error;
  }
  const { limit, windowMs } = usagePolicy('aiChat');
  const quota = { remaining: limit - used.count, resetAt: used.windowStartMs + windowMs };

  if (!apiKey) throw unavailable();
  let response;
  try {
    response = await fetchImpl(`${URL_BASE}/${model}:generateContent`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', 'x-goog-api-key': apiKey },
      signal: AbortSignal.timeout(timeoutMs),
      body: JSON.stringify({
        systemInstruction: { parts: [{ text: SYSTEM }] },
        contents: [...history, { role: 'user', text: prompt }].map((m) => ({
          role: m.role === 'assistant' ? 'model' : 'user', parts: [{ text: m.text }],
        })),
        // `thinkingConfig.thinkingBudget` DITOLAK gemini-3.5-flash-lite dengan
        // HTTP 400 INVALID_ARGUMENT (diverifikasi langsung ke Gemini API,
        // 7 Des 2026). Tanpa parameter itu permintaan sama persis lolos 200.
        // Flash-lite sudah cepat (~1,2 detik) tanpa perlu mengatur thinking,
        // dan menghilangkannya membuat kode tetap jalan bila `GEMINI_MODEL`
        // diganti ke model lain yang skema thinking-nya berbeda.
        generationConfig: { maxOutputTokens: 600 },
      }),
    });
  } catch { throw unavailable(); }
  if (response.status === 404) throw new UsageError('unavailable', 'ai-model-not-found', 60_000);
  if (!response.ok) {
    // Hanya status HTTP yang dicatat; tidak pernah isi prompt/jawaban/kunci.
    const err = new UsageError('unavailable', 'ai-upstream-status', 60_000);
    err.status = response.status;
    throw err;
  }
  let body;
  try { body = await response.json(); } catch { throw unavailable(); }
  const text = (body?.candidates?.[0]?.content?.parts ?? [])
    .map((p) => (typeof p?.text === 'string' ? p.text : '')).join('').trim();
  if (!text) throw unavailable();
  return { requestId, conversationId, responseId: randomUUID(), text, quota };
}

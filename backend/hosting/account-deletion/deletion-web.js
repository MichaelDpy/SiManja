// B2-16: logika jalur web permintaan penghapusan akun SIMANJA. Modul murni
// (tanpa DOM/SDK) agar dapat diuji di Node dengan adapter SDK sungguhan.
// Identitas = sesi Firebase Auth pemilik akun (login di halaman ini);
// UID tidak pernah dikirim — callable B10 memakai UID dari token.

export const STATES = Object.freeze([
  'none', 'requested', 'processing', 'completed', 'failed', 'cancelled',
]);

const REQUEST_ID_ALPHABET = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789';

/** Kunci idempotensi acak (format sama dengan aplikasi: req_ + 24 karakter). */
export function newRequestId(random = globalThis.crypto) {
  const bytes = new Uint8Array(24);
  random.getRandomValues(bytes);
  return `req_${Array.from(bytes, (b) => REQUEST_ID_ALPHABET[b % REQUEST_ID_ALPHABET.length]).join('')}`;
}

const SITE_KEY = /^[A-Za-z0-9_-]{20,200}$/;

/**
 * B2-19: rencana App Check halaman web, selaras AppCheckPolicy Flutter (C11).
 * - emulator lokal (demo): tanpa App Check; callable demo tidak menegakkan.
 * - cloud + site key reCAPTCHA v3 valid: App Check dipasang sebelum callable.
 * - cloud tanpa site key: `missing` — callable tidak dipanggil (server
 *   menegakkan App Check), halaman menjelaskan alih-alih pesan login palsu.
 * Tidak ada mode debug web dan tidak ada token yang dibaca/disimpan.
 */
export function appCheckPlan({ local, config }) {
  if (local) return Object.freeze({ mode: 'emulator' });
  const siteKey = typeof config?.siteKey === 'string' ? config.siteKey.trim() : '';
  return SITE_KEY.test(siteKey)
    ? Object.freeze({ mode: 'recaptcha-v3', siteKey })
    : Object.freeze({ mode: 'missing' });
}

/** Error lokal saat App Check web belum dikonfigurasi (tanpa panggilan server). */
export const APP_CHECK_UNCONFIGURED = 'app-check-unconfigured';

/** Pesan Indonesia; tidak membedakan "email tidak terdaftar" vs "password salah". */
export function errorMessage(error) {
  const code = String(error?.code ?? '').replace(/^(auth|functions)\//, '');
  const reason = error?.details?.reason ?? error?.reason;
  if (code === 'resource-exhausted' || reason === 'usage-rate-limit') {
    const retryMs = error?.details?.retryAfterMs;
    return Number.isSafeInteger(retryMs) && retryMs > 0 && retryMs <= 600_000
      ? `Terlalu banyak permintaan. Coba lagi dalam ${Math.ceil(retryMs / 1000)} detik.`
      : 'Terlalu banyak permintaan. Tunggu sebentar sebelum mencoba lagi.';
  }
  switch (reason ?? code) {
    case APP_CHECK_UNCONFIGURED:
      return 'Verifikasi aplikasi untuk halaman web belum dikonfigurasi, jadi '
        + 'permintaan belum dapat dikirim dari sini. Gunakan aplikasi Android '
        + '(Profil → Hapus Akun).';
    case 'usage-disabled':
      return 'Permintaan hapus akun sedang dijeda. Status dan pembatalan tetap tersedia.';
    case 'usage-store-unavailable':
    case 'usage-state-invalid':
    case 'usage-clock-invalid':
    case 'usage-config-invalid':
      return 'Layanan sementara belum tersedia. Tunggu sebentar lalu coba lagi.';
    case 'invalid-payload':
      return 'Permintaan tidak valid. Muat ulang halaman lalu coba lagi.';
    case 'requires-recent-login':
      return 'Demi keamanan, masuk ulang lalu kirim permintaan dalam 5 menit.';
    case 'deletion-not-cancellable':
      return 'Penghapusan sudah diproses dan tidak dapat dibatalkan.';
    case 'account-disabled':
      return 'Akun ini dinonaktifkan. Hubungi dukungan SIMANJA.';
    case 'account-not-found':
    case 'unauthenticated':
      return 'Sesi berakhir atau akun tidak ditemukan. Silakan masuk kembali.';
    case 'invalid-credential':
    case 'wrong-password':
    case 'user-not-found':
    case 'invalid-email':
    case 'invalid-login-credentials':
      return 'Email atau password salah, atau akun tidak ditemukan. Jika kamu '
        + 'sudah meminta penghapusan dan prosesnya selesai, akun memang tidak '
        + 'dapat dimasuki lagi.';
    case 'too-many-requests':
      return 'Terlalu banyak percobaan. Coba lagi beberapa saat lagi.';
    case 'popup-closed-by-user':
    case 'cancelled-popup-request':
      return 'Masuk dengan Google dibatalkan.';
    case 'network-request-failed':
    case 'unavailable':
    case 'deadline-exceeded':
      return 'Layanan belum dapat dihubungi. Periksa koneksi lalu coba lagi.';
    default:
      return 'Permintaan belum dapat diproses. Coba lagi nanti.';
  }
}

/** Teks status untuk pemilik akun; "diterima" bukan "selesai". */
export function describeStatus(status) {
  switch (status?.state) {
    case 'none':
      return 'Belum ada permintaan penghapusan untuk akun ini.';
    case 'requested':
      return 'Permintaan diterima — belum selesai. Akan diproses otomatis dalam '
        + 'beberapa menit; masih dapat dibatalkan sebelum proses dimulai.';
    case 'processing':
      return 'Sedang dihapus. Proses tidak dapat dibatalkan.';
    case 'completed':
      return 'Akun dan datanya di server telah dihapus.';
    case 'failed':
      return 'Penghapusan terhenti dan sedang ditindaklanjuti. Data akun tetap '
        + 'dikunci; kamu dapat mengirim ulang permintaan.';
    case 'cancelled':
      return 'Permintaan dibatalkan. Akun tetap aktif.';
    default:
      return 'Status tidak dikenali. Muat ulang halaman ini.';
  }
}

/** Aksi yang boleh ditawarkan untuk status tertentu (keputusan akhir di server). */
export function allowedActions(status) {
  const state = status?.state;
  return {
    request: state === 'none' || state === 'cancelled' || state === 'failed',
    cancel: state === 'requested',
  };
}

/**
 * Alur web. [api] adalah adapter SDK:
 * { signInWithPassword(email, password), signInWithGoogle(), signOut(),
 *   currentUser(): {uid, email} | null, call(name, data) → Promise<object> }.
 * Hasil untuk sesi yang sudah berganti dibuang (dibandingkan UID).
 */
export function createDeletionFlow(api) {
  let attemptId = null;
  let busy = false;

  const guard = async (fn) => {
    if (busy) return { ok: false, busy: true };
    busy = true;
    try {
      return await fn();
    } catch (error) {
      return { ok: false, error, message: errorMessage(error) };
    } finally {
      busy = false;
    }
  };

  const sameUser = (uid) => api.currentUser()?.uid === uid;

  async function status() {
    const uid = api.currentUser()?.uid;
    if (!uid) return { ok: false, message: errorMessage({ code: 'unauthenticated' }) };
    const result = await api.call('getAccountDeletionStatus', {});
    if (!sameUser(uid)) return { ok: false, stale: true };
    if (result.state === 'failed' || result.state === 'cancelled') attemptId = null;
    return { ok: true, status: result };
  }

  return {
    get busy() { return busy; },
    get attemptId() { return attemptId; },

    signIn: (email, password) => guard(async () => {
      attemptId = null;
      await api.signInWithPassword(String(email ?? '').trim(), String(password ?? ''));
      return status();
    }),

    signInWithGoogle: () => guard(async () => {
      attemptId = null;
      await api.signInWithGoogle();
      return status();
    }),

    refresh: () => guard(status),

    /** [confirmed] = pengguna mencentang persetujuan cakupan/retensi. */
    request: (confirmed) => guard(async () => {
      if (!confirmed) return { ok: false, message: 'Centang persetujuan terlebih dahulu.' };
      const uid = api.currentUser()?.uid;
      if (!uid) return { ok: false, message: errorMessage({ code: 'unauthenticated' }) };
      attemptId ??= newRequestId();
      const result = await api.call('requestAccountDeletion', { requestId: attemptId });
      if (!sameUser(uid)) return { ok: false, stale: true };
      return { ok: true, status: result };
    }),

    cancel: () => guard(async () => {
      const uid = api.currentUser()?.uid;
      if (!uid) return { ok: false, message: errorMessage({ code: 'unauthenticated' }) };
      const result = await api.call('cancelAccountDeletion', {});
      if (!sameUser(uid)) return { ok: false, stale: true };
      attemptId = null;
      return { ok: true, status: result };
    }),

    signOut: () => guard(async () => {
      attemptId = null;
      await api.signOut();
      return { ok: true };
    }),
  };
}

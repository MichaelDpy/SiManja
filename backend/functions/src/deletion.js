// Kontrak R-DELETE bagian B10: permintaan, status, dan pembatalan penghapusan
// akun. Modul murni (tanpa Firebase) agar aturan otorisasi dan idempotensi
// dapat diuji langsung. Worker pembersihan data adalah B11; revokasi dan
// retensi adalah B12.

/** Koleksi admin-only. Rules client default-deny; hanya Admin SDK menulis. */
export const LIFECYCLE_COLLECTION = 'accountLifecycle';

/** Batas umur login untuk operasi hapus akun (detik). */
export const RECENT_AUTH_MAX_AGE_SECONDS = 5 * 60;

/**
 * Status siklus penghapusan.
 * - none: tidak ada permintaan aktif (dokumen tidak ada).
 * - requested: diterima, menunggu worker (B11); hanya permintaan dari
 *   none/cancelled yang dapat dibatalkan. Retry dari failed tetap beku.
 * - processing: worker berjalan; tidak dapat dibatalkan; write dibekukan (C09).
 * - completed: selesai (B11/B12); tidak dapat dibatalkan. Dokumen tetap
 *   sebagai tombstone (lihat README "Kontrak R-DELETE") — jangan dihapus.
 * - failed: worker gagal setelah pekerjaan destruktif mungkin dimulai; data
 *   bisa sudah terhapus sebagian, jadi TETAP beku dan tidak dapat dibatalkan.
 *   Permintaan ulang (requestId baru) melanjutkan sebagai requested.
 * - cancelled: dibatalkan pengguna sebelum processing (sebelum ada data
 *   yang dihapus); write normal dibuka kembali.
 *
 * Transisi sah: none|cancelled|failed → requested (permintaan);
 * requested dari none/cancelled → cancelled (pengguna);
 * requested → processing (worker B11);
 * processing → completed|failed (worker); failed → requested (ulang).
 */
export const States = Object.freeze({
  none: 'none',
  requested: 'requested',
  processing: 'processing',
  completed: 'completed',
  failed: 'failed',
  cancelled: 'cancelled',
});

/**
 * Status yang membekukan write normal pengguna pada users/{uid} dan
 * subkoleksinya (ditegakkan rules C09). `failed` ikut beku: kegagalan
 * setelah cleanup parsial tidak boleh membuka write lagi.
 */
export const FROZEN_STATES = Object.freeze([
  States.requested, States.processing, States.completed, States.failed,
]);

/**
 * C12: tombstone `completed` tetap disimpan tanpa TTL karena belum ada
 * bukti bahwa seluruh token tertunda/arsip pemulihan sudah tidak dapat replay.
 * Job selesai terpisah dari tombstone; alat retensi emulator dapat membersihkan
 * job lama hanya bila tombstone completed yang cocok tetap ada. Isi minimum: state,
 * previousState, requestId, requestedAtMs, completedAtMs, updatedAtMs, version.
 */
export const TOMBSTONE_RETENTION = Object.freeze({
  status: 'RETAIN_FOR_REPLAY_PROTECTION',
  durationMs: null,
  owner: 'operations',
  reason: 'anti-rekreasi users/{uid} dari token/pending write lama',
});

export class DeletionError extends Error {
  /**
   * @param {'unauthenticated'|'permission-denied'|'failed-precondition'|'invalid-argument'} code
   * @param {string} reason kode mesin yang stabil untuk dipetakan client.
   */
  constructor(code, reason, message = reason) {
    super(message);
    this.code = code;
    this.reason = reason;
  }
}

const REQUEST_ID = /^[A-Za-z0-9_-]{8,64}$/;

// `none` means absence, never a stored state. Admin endpoints bypass rules, so
// they must also refuse to reopen malformed/unknown lifecycle documents.
function storedState(existing) {
  if (existing == null) return States.none;
  if (existing.state === States.none || !Object.values(States).includes(existing.state)) {
    throw new DeletionError('failed-precondition', 'invalid-lifecycle');
  }
  return existing.state;
}

/**
 * Ambil identitas pemanggil dari token terverifikasi. UID di payload tidak
 * pernah dipakai: pemanggil hanya dapat bertindak atas akunnya sendiri.
 */
export function callerUid(auth) {
  const uid = auth?.uid;
  if (typeof uid !== 'string' || uid.length === 0) {
    throw new DeletionError('unauthenticated', 'unauthenticated', 'Harus masuk terlebih dahulu.');
  }
  return uid;
}

/** auth_time token (detik) harus cukup baru; jam server sebagai acuan. */
export function assertRecentAuth(authTimeSeconds, nowMs, maxAgeSeconds = RECENT_AUTH_MAX_AGE_SECONDS) {
  const authTime = Number(authTimeSeconds);
  if (!Number.isFinite(authTime) || authTime <= 0) {
    throw new DeletionError('failed-precondition', 'requires-recent-login');
  }
  const ageSeconds = nowMs / 1000 - authTime;
  // Toleransi kecil untuk selisih jam; auth_time di masa depan jauh ditolak.
  if (ageSeconds > maxAgeSeconds || ageSeconds < -60) {
    throw new DeletionError('failed-precondition', 'requires-recent-login');
  }
}

export function validateRequestId(requestId) {
  if (typeof requestId !== 'string' || !REQUEST_ID.test(requestId)) {
    throw new DeletionError('invalid-argument', 'invalid-request-id');
  }
  return requestId;
}

/**
 * Rencana untuk permintaan baru.
 * Idempoten: permintaan ulang (requestId sama atau berbeda) saat sudah ada
 * proses aktif/selesai tidak membuat proses kedua; status yang ada dikembalikan.
 */
export function planRequest(existing, { requestId, nowMs }) {
  const state = storedState(existing);
  if ([States.requested, States.processing, States.completed].includes(state)) {
    return { write: null, doc: existing };
  }
  const doc = {
    state: States.requested,
    requestId,
    requestedAtMs: nowMs,
    updatedAtMs: nowMs,
    version: (existing?.version ?? 0) + 1,
    // Riwayat minimum untuk audit tanpa data pribadi.
    previousState: state,
  };
  return { write: doc, doc };
}

/** Batal hanya requested dari none/cancelled: belum ada cleanup destruktif. */
export function planCancel(existing, { nowMs }) {
  const state = storedState(existing);
  if (state === States.none || state === States.cancelled) {
    return { write: null, doc: existing ?? null };
  }
  if (state !== States.requested
    || ![States.none, States.cancelled].includes(existing.previousState)) {
    throw new DeletionError('failed-precondition', 'deletion-not-cancellable');
  }
  const doc = {
    ...existing,
    state: States.cancelled,
    cancelledAtMs: nowMs,
    updatedAtMs: nowMs,
    version: (existing.version ?? 0) + 1,
    previousState: state,
  };
  return { write: doc, doc };
}

/** Bentuk respons untuk client; tidak membocorkan field internal lain. */
export function toStatus(doc) {
  const state = storedState(doc);
  if (state === States.none) return { state: States.none };
  return {
    state,
    requestId: doc.requestId ?? null,
    requestedAtMs: doc.requestedAtMs ?? null,
    updatedAtMs: doc.updatedAtMs ?? null,
  };
}

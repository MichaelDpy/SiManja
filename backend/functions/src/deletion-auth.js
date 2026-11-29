// B2-11: tahap `auth` job penghapusan — revokasi provider yang berlaku,
// revoke refresh token, lalu hapus user Firebase Auth. Dipanggil pipeline
// B2-13 dengan lease dari cleanProfile. Status lifecycle `completed` BUKAN
// tugas tahap ini (B2-12); lifecycle tetap beku (C09) sampai saat itu.
import { DeletionError } from './deletion.js';
import { LEASE_MS, STAGES } from './deletion-job.js';
import { checkpointJob } from './deletion-job-store.js';
import { readStageJob, stageFailure } from './deletion-stage.js';

const STAGE = 'auth';
const NEXT_STAGE = STAGES[STAGES.indexOf(STAGE) + 1];

/** Cursor setelah revoke berhasil (bukti audit; tidak memuat token/email). */
export const AUTH_CURSOR_REVOKED = 'revoked';

/**
 * Kebijakan revokasi per provider yang didukung aplikasi.
 * - none: kredensial hanya ada di Firebase Auth dan hilang bersama user.
 * - client: server tidak menyimpan token provider; pemutusan grant dilakukan
 *   client sebelum mengirim permintaan (B2-14). Server tidak mengklaimnya.
 * Provider lain (mis. apple.com, PENDING_SCOPE B2-I02) WAJIB punya adapter
 * server; tanpa adapter tahap ini gagal, tidak dianggap sukses.
 */
export const PROVIDER_REVOCATION = Object.freeze({
  password: 'none',
  'google.com': 'client',
});

const isUserNotFound = (error) => error?.code === 'auth/user-not-found';

async function getUserOrNull(auth, uid) {
  try {
    return await auth.getUser(uid);
  } catch (error) {
    if (isUserNotFound(error)) return null;
    throw error;
  }
}

/**
 * Menjalankan tahap Auth untuk [uid]. [auth] = Admin Auth (getUser,
 * revokeRefreshTokens, deleteUser). [revokers] = adapter server per providerId
 * (rahasia provider hanya di runtime server; tidak ditulis ke job/log).
 *
 * Urutan: revokasi provider → revoke refresh token → checkpoint `revoked` →
 * deleteUser → verifikasi user hilang → checkpoint `done`. user-not-found di
 * setiap langkah = sudah terhapus (idempoten, termasuk crash setelah delete
 * sebelum checkpoint). Tidak ada langkah yang membuat user baru.
 *
 * @returns {Promise<
 *   {outcome: 'stage-complete', lease: object, deleted: boolean} |
 *   {outcome: 'stage-not-reached', stage: string} |
 *   {outcome: 'lease-lost', reason: string} |
 *   {outcome: 'failed', reason: string, exhausted: boolean}>}
 */
export async function cleanAuth(db, auth, uid, lease, {
  clock = Date.now,
  leaseMs = LEASE_MS,
  revokers = {},
  onAuthDeleted, // hook observasi/uji: setelah deleteUser, sebelum checkpoint
} = {}) {
  let current = lease;
  try {
    const { position, job } = await readStageJob(db, uid, current, STAGE, clock());
    if (position === 'ahead') return { outcome: 'stage-complete', lease: current, deleted: false };
    if (position === 'behind') return { outcome: 'stage-not-reached', stage: job.stage };

    const user = await getUserOrNull(auth, uid);
    if (user) {
      for (const providerId of new Set(user.providerData.map((p) => p.providerId))) {
        const revoke = revokers[providerId];
        if (revoke) {
          await revoke({ uid, user });
        } else if (!PROVIDER_REVOCATION[providerId]) {
          throw new DeletionError('failed-precondition', `provider-revoke-unavailable:${providerId}`);
        }
      }
      try {
        await auth.revokeRefreshTokens(uid);
      } catch (error) {
        if (!isUserNotFound(error)) throw error;
      }
      const saved = await checkpointJob(db, uid, current, {
        stage: STAGE, cursor: AUTH_CURSOR_REVOKED, nowMs: clock(), leaseMs,
      });
      current = saved.lease;
      try {
        await auth.deleteUser(uid);
      } catch (error) {
        if (!isUserNotFound(error)) throw error;
      }
      await onAuthDeleted?.();
    }

    if (await getUserOrNull(auth, uid)) {
      throw new DeletionError('failed-precondition', 'auth-user-remaining');
    }
    const done = await checkpointJob(db, uid, current, { stage: NEXT_STAGE, nowMs: clock(), leaseMs });
    return { outcome: 'stage-complete', lease: done.lease, deleted: Boolean(user) };
  } catch (error) {
    return stageFailure(db, uid, current, error, clock());
  }
}

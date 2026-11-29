// B2-10: tahap `profile` job penghapusan — menghapus dokumen users/{uid} setelah
// tahap transaksi bersih, dengan verifikasi bahwa tidak ada data UID tersisa di
// bawahnya. Dipanggil pipeline B2-13 dengan lease dari cleanTransactions.
import { DeletionError } from './deletion.js';
import { LEASE_MS, STAGES } from './deletion-job.js';
import { checkpointJob } from './deletion-job-store.js';
import { readStageJob, stageFailure } from './deletion-stage.js';

const STAGE = 'profile';
const NEXT_STAGE = STAGES[STAGES.indexOf(STAGE) + 1];

/**
 * Inventory server data milik UID dan tahap pembersihnya. Data baru di bawah
 * users/{uid} WAJIB ditambahkan di sini (dan ke tahap yang menghapusnya)
 * melalui pemilik data; subkoleksi yang tidak dikenal menghentikan tahap
 * profil alih-alih ikut terhapus diam-diam atau tertinggal sebagai orphan.
 */
export const SERVER_INVENTORY = Object.freeze([
  Object.freeze({ path: 'users/{uid}/transactions/{id}', stage: 'transactions' }),
  Object.freeze({ path: 'users/{uid}', stage: 'profile' }),
  Object.freeze({ path: 'Firebase Auth user {uid}', stage: 'auth' }),
]);

/** Subkoleksi users/{uid} yang dikenal dan sudah dibersihkan tahap sebelumnya. */
export const KNOWN_USER_SUBCOLLECTIONS = Object.freeze(['transactions']);

/**
 * Menjalankan tahap profil untuk [uid]. Bukan recursive delete: dokumen induk
 * hanya dihapus bila tidak ada subkoleksi tersisa. Verifikasi akhir memeriksa
 * dokumen DAN subkoleksi, karena induk yang hilang tidak membuktikan anaknya
 * hilang. accountLifecycle (tombstone) dan job tidak disentuh selain checkpoint.
 *
 * @returns {Promise<
 *   {outcome: 'stage-complete', lease: object, deleted: boolean} |
 *   {outcome: 'stage-not-reached', stage: string} |
 *   {outcome: 'lease-lost', reason: string} |
 *   {outcome: 'failed', reason: string, exhausted: boolean}>}
 */
export async function cleanProfile(db, uid, lease, {
  clock = Date.now,
  leaseMs = LEASE_MS,
  onProfileDeleted, // hook observasi/uji: setelah delete, sebelum checkpoint
} = {}) {
  const user = db.collection('users').doc(uid);
  try {
    const { position, job } = await readStageJob(db, uid, lease, STAGE, clock());
    if (position === 'ahead') return { outcome: 'stage-complete', lease, deleted: false };
    if (position === 'behind') return { outcome: 'stage-not-reached', stage: job.stage };

    await assertNoChildren(user);
    const existed = (await user.get()).exists;
    // Delete dokumen yang sudah tidak ada aman (retry setelah crash).
    await user.delete();
    await onProfileDeleted?.({ existed });

    // Verifikasi ulang setelah delete: tidak ada dokumen dan tidak ada anak.
    if ((await user.get()).exists) throw new DeletionError('failed-precondition', 'profile-remaining');
    await assertNoChildren(user);

    const done = await checkpointJob(db, uid, lease, { stage: NEXT_STAGE, nowMs: clock(), leaseMs });
    return { outcome: 'stage-complete', lease: done.lease, deleted: existed };
  } catch (error) {
    return stageFailure(db, uid, lease, error, clock());
  }
}

/**
 * Menolak bila masih ada subkoleksi berisi dokumen di bawah users/{uid}.
 * Transaksi tersisa → kembali ke tahap transaksi (operator); subkoleksi
 * tak dikenal → kontrak inventory harus diperbarui pemilik data.
 */
async function assertNoChildren(user) {
  // listCollections hanya mengembalikan subkoleksi yang masih memiliki dokumen
  // (termasuk dokumen bersarang di bawah induk yang hilang).
  for (const sub of await user.listCollections()) {
    if (KNOWN_USER_SUBCOLLECTIONS.includes(sub.id)) {
      throw new DeletionError('failed-precondition', `${sub.id}-remaining`);
    }
    throw new DeletionError('failed-precondition', `unknown-subcollection:${sub.id}`);
  }
}

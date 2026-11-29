// B2-12: langkah akhir job penghapusan — setelah tahap `done` (transaksi,
// profil, Auth selesai), lifecycle menjadi tombstone `completed` dan job
// ditutup. Tombstone tetap disimpan (retensi OPEN, lihat TOMBSTONE_RETENTION)
// karena rules C09 memakainya untuk menolak rekreasi data oleh token lama.
import { completeJob } from './deletion-job-store.js';
import { stageFailure } from './deletion-stage.js';

/**
 * @returns {Promise<
 *   {outcome: 'completed'} | {outcome: 'already-completed'} |
 *   {outcome: 'stage-not-reached'} |
 *   {outcome: 'lease-lost', reason: string} |
 *   {outcome: 'failed', reason: string, exhausted: boolean}>}
 */
export async function completeDeletion(db, uid, lease, { clock = Date.now } = {}) {
  try {
    const plan = await completeJob(db, uid, lease, { nowMs: clock() });
    return { outcome: plan.completed ? 'completed' : 'already-completed' };
  } catch (error) {
    // Dipanggil sebelum semua tahap selesai: bukan kegagalan worker.
    if (error?.reason === 'stage-not-done') return { outcome: 'stage-not-reached' };
    return stageFailure(db, uid, lease, error, clock());
  }
}

// B2-09: tahap `transactions` job penghapusan — menghapus users/{uid}/transactions
// beserta subkoleksi bersarangnya per halaman, dengan checkpoint durable setelah
// setiap halaman. Dipanggil oleh pipeline B2-13 setelah claimJob berhasil;
// belum ada pemicu terdaftar.
import { FieldPath } from 'firebase-admin/firestore';
import { DeletionError } from './deletion.js';
import { JOB_COLLECTION, LEASE_MS, STAGES, assertLease } from './deletion-job.js';
import { checkpointJob, recordFailure, releaseJob } from './deletion-job-store.js';

const STAGE = 'transactions';
const NEXT_STAGE = STAGES[STAGES.indexOf(STAGE) + 1];

export const PAGE_SIZE = 200;
/** WriteBatch/BulkWriter aman di bawah batas 500 operasi per halaman. */
export const MAX_PAGE_SIZE = 500;
export const MAX_PAGES_PER_RUN = 25;
/** Jauh di bawah LEASE_MS: setiap checkpoint memperpanjang lease. */
export const TIME_BUDGET_MS = 60 * 1000;

const LEASE_REASONS = new Set(['lease-lost', 'lease-expired']);

/**
 * Menjalankan satu invocation tahap transaksi untuk [uid] dengan [lease] dari
 * claimJob. UID dan cursor dibaca dari job terpercaya; tidak ada input client.
 *
 * Idempoten: crash setelah delete sebelum checkpoint hanya membuat halaman
 * berikutnya mulai dari cursor lama (dokumen yang sudah hilang tidak muncul
 * lagi). Tahap baru dinyatakan selesai setelah halaman kosong, sapuan akhir
 * (termasuk subkoleksi di bawah dokumen induk yang sudah tidak ada), dan
 * pemeriksaan ulang bahwa koleksi kosong.
 *
 * @returns {Promise<
 *   {outcome: 'stage-complete', lease: object, deleted: number, pages: number} |
 *   {outcome: 'yielded', deleted: number, pages: number, cursor: string|null} |
 *   {outcome: 'lease-lost', reason: string, deleted: number, pages: number} |
 *   {outcome: 'failed', reason: string, exhausted: boolean, deleted: number, pages: number}>}
 *   `stage-complete` mempertahankan lease agar pipeline lanjut ke tahap profil.
 */
export async function cleanTransactions(db, uid, lease, {
  pageSize = PAGE_SIZE,
  maxPages = MAX_PAGES_PER_RUN,
  timeBudgetMs = TIME_BUDGET_MS,
  clock = Date.now,
  leaseMs = LEASE_MS,
  onPageDeleted, // hook observasi/uji: dipanggil setelah delete, sebelum checkpoint
} = {}) {
  if (!Number.isInteger(pageSize) || pageSize < 1 || pageSize > MAX_PAGE_SIZE) {
    throw new DeletionError('invalid-argument', 'invalid-page-size');
  }
  if (timeBudgetMs >= leaseMs) {
    throw new DeletionError('invalid-argument', 'time-budget-exceeds-lease');
  }
  const startedAtMs = clock();
  const progress = { deleted: 0, pages: 0 };
  let current = lease;

  try {
    const job = (await db.collection(JOB_COLLECTION).doc(uid).get()).data();
    assertLease(job, current, clock());
    if (job.uid !== uid) throw new DeletionError('failed-precondition', 'job-uid-mismatch');
    const stageIndex = STAGES.indexOf(job.stage);
    if (stageIndex > STAGES.indexOf(STAGE)) {
      // Event duplikat setelah tahap ini selesai: tidak ada yang dihapus ulang.
      return { outcome: 'stage-complete', lease: current, ...progress };
    }
    if (stageIndex < 0) throw new DeletionError('failed-precondition', 'invalid-stage');

    const collection = db.collection('users').doc(uid).collection('transactions');
    let cursor = job.cursor ?? null;

    while (true) {
      if (progress.pages >= maxPages || clock() - startedAtMs >= timeBudgetMs) {
        await releaseJob(db, uid, current, { nowMs: clock() });
        return { outcome: 'yielded', cursor, ...progress };
      }

      let query = collection.orderBy(FieldPath.documentId()).select().limit(pageSize);
      if (cursor) query = query.startAfter(cursor);
      const page = await query.get();

      if (page.empty) {
        // Sapuan akhir: dokumen bersarang yang induknya tidak ada (tidak muncul
        // pada query koleksi) dan sisa halaman sebelumnya.
        await db.recursiveDelete(collection);
        if (!(await collection.limit(1).get()).empty) {
          // Ada yang tersisa (mis. ditulis Admin lain): ulangi dari awal.
          cursor = null;
          continue;
        }
        const done = await checkpointJob(db, uid, current, {
          stage: NEXT_STAGE, nowMs: clock(), leaseMs,
        });
        return { outcome: 'stage-complete', lease: done.lease, ...progress };
      }

      const writer = db.bulkWriter();
      try {
        // Dokumen + seluruh subkoleksinya (nested fixture dalam inventory).
        await Promise.all(page.docs.map((d) => db.recursiveDelete(d.ref, writer)));
      } finally {
        await writer.close();
      }
      cursor = page.docs[page.docs.length - 1].id;
      progress.deleted += page.size;
      progress.pages += 1;
      await onPageDeleted?.({ cursor, ...progress });

      const saved = await checkpointJob(db, uid, current, {
        stage: STAGE, cursor, nowMs: clock(), leaseMs,
      });
      current = saved.lease;
    }
  } catch (error) {
    if (LEASE_REASONS.has(error?.reason)) {
      // Worker lain memegang job; jangan mencatat kegagalan atas nama mereka.
      return { outcome: 'lease-lost', reason: error.reason, ...progress };
    }
    const reason = error?.reason ?? error?.code ?? 'unknown';
    try {
      const failure = await recordFailure(db, uid, current, { reason: String(reason), nowMs: clock() });
      return { outcome: 'failed', reason: String(reason), exhausted: failure.exhausted, ...progress };
    } catch (recordError) {
      if (LEASE_REASONS.has(recordError?.reason)) {
        return { outcome: 'lease-lost', reason: recordError.reason, ...progress };
      }
      throw recordError;
    }
  }
}

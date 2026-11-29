// B2-08: akses Firestore (Admin SDK) untuk job penghapusan. Setiap perubahan
// job + lifecycle berjalan dalam satu transaction sehingga dua worker tidak
// dapat memegang lease bersamaan dan checkpoint basi ditolak.
import { LIFECYCLE_COLLECTION } from './deletion.js';
import {
  JOB_COLLECTION, failedLifecycle, planCheckpoint, planClaim, planComplete, planExpire, planFailure, planRelease,
} from './deletion-job.js';

const refs = (db, uid) => ({
  job: db.collection(JOB_COLLECTION).doc(uid),
  lifecycle: db.collection(LIFECYCLE_COLLECTION).doc(uid),
});

const data = (snapshot) => (snapshot.exists ? snapshot.data() : null);

/**
 * Mencoba mengklaim job milik [uid]. UID berasal dari dokumen lifecycle
 * terpercaya (dipicu B2-13), bukan dari input client.
 */
export async function claimJob(db, uid, { workerId, nowMs = Date.now(), leaseMs } = {}) {
  const r = refs(db, uid);
  return db.runTransaction(async (tx) => {
    const [jobSnap, lifecycleSnap] = await Promise.all([tx.get(r.job), tx.get(r.lifecycle)]);
    const plan = planClaim(data(jobSnap), data(lifecycleSnap), { uid, workerId, nowMs, leaseMs });
    if (!plan.claimed) return plan;
    tx.set(r.job, plan.job);
    if (plan.lifecycle !== data(lifecycleSnap)) tx.set(r.lifecycle, plan.lifecycle);
    return plan;
  });
}

/** Menyimpan kemajuan; gagal dengan lease-lost/lease-expired bila basi. */
export async function checkpointJob(db, uid, lease, { stage, cursor, nowMs = Date.now(), leaseMs } = {}) {
  const r = refs(db, uid);
  return db.runTransaction(async (tx) => {
    const plan = planCheckpoint(data(await tx.get(r.job)), lease, { stage, cursor, nowMs, leaseMs });
    tx.set(r.job, plan.job);
    return plan;
  });
}

/** Melepas lease saat batas invocation tercapai (bukan kegagalan). */
export async function releaseJob(db, uid, lease, { nowMs = Date.now() } = {}) {
  const r = refs(db, uid);
  return db.runTransaction(async (tx) => {
    const plan = planRelease(data(await tx.get(r.job)), lease, { nowMs });
    tx.set(r.job, plan.job);
    return plan;
  });
}

/** Mencatat kegagalan attempt; bila habis, lifecycle menjadi failed (beku). */
export async function recordFailure(db, uid, lease, { reason, nowMs = Date.now() } = {}) {
  const r = refs(db, uid);
  return db.runTransaction(async (tx) => {
    const [jobSnap, lifecycleSnap] = await Promise.all([tx.get(r.job), tx.get(r.lifecycle)]);
    const plan = planFailure(data(jobSnap), lease, { reason, nowMs });
    tx.set(r.job, plan.job);
    if (plan.exhausted && lifecycleSnap.exists) {
      tx.set(r.lifecycle, failedLifecycle(lifecycleSnap.data(), nowMs));
    }
    return plan;
  });
}

/** B2-12: tutup job dan tulis tombstone completed secara atomik. */
export async function completeJob(db, uid, lease, { nowMs = Date.now() } = {}) {
  const r = refs(db, uid);
  return db.runTransaction(async (tx) => {
    const [jobSnap, lifecycleSnap] = await Promise.all([tx.get(r.job), tx.get(r.lifecycle)]);
    const plan = planComplete(data(jobSnap), data(lifecycleSnap), lease, { nowMs });
    if (!plan.completed) return plan;
    tx.set(r.job, plan.job);
    tx.set(r.lifecycle, plan.lifecycle);
    return plan;
  });
}

/** B2-13: tutup job yang lewat deadline (job + lifecycle failed, atomik). */
export async function expireJob(db, uid, { nowMs = Date.now() } = {}) {
  const r = refs(db, uid);
  return db.runTransaction(async (tx) => {
    const [jobSnap, lifecycleSnap] = await Promise.all([tx.get(r.job), tx.get(r.lifecycle)]);
    const plan = planExpire(data(jobSnap), data(lifecycleSnap), { nowMs });
    if (!plan.expired) return plan;
    tx.set(r.job, plan.job);
    if (plan.lifecycle) tx.set(r.lifecycle, plan.lifecycle);
    return plan;
  });
}

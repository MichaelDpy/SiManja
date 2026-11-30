import { createRequire } from 'node:module';
import { randomUUID } from 'node:crypto';
import { RECOVERY_POLICY, check, validUid, usableLifecycle, guardState, retentionCandidate,recordData,canonical } from './recovery-policy.mjs';

const require = createRequire(new URL('../functions/package.json',import.meta.url));

export function recoveryTarget(sourceProject,targetProject,env=process.env) {
  for (const project of [sourceProject,targetProject]) check(/^demo-[a-z0-9-]{1,57}$/.test(project??''),'EMULATOR_PROJECT_REQUIRED');
  check(sourceProject !== targetProject,'DISTINCT_PROJECTS_REQUIRED');
  for (const name of ['FIRESTORE_EMULATOR_HOST','FIREBASE_AUTH_EMULATOR_HOST']) {
    const host=env[name];
    check(typeof host === 'string' && host.length > 0,'EMULATOR_HOST_REQUIRED');
    let url;
    try { url=new URL(`http://${host}`); } catch { throw new Error('INVALID_EMULATOR_HOST'); }
    check(['localhost','127.0.0.1'].includes(url.hostname) && !!url.port && !url.username && !url.password &&
      url.pathname === '/' && !url.search && !url.hash,'INVALID_EMULATOR_HOST');
  }
}

export function createRecoveryPair(sourceProject,targetProject) {
  recoveryTarget(sourceProject,targetProject); // Guard before importing/opening Admin clients.
  const {initializeApp,deleteApp}=require('firebase-admin/app');
  const {getFirestore,Timestamp}=require('firebase-admin/firestore');
  const {getAuth}=require('firebase-admin/auth');
  function adapter(project) {
    const app=initializeApp({projectId:project},`recovery-${randomUUID()}`);
    const db=getFirestore(app),auth=getAuth(app);
    const encode=(data)=>Object.fromEntries(Object.entries(data).map(([key,value]) =>
      [key,['date','createdAt','updatedAt'].includes(key) ? new Timestamp(value.seconds,value.nanoseconds) : value]));
    return {
      project,db,auth,
      close:()=>deleteApp(app),
      async identityActive(uid) {
        try { return !(await auth.getUser(uid)).disabled; }
        catch(error) { if(error.code==='auth/user-not-found') return false; throw error; }
      },
      async lifecycle(uid) {
        const snap=await db.collection('accountLifecycle').doc(uid).get();
        return snap.exists ? snap.data() : null;
      },
      async readAccount(uid) {
        check(validUid(uid),'INVALID_UID');
        const ref=db.collection('users').doc(uid);
        const subcollections=await ref.listCollections();
        check(subcollections.every((item)=>item.id==='transactions'),'UNKNOWN_SUBCOLLECTION');
        return db.runTransaction(async(tx)=>{
          const profile=await tx.get(ref);
          const transactions=await tx.get(ref.collection('transactions').limit(RECOVERY_POLICY.maxTransactionsPerAccount+1));
          check(profile.exists,'PROFILE_MISSING');
          check(transactions.size<=RECOVERY_POLICY.maxTransactionsPerAccount,'TRANSACTION_LIMIT');
          return {uid,profile:profile.data(),transactions:transactions.docs.map((item)=>({id:item.id,data:item.data()}))};
        },{maxAttempts:3});
      },
      async assertEmpty() {
        const profiles=await db.collection('users').limit(1).get();
        const orphans=await db.collectionGroup('transactions').limit(1).get();
        check(profiles.empty && orphans.empty,'TARGET_BUSINESS_DATA_NOT_EMPTY');
      },
      async preserveGuard(uid,state) {
        const ref=db.collection('accountLifecycle').doc(uid);
        await db.runTransaction(async(tx)=>{
          const existing=await tx.get(ref);
          if(!existing.exists || usableLifecycle(existing.data())) tx.set(ref,{state:guardState({state})});
        },{maxAttempts:3});
      },
      async writeAccount(account) {
        const ref=db.collection('users').doc(account.uid);
        await db.runTransaction(async(tx)=>{
          const profile=await tx.get(ref);
          const rows=await tx.get(ref.collection('transactions').limit(1));
          const lifecycle=await tx.get(db.collection('accountLifecycle').doc(account.uid));
          check(!profile.exists && rows.empty,'TARGET_BUSINESS_DATA_NOT_EMPTY');
          check(!lifecycle.exists || usableLifecycle(lifecycle.data()),'TARGET_LIFECYCLE_BLOCKED');
          tx.create(ref,encode(account.profile));
          for(const item of account.transactions) tx.create(ref.collection('transactions').doc(item.id),encode(item.data));
        },{maxAttempts:3});
      },
      async discardCreatedAccount(account,state) {
        const ref=db.collection('users').doc(account.uid);
        const guard=db.collection('accountLifecycle').doc(account.uid);
        await db.runTransaction(async(tx)=>{
          const profile=await tx.get(ref);
          const rows=await tx.get(ref.collection('transactions').limit(RECOVERY_POLICY.maxTransactionsPerAccount+1));
          const lifecycle=await tx.get(guard);
          if(profile.exists || !rows.empty) {
            check(profile.exists && rows.size===account.transactions.length,'RECOVERY_ROLLBACK_CONFLICT');
            const actual={profile:recordData('profile',profile.data()),transactions:rows.docs.map((row)=>({id:row.id,data:recordData('transaction',row.data())})).sort((a,b)=>a.id.localeCompare(b.id))};
            const expected={profile:account.profile,transactions:[...account.transactions].sort((a,b)=>a.id.localeCompare(b.id))};
            check(canonical(actual)===canonical(expected),'RECOVERY_ROLLBACK_CONFLICT');
            for(const row of rows.docs) tx.delete(row.ref);
            tx.delete(ref);
          }
          if(!lifecycle.exists || usableLifecycle(lifecycle.data())) tx.set(guard,{state:guardState({state})});
        },{maxAttempts:3});
      },
      async retentionCandidates(nowMs) {
        const quota=await db.collection('accountUsageLimits').where('expiresAtMs','<=',nowMs-RECOVERY_POLICY.quotaGraceMs).limit(RECOVERY_POLICY.retentionBatch+1).get();
        const jobs=await db.collection('accountDeletionJobs').where('completedAtMs','<=',nowMs-RECOVERY_POLICY.jobRetentionMs).limit(RECOVERY_POLICY.retentionBatch+1).get();
        const all=[...quota.docs,...jobs.docs];
        return {hasMore:quota.size>RECOVERY_POLICY.retentionBatch || jobs.size>RECOVERY_POLICY.retentionBatch || all.length>RECOVERY_POLICY.retentionBatch,
          items:all.slice(0,RECOVERY_POLICY.retentionBatch).map((item)=>({collection:item.ref.parent.id,id:item.id,data:item.data()}))};
      },
      async removeRetained(item,nowMs) {
        const ref=db.collection(item.collection).doc(item.id);
        return db.runTransaction(async(tx)=>{
          const current=await tx.get(ref);
          if(!current.exists || !retentionCandidate(item.collection,current.data(),nowMs)) return false;
          if(item.collection==='accountDeletionJobs') {
            const lifecycle=await tx.get(db.collection('accountLifecycle').doc(item.id));
            if(!validUid(item.id) || current.data().uid!==item.id ||
              typeof current.data().requestId!=='string' || !current.data().requestId ||
              !lifecycle.exists || lifecycle.data().state!=='completed' ||
              lifecycle.data().requestId!==current.data().requestId) return false;
          }
          tx.delete(ref);
          return true;
        },{maxAttempts:3});
      },
    };
  }
  const source=adapter(sourceProject),target=adapter(targetProject);
  return {source,target,close:async()=>{await source.close();await target.close();}};
}

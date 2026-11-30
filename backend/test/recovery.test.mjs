import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { beforeEach,afterEach,test } from 'node:test';
import { readFile,mkdtemp,rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { initializeTestEnvironment } from '@firebase/rules-unit-testing';
import { doc,getDoc,setDoc,updateDoc,serverTimestamp } from 'firebase/firestore';
import { createRecoveryPair } from '../scripts/recovery-firestore.mjs';
import { captureRecovery,restoreRecovery,retainRecovery } from '../scripts/recovery.mjs';
import { main as recoveryCli } from '../scripts/recovery-drill.mjs';
import { usageDocumentId } from '../functions/src/usage-quota.js';
import { emulatorAddress } from './support/emulator.mjs';

let pair,rules;
const uidA='recovery-owner-A',uidB='recovery-owner-B';
const now=Date.now;
const fixtureTs={seconds:Date.parse('2026-11-01T01:02:03Z')/1000,nanoseconds:123456000};
function profile(name) {return {name,phone:'',address:'',city:'',job:'',monthlyIncome:Number.MAX_SAFE_INTEGER,
  darkMode:true,notifEnabled:true,createdAt:fixtureTs,updatedAt:fixtureTs,revision:3};}
function transaction(amount=Number.MAX_SAFE_INTEGER) {return {category:'Gaji',description:'Synthetic recovery fixture',amount,isIncome:true,
  date:{seconds:Date.parse('2024-02-29T00:00:00Z')/1000,nanoseconds:0},dateVersion:2,createdAt:fixtureTs,updatedAt:fixtureTs,revision:4};}

beforeEach(async()=>{
  emulatorAddress('FIRESTORE_EMULATOR_HOST');emulatorAddress('FIREBASE_AUTH_EMULATOR_HOST');
  const id=randomUUID().slice(0,8);
  pair=createRecoveryPair(`demo-recovery-${id}-source`,`demo-recovery-${id}-target`);
  const address=emulatorAddress('FIRESTORE_EMULATOR_HOST');
  rules=await initializeTestEnvironment({projectId:pair.target.project,firestore:{host:address.host,port:address.port,
    rules:await readFile(new URL('../firestore.rules',import.meta.url),'utf8')}});
  // Seed through a separate create-only adapter; recovery itself never creates Auth users.
  for(const adapter of [pair.source,pair.target]) for(const uid of [uidA,uidB]) {
    await adapter.auth.createUser({uid,email:`${uid}@example.test`,password:'Local-Recovery-123!'});
  }
  for(const uid of [uidA,uidB]) await pair.source.writeAccount({uid,profile:profile(uid),transactions:[
    {id:'one',data:transaction()},{id:'two',data:transaction(1)},
  ]});
});
afterEach(async()=>{await rules?.cleanup();await pair?.close();});
async function backup() {return (await captureRecovery(pair.source,{uids:[uidA,uidB],quiesced:true})).snapshot;}
const applyOptions=()=>({apply:true,confirmTarget:pair.target.project,quiesced:true});

test('C12: dry-run writes nothing; restore verifies schema/dates/amounts and UID ownership',async()=>{
  const snapshot=await backup();
  const dry=await restoreRecovery(pair.source,pair.target,snapshot);
  assert.equal(dry.mode,'dry-run');assert.equal(dry.restoredRecords,0);
  assert.equal((await pair.target.db.collection('users').get()).empty,true);
  const result=await restoreRecovery(pair.source,pair.target,snapshot,applyOptions());
  assert.equal(result.restoredAccounts,2);assert.equal(result.restoredRecords,6);
  assert.equal(result.verifiedAccounts,2);assert.equal(result.rpoMet,true);assert.equal(result.rtoMet,true);
  assert.equal(result.plannedTransactionRupiah,(2n*(BigInt(Number.MAX_SAFE_INTEGER)+1n)).toString());
  assert.equal(result.activated,false);
  const actual=await pair.target.readAccount(uidA);
  assert.equal(actual.profile.createdAt.nanoseconds,123456000);
  assert.equal(actual.transactions[0].data.date.nanoseconds,0);
  assert.equal(actual.transactions[0].data.amount,Number.MAX_SAFE_INTEGER);
  const owner=rules.authenticatedContext(uidA).firestore();
  const other=rules.authenticatedContext(uidB).firestore();
  assert.equal((await getDoc(doc(owner,'users',uidA))).exists(),true);
  await assert.rejects(getDoc(doc(other,'users',uidA)),(error)=>error.code==='permission-denied');
  await updateDoc(doc(owner,'users',uidA,'transactions','one'),{amount:123,revision:5,updatedAt:serverTimestamp()});
  assert.equal((await getDoc(doc(owner,'users',uidA,'transactions','one'))).data().amount,123);
  console.log(`C12 local drill: 6 records verified, RPO ${result.snapshotAgeMs}ms, RTO ${result.elapsedMs}ms.`);
});

test('C12: deletion after backup excludes old data and carries tombstone without reviving Auth',async()=>{
  const snapshot=await backup();
  await pair.source.db.collection('accountLifecycle').doc(uidB).set({state:'completed',requestId:'req_deleted123'});
  await pair.source.auth.deleteUser(uidB);
  const result=await restoreRecovery(pair.source,pair.target,snapshot,applyOptions());
  assert.equal(result.skipped,1);assert.equal(result.restoredAccounts,1);
  assert.equal((await pair.target.db.collection('users').doc(uidB).get()).exists,false);
  assert.equal((await pair.target.db.collection('users').doc(uidB).collection('transactions').get()).empty,true);
  assert.equal((await pair.target.lifecycle(uidB)).state,'completed');
  await assert.rejects(pair.source.auth.getUser(uidB),(error)=>error.code==='auth/user-not-found');
  const deletedClient=rules.authenticatedContext(uidB).firestore();
  await assert.rejects(setDoc(doc(deletedClient,'users',uidB),{
    ...profile('New'),revision:1,createdAt:serverTimestamp(),updatedAt:serverTimestamp(),
  }),(error)=>error.code==='permission-denied');
});

test('C12: latest blocked/unknown state or disabled/missing identity prevents recovery',async()=>{
  const snapshot=await backup();
  await pair.source.db.collection('accountLifecycle').doc(uidA).set({state:'future-state'});
  await pair.target.auth.updateUser(uidB,{disabled:true});
  const result=await restoreRecovery(pair.source,pair.target,snapshot,applyOptions());
  assert.equal(result.restoredRecords,0);assert.equal(result.skipped,2);
  assert.equal((await pair.target.lifecycle(uidA)).state,'recovery-blocked');
  assert.equal((await pair.target.db.collection('users').get()).empty,true);
  await pair.source.db.collection('accountLifecycle').doc(uidA).set({state:'cancelled'});
  await pair.target.auth.updateUser(uidB,{disabled:false});
  await pair.target.db.collection('accountLifecycle').doc(uidB).set({state:'completed'});
  const second=await restoreRecovery(pair.source,pair.target,snapshot,applyOptions());
  assert.equal(second.restoredRecords,0); // An older source cancellation cannot clear a target guard.
  assert.equal((await pair.target.lifecycle(uidB)).state,'completed');
});

test('C12: source is rechecked immediately before writes; no stale cancellation opens target',async()=>{
  const snapshot=await backup();
  const original=pair.source.lifecycle;
  let reads=0;
  pair.source.lifecycle=async(uid)=>{
    if(uid===uidA && ++reads===2) await pair.source.db.collection('accountLifecycle').doc(uidA).set({state:'requested'});
    return original(uid);
  };
  const result=await restoreRecovery(pair.source,pair.target,snapshot,applyOptions());
  assert.equal(result.skipped,1);assert.equal((await pair.target.lifecycle(uidA)).state,'requested');
  assert.equal((await pair.target.db.collection('users').doc(uidA).get()).exists,false);
});

test('C12: nonempty target, stale RPO and unknown subcollections are rejected',async()=>{
  const snapshot=await backup();
  await assert.rejects(restoreRecovery(pair.source,pair.target,snapshot,{...applyOptions(),clock:()=>snapshot.createdAtMs+86400001}),/RPO/);
  await pair.target.db.collection('users').doc('existing').set({keep:'untouched'});
  await assert.rejects(restoreRecovery(pair.source,pair.target,snapshot,applyOptions()),/NOT_EMPTY/);
  assert.deepEqual((await pair.target.db.collection('users').doc('existing').get()).data(),{keep:'untouched'});
  await pair.source.db.collection('users').doc(uidA).collection('unknown').doc('x').set({data:'not captured'});
  await assert.rejects(backup(),/UNKNOWN_SUBCOLLECTION/);
});

test('C12: deletion detected after a write removes only matching restored data and blocks activation',async()=>{
  const snapshot=await backup();
  const write=pair.target.writeAccount;
  pair.target.writeAccount=async(account)=>{
    await write(account);
    if(account.uid===uidA) await pair.source.db.collection('accountLifecycle').doc(uidA).set({state:'completed'});
  };
  await assert.rejects(restoreRecovery(pair.source,pair.target,snapshot,applyOptions()),/QUARANTINED/);
  assert.equal((await pair.target.db.collection('users').doc(uidA).get()).exists,false);
  assert.equal((await pair.target.db.collection('users').doc(uidA).collection('transactions').get()).empty,true);
  assert.equal((await pair.target.lifecycle(uidA)).state,'completed');
});

test('C12: retention preview and guarded deletion keep current counters and tombstones',async()=>{
  const time=now();
  const oldWindow=Math.floor((time-2*86400000)/60000)*60000;
  const oldQuota={schemaVersion:1,operation:'getAccountDeletionStatus',windowStartMs:oldWindow,count:1,expiresAtMs:oldWindow+120000};
  const quotaRef=pair.target.db.collection('accountUsageLimits').doc(usageDocumentId(uidA,'getAccountDeletionStatus'));
  await quotaRef.set(oldQuota);
  const expiredQuotaRef=pair.target.db.collection('accountUsageLimits').doc(usageDocumentId(uidB,'getAccountDeletionStatus'));
  await expiredQuotaRef.set(oldQuota);
  const jobRef=pair.target.db.collection('accountDeletionJobs').doc(uidB);
  await jobRef.set({uid:uidB,status:'done',stage:'done',completedAtMs:time-31*86400000,requestId:'req_done123'});
  await pair.target.db.collection('accountLifecycle').doc(uidB).set({state:'completed',requestId:'req_done123'});
  const mismatchedJob=pair.target.db.collection('accountDeletionJobs').doc('recovery-other-job');
  await mismatchedJob.set({uid:'recovery-other-job',status:'done',stage:'done',completedAtMs:time-31*86400000,requestId:'req_old123'});
  await pair.target.db.collection('accountLifecycle').doc('recovery-other-job').set({state:'completed',requestId:'req_new123'});
  const dry=await retainRecovery(pair.target,{clock:()=>time});
  assert.equal(dry.candidates,4);assert.equal(dry.deleted,0);
  assert.equal((await quotaRef.get()).exists,true);
  const oldItem={collection:'accountUsageLimits',id:quotaRef.id,data:oldQuota};
  const freshWindow=Math.floor(time/60000)*60000;
  await quotaRef.set({...oldQuota,windowStartMs:freshWindow,expiresAtMs:freshWindow+120000});
  assert.equal(await pair.target.removeRetained(oldItem,time),false);
  const result=await retainRecovery(pair.target,{apply:true,confirmTarget:pair.target.project,clock:()=>time});
  assert.equal(result.deleted,2);assert.equal(result.tombstonesDeleted,0);
  assert.equal((await quotaRef.get()).exists,true);assert.equal((await jobRef.get()).exists,false);
  assert.equal((await expiredQuotaRef.get()).exists,false);
  assert.equal((await mismatchedJob.get()).exists,true);
  assert.equal((await pair.target.lifecycle(uidB)).state,'completed');
});

test('C12: rollback conflict preserves another writer data and retains a blocking guard',async()=>{
  const snapshot=await backup();
  const write=pair.target.writeAccount;
  pair.target.writeAccount=async(account)=>{
    await write(account);
    if(account.uid===uidA) {
      await pair.target.db.collection('users').doc(uidA).collection('transactions').doc('one').update({amount:999});
      await pair.source.db.collection('accountLifecycle').doc(uidA).set({state:'completed'});
    }
  };
  await assert.rejects(restoreRecovery(pair.source,pair.target,snapshot,applyOptions()),/ROLLBACK_CONFLICT/);
  assert.equal((await pair.target.db.collection('users').doc(uidA).collection('transactions').doc('one').get()).data().amount,999);
  assert.equal((await pair.target.lifecycle(uidA)).state,'completed');
});

test('C12: CLI capture, default preview, explicit apply, and exclusive private output',async()=>{
  const dir=await mkdtemp(join(tmpdir(),'simanja-recovery-cli-'));
  try {
    const common=['--source-project',pair.source.project,'--target-project',pair.target.project];
    const snapshot=join(dir,'snapshot.json');
    await recoveryCli([...common,'--capture','--uids',`${uidA},${uidB}`,'--quiesced','--snapshot',snapshot,'--report',join(dir,'capture.json')]);
    const preview=await recoveryCli([...common,'--snapshot',snapshot,'--report',join(dir,'preview.json')]);
    assert.equal(preview.mode,'dry-run');assert.equal(preview.restoredRecords,0);
    await assert.rejects(recoveryCli([...common,'--snapshot',snapshot,'--report',join(dir,'bad.json'),'--apply']),/CONFIRMATION/);
    const applied=await recoveryCli([...common,'--snapshot',snapshot,'--report',join(dir,'applied.json'),'--apply','--confirm-target',pair.target.project,'--quiesced']);
    assert.equal(applied.restoredRecords,6);
    await assert.rejects(recoveryCli([...common,'--snapshot',snapshot,'--report',join(dir,'preview.json')]),(error)=>error.code==='EEXIST');
  } finally {
    assert.ok(dir.startsWith(join(tmpdir(),'simanja-recovery-cli-')));
    await rm(dir,{recursive:true,force:true});
  }
});

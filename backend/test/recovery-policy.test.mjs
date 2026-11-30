import assert from 'node:assert/strict';
import { mkdtemp,rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import { sealSnapshot,validateSnapshot,recordData,retentionCandidate,RECOVERY_POLICY } from '../scripts/recovery-policy.mjs';
import { recoveryTarget } from '../scripts/recovery-firestore.mjs';
import { parseRecoveryOptions,privateRecoveryPath,publicRecoverySummary } from '../scripts/recovery-drill.mjs';

const now=Date.UTC(2026,10,30);
const ts={seconds:Math.floor(now/1000),nanoseconds:123456000};
const profile={name:'Fixture',phone:'',address:'',city:'',job:'',monthlyIncome:Number.MAX_SAFE_INTEGER,
  darkMode:true,notifEnabled:true,createdAt:ts,updatedAt:ts,revision:3};
const transaction={category:'Gaji',description:'Fixture',amount:Number.MAX_SAFE_INTEGER,isIncome:true,
  date:{seconds:Date.parse('2024-02-29T00:00:00Z')/1000,nanoseconds:0},dateVersion:2,createdAt:ts,updatedAt:ts,revision:2};
const account=()=>({uid:'ownerA',profile:{...profile},transactions:[{id:'tx1',data:{...transaction}}]});
const env={FIRESTORE_EMULATOR_HOST:'127.0.0.1:8488',FIREBASE_AUTH_EMULATOR_HOST:'127.0.0.1:9198'};

test('C12: snapshot round-trip preserves integer rupiah, calendar dates and timestamp nanoseconds',()=>{
  const snapshot=sealSnapshot('demo-recovery-source',[account()],now);
  const restored=validateSnapshot(JSON.parse(JSON.stringify(snapshot)),'demo-recovery-source',now+1);
  assert.deepEqual(restored,snapshot);
  assert.equal(restored.accounts[0].transactions[0].data.amount,Number.MAX_SAFE_INTEGER);
  assert.deepEqual(restored.accounts[0].profile.createdAt,ts);
  const legacy={...transaction,date:{seconds:ts.seconds+43200,nanoseconds:12000}};
  delete legacy.dateVersion;
  assert.deepEqual(recordData('transaction',legacy).date,legacy.date);
});

test('C12: corrupted, foreign, expired and malformed snapshots fail before restore',()=>{
  const snapshot=sealSnapshot('demo-recovery-source',[account()],now);
  const altered=structuredClone(snapshot);
  altered.accounts[0].profile.name='Changed';
  assert.throws(()=>validateSnapshot(altered,'demo-recovery-source',now),/DIGEST/);
  assert.throws(()=>validateSnapshot(snapshot,'demo-other-source',now),/INVALID_SNAPSHOT/);
  assert.throws(()=>validateSnapshot(snapshot,'demo-recovery-source',now-1),/INVALID_SNAPSHOT/);
  assert.throws(()=>validateSnapshot(snapshot,'demo-recovery-source',now+RECOVERY_POLICY.snapshotRetentionMs+1),/EXPIRED/);
  for(const bad of [
    {...transaction,amount:0}, {...transaction,amount:1.5}, {...transaction,amount:9007199254740992},
    {...transaction,date:{seconds:ts.seconds+1,nanoseconds:0}}, {...transaction,uid:'other'},
  ]) assert.throws(()=>recordData('transaction',bad),/INVALID/);
  assert.throws(()=>sealSnapshot('demo-recovery-source',[account(),account()],now),/SCOPE/);
  const duplicate=account();duplicate.transactions.push(duplicate.transactions[0]);
  assert.throws(()=>sealSnapshot('demo-recovery-source',[duplicate],now),/TRANSACTION_ID/);
  assert.throws(()=>recordData('profile',{...profile,email:'private@example.test'}),/SCHEMA/);
  assert.throws(()=>recordData('profile',{...profile,createdAt:{...ts,nanoseconds:123456789}}),/PRECISION_UNSUPPORTED/);
});

test('C12: cloud, same-project and non-loopback targets have no escape flag',()=>{
  recoveryTarget('demo-source','demo-target',env);
  for(const projects of [['simanja-staging','demo-target'],['demo-source','production'],['demo-source','demo-source']]) {
    assert.throws(()=>recoveryTarget(...projects,env));
  }
  for(const host of [undefined,'10.0.2.2:8080','example.com:8080','user@localhost:8080','localhost:8080/?x=1','localhost']) {
    assert.throws(()=>recoveryTarget('demo-source','demo-target',{...env,FIRESTORE_EMULATOR_HOST:host}));
  }
  const base=['--source-project','demo-source','--target-project','demo-target','--snapshot','private.json','--report','report.json'];
  assert.equal(parseRecoveryOptions(base,env).apply,false);
  assert.throws(()=>parseRecoveryOptions([...base,'--apply'],env),/CONFIRMATION/);
  assert.throws(()=>parseRecoveryOptions([...base,'--apply','--confirm-target','demo-target'],env),/QUIESCENCE/);
  assert.throws(()=>parseRecoveryOptions([...base,'--allow-cloud'],env));
  assert.throws(()=>parseRecoveryOptions([...base,'--capture','--quiesced','--uids','../bad'],env));
});

test('C12: private artifacts cannot be put inside the application repository',async()=>{
  assert.ok((await privateRecoveryPath(join(tmpdir(),'recovery-private.json'))).endsWith('recovery-private.json'));
  await assert.rejects(privateRecoveryPath(join(process.cwd(),'recovery-private.json')),/OUTSIDE_REPOSITORY/);
  const dir=await mkdtemp(join(tmpdir(),'recovery-policy-'));
  try {assert.ok((await privateRecoveryPath(join(dir,'snapshot.json'))).startsWith(dir));}
  finally {
    assert.ok(dir.startsWith(join(tmpdir(),'recovery-policy-')));
    await rm(dir,{recursive:true,force:true});
  }
});

test('C12: retention never selects tombstones, active jobs or malformed quota',()=>{
  const windowMs=60000;
  const windowStartMs=Math.floor((now-2*86400000)/windowMs)*windowMs;
  const quota={schemaVersion:1,operation:'getAccountDeletionStatus',windowStartMs,count:1,expiresAtMs:windowStartMs+120000};
  assert.equal(retentionCandidate('accountUsageLimits',quota,now),true);
  assert.equal(retentionCandidate('accountUsageLimits',{...quota,count:'bad'},now),false);
  assert.equal(retentionCandidate('accountUsageLimits',{...quota,expiresAtMs:0},now),false);
  assert.equal(retentionCandidate('accountLifecycle',{state:'completed',expiresAtMs:0},now),false);
  const job={status:'done',stage:'done',completedAtMs:now-31*86400000};
  assert.equal(retentionCandidate('accountDeletionJobs',job,now),true);
  assert.equal(retentionCandidate('accountDeletionJobs',{...job,status:'leased'},now),false);
});

test('C12: console summary excludes financial totals, identities and arbitrary receipt fields',()=>{
  assert.deepEqual(publicRecoverySummary({mode:'apply',restoredRecords:6,activated:false,
    plannedTransactionRupiah:'private amount',uid:'private-user',snapshot:{password:'secret'},
    error:'private@example.test'}),{mode:'apply',restoredRecords:6,activated:false});
});

test('C12: bounded snapshot refuses large cohorts and excessive records rather than truncating',()=>{
  assert.throws(()=>sealSnapshot('demo-source',Array.from({length:21},(_,i)=>({...account(),uid:`owner-${i}`})),now),/SCOPE/);
  const excessive=account();
  excessive.transactions=Array.from({length:201},(_,i)=>({id:`tx-${i}`,data:transaction}));
  assert.throws(()=>sealSnapshot('demo-source',[excessive],now),/TRANSACTION_LIMIT/);
  const many=Array.from({length:6},(_,i)=>({uid:`owner-${i}`,profile,
    transactions:Array.from({length:166},(_,j)=>({id:`tx-${j}`,data:transaction}))}));
  assert.throws(()=>sealSnapshot('demo-source',many,now),/RECORD_LIMIT/);
});

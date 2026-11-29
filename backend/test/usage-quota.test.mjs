import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { after, before, test } from 'node:test';
import { initializeApp, deleteApp } from 'firebase/app';
import { getAuth, connectAuthEmulator, createUserWithEmailAndPassword, getIdToken } from 'firebase/auth';
import { getFirestore, connectFirestoreEmulator, doc, getDoc, setDoc, deleteDoc, terminate } from 'firebase/firestore';
import { getFunctions, connectFunctionsEmulator, httpsCallable } from 'firebase/functions';
import { consumeUsage, enforceUsage, USAGE_COLLECTION, usageDocumentId } from '../functions/src/usage-quota.js';
import { USAGE_POLICIES } from '../functions/src/usage-limits.js';
import { adminServices } from './support/admin.mjs';
import { emulatorAddress, projectId } from './support/emulator.mjs';

const requestOp = 'requestAccountDeletion';
const t0 = Date.UTC(2026, 10, 30, 3);
let admin;
const clients = [];
before(() => { admin = adminServices(); });
after(async () => {
  for (const client of clients) { await terminate(client.db); await deleteApp(client.app); }
  await admin.close();
});
const refFor = (uid, operation = requestOp) => admin.db.collection(USAGE_COLLECTION).doc(usageDocumentId(uid, operation));

async function client() {
  const app = initializeApp({projectId, apiKey:'emulator-only', appId:'emulator-only'}, `usage-${randomUUID()}`);
  const auth = getAuth(app);
  connectAuthEmulator(auth, emulatorAddress('FIREBASE_AUTH_EMULATOR_HOST').origin, {disableWarnings:true});
  const db = getFirestore(app);
  const fs = emulatorAddress('FIRESTORE_EMULATOR_HOST');
  connectFirestoreEmulator(db, fs.host, fs.port);
  const functions = getFunctions(app, 'us-central1');
  const address = process.env.FUNCTIONS_EMULATOR_HOST;
  assert.ok(address, 'Set FUNCTIONS_EMULATOR_HOST for the isolated local test.');
  const target = new URL(`http://${address}`);
  assert.ok(['localhost','127.0.0.1'].includes(target.hostname));
  connectFunctionsEmulator(functions, target.hostname, Number(target.port));
  const result = {app, auth, db, call: (name, data) => httpsCallable(functions, name)(data).then((r) => r.data)};
  clients.push(result);
  return result;
}
async function signedIn() {
  const c = await client();
  const {user} = await createUserWithEmailAndPassword(c.auth, `${randomUUID()}@example.test`, 'Local-usage-Test123!');
  return {...c, user, uid:user.uid};
}

test('C11: measured sequential quota I/O; rejected request does not write', async () => {
  const uid = randomUUID();
  let reads = 0, writes = 0;
  const measuredDb = {
    collection: (...args) => admin.db.collection(...args),
    runTransaction: (action, options) => admin.db.runTransaction((tx) => action({
      get: (ref) => { reads++; return tx.get(ref); },
      set: (ref, data) => { writes++; return tx.set(ref, data); },
    }), options),
  };
  for (let i=0; i<6; i++) await consumeUsage(measuredDb, uid, requestOp, {clock:()=>t0});
  await assert.rejects(consumeUsage(measuredDb, uid, requestOp, {clock:()=>t0}), (e) => e.code==='resource-exhausted');
  assert.equal(reads, 7);
  assert.equal(writes, 6);
  assert.equal((await refFor(uid).get()).data().count, 6);
  console.log('C11 measured local quota: 7 attempts, 6 admitted, 7 transaction reads, 6 set calls; no retry contention.');
  await consumeUsage(admin.db, uid, requestOp, {clock:()=>t0+60_000});
  assert.equal((await refFor(uid).get()).data().count, 1);
});

test('C11: concurrent instances share a durable allowance and do not consume another UID/operation', async () => {
  const uid = randomUUID();
  const anotherAdmin = adminServices();
  try {
    const results = await Promise.allSettled(Array.from({length:12}, (_,i) =>
      consumeUsage(i%2 ? admin.db : anotherAdmin.db, uid, requestOp, {clock:()=>t0})));
    const admitted = results.filter((r)=>r.status==='fulfilled').length;
    assert.ok(admitted>0 && admitted<=USAGE_POLICIES[requestOp].limit);
    const stored = (await refFor(uid).get()).data();
    assert.equal(stored.count, admitted);
    for (const result of results.filter((r)=>r.status==='rejected')) {
      assert.ok(['resource-exhausted','unavailable'].includes(result.reason.code));
    }
    await consumeUsage(admin.db, randomUUID(), requestOp, {clock:()=>t0});
    await consumeUsage(admin.db, uid, 'cancelAccountDeletion', {clock:()=>t0});
    assert.equal((await refFor(uid,'cancelAccountDeletion').get()).data().count,1);
    assert.ok(!JSON.stringify(stored).includes(uid));
    console.log(`C11 local concurrency: 12 attempts, ${admitted} admitted (limit 6); separate Admin clients.`);
  } finally { await anotherAdmin.close(); }
});

test('C11: actual callable retries hit quota; status/cancel and another account remain usable', async () => {
  const a = await signedIn();
  const b = await signedIn();
  const requestId = `req_${randomUUID()}`;
  for(let i=0;i<6;i++) {
    const result = await a.call(requestOp,{requestId});
    assert.equal(result.created,i===0);
    assert.equal(result.requestId,requestId);
  }
  await assert.rejects(a.call(requestOp,{requestId}), (e) => {
    assert.equal(e.code,'functions/resource-exhausted');
    assert.equal(e.details.reason,'usage-rate-limit');
    assert.ok(e.details.retryAfterMs>0 && e.details.retryAfterMs<=60_000);
    assert.match(e.details.correlationId,/^diag_[a-f0-9]{32}$/);
    return true;
  });
  assert.equal((await a.call('getAccountDeletionStatus',{})).state,'requested');
  assert.equal((await a.call('cancelAccountDeletion',{})).state,'cancelled');
  assert.equal((await b.call('getAccountDeletionStatus',{})).state,'none');
});

test('C11: unauthenticated/invalid input cannot create quota or lifecycle data', async () => {
  const c = await client();
  const countBefore = (await admin.db.collection(USAGE_COLLECTION).get()).size;
  for(const [op,data] of [['getAccountDeletionStatus',{}],[requestOp,{requestId:'req_valid123'}],['cancelAccountDeletion',{}]]) {
    await assert.rejects(c.call(op,data),(e)=>e.code==='functions/unauthenticated');
  }
  assert.equal((await admin.db.collection(USAGE_COLLECTION).get()).size,countBefore);
  const a=await signedIn();
  await assert.rejects(a.call(requestOp,{requestId:'x'.repeat(100_000)}),(e)=>e.code==='functions/invalid-argument');
  assert.equal((await refFor(a.uid).get()).exists,false);
  assert.equal((await admin.db.collection('accountLifecycle').doc(a.uid).get()).exists,false);
});

test('C11: quota corruption fails closed; kill switch does not consume quota', async () => {
  const a=await signedIn();
  await refFor(a.uid).set({schemaVersion:1,operation:requestOp,count:'reset-me',windowStartMs:t0});
  await assert.rejects(a.call(requestOp,{requestId:'req_valid123'}),(e)=>
    e.code==='functions/unavailable' && e.details.reason==='usage-state-invalid');
  const uid=randomUUID();
  await assert.rejects(enforceUsage(admin.db,{auth:{uid},data:{requestId:'req_valid123'}},requestOp,
    {env:{SIMANJA_DELETION_REQUESTS_ENABLED:'false'}}),(e)=>e.reason==='usage-disabled');
  assert.equal((await refFor(uid).get()).exists,false);
});

test('C11: quota documents remain admin-only even for owner and admin claim', async () => {
  const a=await signedIn();
  await consumeUsage(admin.db,a.uid,requestOp,{clock:()=>t0});
  await admin.auth.setCustomUserClaims(a.uid,{admin:true});
  await getIdToken(a.user,true);
  const ref=doc(a.db,USAGE_COLLECTION,usageDocumentId(a.uid,requestOp));
  for(const action of [()=>getDoc(ref),()=>setDoc(ref,{count:0}),()=>deleteDoc(ref)]) {
    await assert.rejects(action(),(e)=>e.code==='permission-denied');
  }
});

test('C11: production worker pause leaves lifecycle/job state untouched', async () => {
  const old=process.env.SIMANJA_DELETION_WORKER_ENABLED;
  const uid=randomUUID();
  const ref=admin.db.collection('accountLifecycle').doc(uid);
  await ref.set({state:'requested',requestId:'req_pause123'});
  try {
    process.env.SIMANJA_DELETION_WORKER_ENABLED='false';
    const functions=await import('../functions/src/index.js');
    await functions.sweepAccountDeletions.run({});
    assert.deepEqual((await ref.get()).data(),{state:'requested',requestId:'req_pause123'});
    assert.equal((await admin.db.collection('accountDeletionJobs').doc(uid).get()).exists,false);
  } finally {
    if(old===undefined) delete process.env.SIMANJA_DELETION_WORKER_ENABLED;
    else process.env.SIMANJA_DELETION_WORKER_ENABLED=old;
  }
});

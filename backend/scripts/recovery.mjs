import { performance } from 'node:perf_hooks';
import {
  RECOVERY_POLICY, check, validUid, usableLifecycle, guardState,
  sealSnapshot, validateSnapshot, recordData, canonical, retentionCandidate,
} from './recovery-policy.mjs';

export async function captureRecovery(source,{uids,quiesced=false,clock=Date.now}={}) {
  check(quiesced,'SOURCE_QUIESCENCE_REQUIRED');
  check(Array.isArray(uids) && uids.length>0 && uids.length<=RECOVERY_POLICY.maxAccounts &&
    uids.every(validUid) && new Set(uids).size===uids.length,'INVALID_ACCOUNT_SCOPE');
  const start=clock();
  const accounts=[];
  let skipped=0,records=0;
  for(const uid of uids) {
    if(!usableLifecycle(await source.lifecycle(uid)) || !await source.identityActive(uid)) { skipped++; continue; }
    const account=await source.readAccount(uid);
    records+=1+account.transactions.length;
    check(records<=RECOVERY_POLICY.maxRecords,'RECORD_LIMIT');
    accounts.push(account);
  }
  // Stamp the beginning, not the end, so the age never understates capture time.
  return {snapshot:sealSnapshot(source.project,accounts,start),summary:{accounts:accounts.length,skipped,
    records:accounts.reduce((sum,a)=>sum+1+a.transactions.length,0)}};
}

export async function restoreRecovery(source,target,input,{
  apply=false,confirmTarget,quiesced=false,clock=Date.now,
}={}) {
  const started=performance.now();
  check(source.project!==target.project && /^demo-/.test(source.project) && /^demo-/.test(target.project),'DISTINCT_EMULATOR_PROJECTS_REQUIRED');
  const snapshot=validateSnapshot(input,source.project,clock());
  const ageMs=clock()-snapshot.createdAtMs;
  if(apply) {
    check(confirmTarget===target.project,'TARGET_CONFIRMATION_REQUIRED');
    check(quiesced,'SOURCE_QUIESCENCE_REQUIRED');
    check(ageMs<=RECOVERY_POLICY.rpoMs,'RPO_TARGET_NOT_MET');
  }
  await target.assertEmpty(); // Never overwrite/merge an existing business dataset.
  async function inspect(uid) {
    const sourceState=await source.lifecycle(uid);
    const targetState=await target.lifecycle(uid);
    const active=await source.identityActive(uid) && await target.identityActive(uid);
    return {eligible:usableLifecycle(sourceState) && usableLifecycle(targetState) && active,
      sourceState,targetState};
  }
  const plan=[];
  for(const account of snapshot.accounts) plan.push({account,...await inspect(account.uid)});
  let restoredAccounts=0,restoredRecords=0,skipped=0;
  const applied=[];
  let totalRupiah=0n;
  for(const entry of plan) {
    const current=apply ? await inspect(entry.account.uid) : entry;
    if(!current.eligible) {
      skipped++;
      if(apply && !usableLifecycle(current.sourceState)) {
        await target.preserveGuard(entry.account.uid,guardState(current.sourceState));
      }
      continue;
    }
    for(const item of entry.account.transactions) totalRupiah+=BigInt(item.data.amount);
    if(apply) {
      await target.writeAccount(entry.account);
      applied.push(entry.account);
      restoredAccounts++;
      restoredRecords+=1+entry.account.transactions.length;
    }
  }
  // A changing source invalidates the drill; the target must stay isolated.
  // Cross-project transactions cannot make source/Auth and target atomic.
  for(const account of applied) {
    const current=await inspect(account.uid);
    if(!current.eligible) {
      const state=usableLifecycle(current.sourceState) ? 'recovery-blocked' : guardState(current.sourceState);
      try { await target.discardCreatedAccount(account,state); }
      catch(error) {
        await target.preserveGuard(account.uid,state);
        throw error; // Never erase target data changed by another writer.
      }
      throw new Error('SOURCE_CHANGED_RESTORE_QUARANTINED');
    }
    const actual=await target.readAccount(account.uid);
    const normalized={uid:actual.uid,profile:recordData('profile',actual.profile),
      transactions:actual.transactions.map((item)=>({id:item.id,data:recordData('transaction',item.data)})).sort((a,b)=>a.id.localeCompare(b.id))};
    const expected={...account,transactions:[...account.transactions].sort((a,b)=>a.id.localeCompare(b.id))};
    check(canonical(normalized)===canonical(expected),'RESTORE_VERIFICATION_FAILED');
  }
  const elapsedMs=Math.ceil(performance.now()-started);
  return {mode:apply?'apply':'dry-run',sourceProject:source.project,targetProject:target.project,
    snapshotAgeMs:ageMs,rpoMet:ageMs<=RECOVERY_POLICY.rpoMs,rtoMet:elapsedMs<=RECOVERY_POLICY.rtoMs,
    elapsedMs,plannedAccounts:plan.filter((item)=>item.eligible).length,skipped,
    restoredAccounts,restoredRecords,plannedTransactionRupiah:totalRupiah.toString(),
    verifiedAccounts:applied.length,activated:false};
}

export async function retainRecovery(target,{apply=false,confirmTarget,clock=Date.now}={}) {
  check(/^demo-[a-z0-9-]{1,57}$/.test(target.project),'EMULATOR_PROJECT_REQUIRED');
  if(apply) check(confirmTarget===target.project,'TARGET_CONFIRMATION_REQUIRED');
  const nowMs=clock();
  const {items,hasMore}=await target.retentionCandidates(nowMs);
  const selected=items.filter((item)=>retentionCandidate(item.collection,item.data,nowMs));
  let deleted=0;
  if(apply) for(const item of selected) if(await target.removeRetained(item,nowMs)) deleted++;
  return {mode:apply?'apply':'dry-run',targetProject:target.project,scanned:items.length,
    candidates:selected.length,deleted,hasMore,tombstonesDeleted:0};
}

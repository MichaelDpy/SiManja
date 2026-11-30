import { createHash } from 'node:crypto';
import { timestamp, validId } from './date-migration.mjs';
import { USAGE_POLICIES } from '../functions/src/usage-limits.js';

const DAY = 86_400_000;
export const RECOVERY_POLICY = Object.freeze({
  rpoMs: DAY, rtoMs: 30 * 60_000,
  snapshotRetentionMs: 7 * DAY, quotaGraceMs: DAY, jobRetentionMs: 30 * DAY,
  maxAccounts: 20, maxTransactionsPerAccount: 200, maxRecords: 1000,
  maxFileBytes: 10 * 1024 * 1024, retentionBatch: 100,
});
const PROFILE = ['name','phone','address','city','job','monthlyIncome','darkMode','notifEnabled','createdAt','updatedAt'];
const TRANSACTION = ['category','description','amount','isIncome','date','createdAt','updatedAt'];
const STATES = new Set(['requested','processing','failed','completed','cancelled']);
export const usableLifecycle = (data) => data == null || data.state === 'cancelled';
export const guardState = (data) => STATES.has(data?.state) ? data.state : 'recovery-blocked';

export function check(condition, code) { if (!condition) throw new Error(code); }
export function validUid(uid) { return validId(uid) && uid.length <= 128; }
const integer = (value, min=0) => Number.isSafeInteger(value) && value >= min;
const text = (value, max, required=false) => typeof value === 'string' && value.length <= max && (!required || !!value.trim());

export function canonical(value) {
  if (Array.isArray(value)) return `[${value.map(canonical).join(',')}]`;
  if (value && typeof value === 'object') return `{${Object.keys(value).sort().map((key)=>`${JSON.stringify(key)}:${canonical(value[key])}`).join(',')}}`;
  return JSON.stringify(value);
}
const digest = (body) => createHash('sha256').update(canonical(body)).digest('hex');

/** Explicitly encode only the existing profile/transaction schema. Timestamp
 * seconds/nanoseconds and safe integer rupiah are preserved without conversion.
 */
export function recordData(kind, raw) {
  const required = kind === 'profile' ? PROFILE : TRANSACTION;
  const allowed = [...required,'revision',...(kind === 'transaction' ? ['dateVersion'] : [])];
  check(raw && typeof raw === 'object' && !Array.isArray(raw) &&
    required.every((key)=>Object.hasOwn(raw,key)) && Object.keys(raw).every((key)=>allowed.includes(key)), 'INVALID_RECORD_SCHEMA');
  const result = Object.fromEntries(Object.entries(raw).map(([key,value]) => {
    if(!['date','createdAt','updatedAt'].includes(key)) return [key,value];
    const point=timestamp(value);
    check(point.nanoseconds % 1000 === 0,'TIMESTAMP_PRECISION_UNSUPPORTED');
    return [key,point];
  }));
  if (Object.hasOwn(result,'revision')) check(integer(result.revision,1),'INVALID_REVISION');
  if (kind === 'profile') {
    check(text(result.name,120,true) && text(result.phone,30) && text(result.address,500) &&
      text(result.city,120) && text(result.job,120) && integer(result.monthlyIncome) &&
      typeof result.darkMode === 'boolean' && typeof result.notifEnabled === 'boolean', 'INVALID_PROFILE');
    const phone = result.phone.replace(/[\s()+-]/g,'');
    check(!result.phone.trim() || /^[0-9]{9,15}$/.test(phone), 'INVALID_PHONE');
  } else {
    check(text(result.category,120,true) && text(result.description,1000,true) &&
      integer(result.amount,1) && typeof result.isIncome === 'boolean','INVALID_TRANSACTION');
    check(result.date.seconds >= Date.parse('1900-01-01T00:00:00Z')/1000 &&
      result.date.seconds < Date.parse('2201-01-01T00:00:00Z')/1000, 'INVALID_TRANSACTION_DATE');
    if (Object.hasOwn(result,'dateVersion')) check(result.dateVersion === 2 &&
      result.date.seconds % 86400 === 0 && result.date.nanoseconds === 0,'INVALID_CALENDAR_DATE');
  }
  return result;
}

function accountsData(accounts) {
  check(Array.isArray(accounts) && accounts.length > 0 && accounts.length <= RECOVERY_POLICY.maxAccounts,'INVALID_ACCOUNT_SCOPE');
  const uids = new Set();
  let records = 0;
  const result = accounts.map((account) => {
    check(account && Object.keys(account).sort().join(',') === 'profile,transactions,uid' && validUid(account.uid) && !uids.has(account.uid),'INVALID_ACCOUNT_SCOPE');
    uids.add(account.uid);
    check(Array.isArray(account.transactions) && account.transactions.length <= RECOVERY_POLICY.maxTransactionsPerAccount,'TRANSACTION_LIMIT');
    const ids = new Set();
    const transactions = account.transactions.map((item) => {
      check(item && Object.keys(item).sort().join(',') === 'data,id' && validId(item.id) && !ids.has(item.id),'INVALID_TRANSACTION_ID');
      ids.add(item.id);
      return {id:item.id,data:recordData('transaction',item.data)};
    });
    records += 1 + transactions.length;
    return {uid:account.uid,profile:recordData('profile',account.profile),transactions};
  });
  check(records <= RECOVERY_POLICY.maxRecords,'RECORD_LIMIT');
  return result;
}

export function sealSnapshot(sourceProject, accounts, createdAtMs=Date.now()) {
  check(/^demo-[a-z0-9-]{1,57}$/.test(sourceProject) && integer(createdAtMs),'INVALID_SNAPSHOT');
  const body={format:'simanja.recovery.v1',sourceProject,createdAtMs,accounts:accountsData(accounts)};
  return {...body,digest:digest(body)};
}

export function validateSnapshot(snapshot, sourceProject, nowMs=Date.now()) {
  check(snapshot && Object.keys(snapshot).sort().join(',') === 'accounts,createdAtMs,digest,format,sourceProject' &&
    snapshot.format === 'simanja.recovery.v1' && snapshot.sourceProject === sourceProject &&
    integer(snapshot.createdAtMs) && integer(nowMs) && snapshot.createdAtMs <= nowMs,'INVALID_SNAPSHOT');
  const validated=sealSnapshot(sourceProject,snapshot.accounts,snapshot.createdAtMs);
  check(validated.digest === snapshot.digest,'SNAPSHOT_DIGEST_MISMATCH');
  check(nowMs - snapshot.createdAtMs <= RECOVERY_POLICY.snapshotRetentionMs,'SNAPSHOT_EXPIRED');
  return validated;
}

export function retentionCandidate(collection, data, nowMs) {
  check(integer(nowMs),'INVALID_CLOCK');
  if (collection === 'accountUsageLimits') {
    const policy=Object.hasOwn(USAGE_POLICIES,data?.operation??'') && USAGE_POLICIES[data.operation];
    return !!policy && data.schemaVersion === 1 && integer(data.count,1) && integer(data.windowStartMs) &&
      data.windowStartMs % policy.windowMs === 0 &&
      data.expiresAtMs === data.windowStartMs+2*policy.windowMs &&
      data.expiresAtMs <= nowMs-RECOVERY_POLICY.quotaGraceMs;
  }
  if (collection === 'accountDeletionJobs') return data?.status === 'done' && data.stage === 'done' &&
    integer(data.completedAtMs) && data.completedAtMs <= nowMs - RECOVERY_POLICY.jobRetentionMs;
  return false; // No policy can delete lifecycle/tombstones or user data.
}

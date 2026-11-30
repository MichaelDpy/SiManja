import { open,readFile,realpath,lstat } from 'node:fs/promises';
import { dirname,basename,resolve,relative,isAbsolute,sep } from 'node:path';
import { fileURLToPath,pathToFileURL } from 'node:url';
import { parseArgs } from 'node:util';
import { RECOVERY_POLICY,check,validUid } from './recovery-policy.mjs';
import { recoveryTarget,createRecoveryPair } from './recovery-firestore.mjs';
import { captureRecovery,restoreRecovery,retainRecovery } from './recovery.mjs';

const REPO=fileURLToPath(new URL('../../',import.meta.url));
export function publicRecoverySummary(result) {
  const fields=['mode','sourceProject','targetProject','accounts','skipped','records',
    'snapshotAgeMs','rpoMet','rtoMet','elapsedMs','plannedAccounts','restoredAccounts',
    'restoredRecords','verifiedAccounts','activated','scanned','candidates','deleted',
    'hasMore','tombstonesDeleted'];
  return Object.fromEntries(fields.filter((key)=>Object.hasOwn(result,key)).map((key)=>[key,result[key]]));
}
export const HELP=`SIMANJA recovery drill: local loopback emulators only; no cloud option.
Required: --source-project demo-ID --target-project demo-OTHER --report NEW_PRIVATE_PATH
Default: dry-run restore --snapshot PRIVATE_PATH
Capture: --capture --uids UID,UID --snapshot NEW_PRIVATE_PATH --quiesced
Retention preview: --retention (counter grace 24h; completed jobs 30d; never tombstones)
Apply restore/retention: --apply --confirm-target demo-OTHER; restore also --quiesced
Both FIRESTORE_EMULATOR_HOST and FIREBASE_AUTH_EMULATOR_HOST must be localhost:port.
Data/report files must be outside the Git application folder. No Auth credentials
are backed up, no Auth users are created, no target is automatically activated.`;

export function parseRecoveryOptions(args,env=process.env) {
  const {values}=parseArgs({args,strict:true,allowPositionals:false,options:{
    'source-project':{type:'string'},'target-project':{type:'string'},
    report:{type:'string'},snapshot:{type:'string'},uids:{type:'string'},
    capture:{type:'boolean',default:false},retention:{type:'boolean',default:false},
    apply:{type:'boolean',default:false},'confirm-target':{type:'string'},
    quiesced:{type:'boolean',default:false},help:{type:'boolean',default:false},
  }});
  if(values.help) return {help:true};
  const sourceProject=values['source-project'],targetProject=values['target-project'];
  recoveryTarget(sourceProject,targetProject,env);
  check(values.report?.trim(),'REPORT_REQUIRED');
  check(!(values.capture && (values.retention || values.apply)),'INVALID_MODE');
  check(!(values.retention && (values.snapshot || values.uids)) &&
    !(!values.capture && values.uids),'UNUSED_SCOPE_ARGUMENTS');
  const uids=values.uids?.split(',');
  if(values.capture) check(values.quiesced && uids?.length>0 && uids.length<=RECOVERY_POLICY.maxAccounts &&
    uids.every(validUid) && new Set(uids).size===uids.length,'CAPTURE_SCOPE_REQUIRED');
  if(!values.retention) check(values.snapshot?.trim(),'SNAPSHOT_REQUIRED');
  if(values.apply) {
    check(values['confirm-target']===targetProject,'TARGET_CONFIRMATION_REQUIRED');
    if(!values.retention) check(values.quiesced,'SOURCE_QUIESCENCE_REQUIRED');
  }
  return {sourceProject,targetProject,uids,report:values.report,snapshot:values.snapshot,
    capture:values.capture,retention:values.retention,apply:values.apply,
    confirmTarget:values['confirm-target'],quiesced:values.quiesced};
}

export async function privateRecoveryPath(path) {
  const parent=await realpath(dirname(resolve(path)));
  const target=resolve(parent,basename(path));
  const rel=relative(await realpath(REPO),target);
  check(!!rel && (rel.startsWith(`..${sep}`) || isAbsolute(rel)),'OUTPUT_MUST_BE_OUTSIDE_REPOSITORY');
  return target;
}

export async function main(args=process.argv.slice(2)) {
  const options=parseRecoveryOptions(args);
  if(options.help) {process.stdout.write(`${HELP}\n`);return;}
  const reportPath=await privateRecoveryPath(options.report);
  let snapshot;
  const snapshotPath=options.snapshot && await privateRecoveryPath(options.snapshot);
  check(snapshotPath!==reportPath,'DISTINCT_OUTPUT_PATHS_REQUIRED');
  if(snapshotPath && !options.capture) {
    const stat=await lstat(snapshotPath);
    check(stat.isFile() && !stat.isSymbolicLink() && stat.size<=RECOVERY_POLICY.maxFileBytes,'INVALID_SNAPSHOT_FILE');
    const text=await readFile(snapshotPath,'utf8');
    check(Buffer.byteLength(text)<=RECOVERY_POLICY.maxFileBytes,'SNAPSHOT_FILE_LIMIT');
    snapshot=JSON.parse(text);
  }
  const report=await open(reportPath,'wx',0o600);
  let pair,output;
  try {
    if(options.capture) output=await open(snapshotPath,'wx',0o600);
    pair=createRecoveryPair(options.sourceProject,options.targetProject);
    let result;
    if(options.capture) {
      const capture=await captureRecovery(pair.source,options);
      const text=JSON.stringify(capture.snapshot);
      check(Buffer.byteLength(text)<=RECOVERY_POLICY.maxFileBytes,'SNAPSHOT_FILE_LIMIT');
      await output.writeFile(text+'\n'); await output.sync();
      result={mode:'capture',...capture.summary};
    } else result=options.retention ? await retainRecovery(pair.target,options)
      : await restoreRecovery(pair.source,pair.target,snapshot,options);
    await report.writeFile(JSON.stringify(result,null,2)+'\n');await report.sync();
    // Financial totals are kept only in the private receipt, never console logs.
    process.stdout.write(JSON.stringify(publicRecoverySummary(result))+'\n');
    return result;
  } catch(error) {
    await report.writeFile(JSON.stringify({status:'failed',activated:false,
      partialTargetPossible:options.apply,reason:'RECOVERY_FAILED'})+'\n');
    await report.sync();
    throw error;
  } finally { await pair?.close();await output?.close();await report.close(); }
}

if(process.argv[1] && import.meta.url===pathToFileURL(resolve(process.argv[1])).href) {
  main().catch(()=>{process.stderr.write('RECOVERY_FAILED: target tetap terisolasi; periksa scope, snapshot, ledger dan receipt privat. Tidak ada aktivasi atau retry otomatis.\n');process.exitCode=1;});
}

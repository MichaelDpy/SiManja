/** No cloud bypass flag. The exception is an isolated demo namespace with
 * local Auth/Firestore hosts started by Firebase Emulator Suite. */
export function callableAppCheckOptions(env = process.env) {
  const loopback = (value) => typeof value === 'string' &&
    /^(127\.0\.0\.1|localhost):([1-9][0-9]{0,4})$/.test(value) &&
    Number(value.slice(value.lastIndexOf(':') + 1)) <= 65535;
  const project = env.GCLOUD_PROJECT;
  const local = env.FUNCTIONS_EMULATOR === 'true' &&
    typeof project === 'string' && /^demo-[a-z0-9-]+$/.test(project) &&
    (env.GCP_PROJECT === undefined || env.GCP_PROJECT === project) &&
    loopback(env.FIREBASE_AUTH_EMULATOR_HOST) &&
    loopback(env.FIRESTORE_EMULATOR_HOST);
  return Object.freeze({ enforceAppCheck: !local });
}

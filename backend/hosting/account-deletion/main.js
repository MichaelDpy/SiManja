// B2-16: glue browser untuk halaman hapus akun (Firebase JS SDK dari gstatic).
// Tidak membaca/menulis token atau password ke URL, storage, atau log; DOM
// diisi lewat textContent saja.
import {
  APP_CHECK_UNCONFIGURED, allowedActions, appCheckPlan, createDeletionFlow,
  describeStatus, errorMessage,
} from './deletion-web.js';

const SDK = 'https://www.gstatic.com/firebasejs/12.19.0';
const REGION = 'us-central1'; // sama dengan backend/functions/src/index.js
const LOCAL = ['localhost', '127.0.0.1'].includes(location.hostname);

const $ = (id) => document.getElementById(id);

async function loadConfig() {
  try {
    // Konfigurasi web publik dari Firebase Hosting (URL cadangan /__/firebase).
    const response = await fetch('/__/firebase/init.json', { cache: 'no-store' });
    if (response.ok) return await response.json();
  } catch { /* lanjut ke fallback */ }
  if (LOCAL) return { projectId: 'demo-simanja', apiKey: 'demo-api-key', authDomain: location.host };
  throw new Error('config-unavailable');
}

/** Site key reCAPTCHA v3 publik (bukan rahasia); file opsional per deploy. */
async function loadAppCheckConfig() {
  try {
    const response = await fetch('app-check.json', { cache: 'no-store' });
    if (response.ok) return await response.json();
  } catch { /* belum dikonfigurasi */ }
  return null;
}

async function loadSupport() {
  try {
    const response = await fetch('support.json', { cache: 'no-store' });
    if (!response.ok) return;
    const { email } = await response.json();
    if (typeof email !== 'string' || !/^[^@\s]+@[^@\s]+$/.test(email)) return;
    $('support-link').textContent = email;
    $('support-link').href = `mailto:${email}`;
    $('support').hidden = false;
  } catch { /* kontak belum dikonfigurasi */ }
}

function render(user, status) {
  $('signin').hidden = Boolean(user);
  $('account').hidden = !user;
  if (!user) return;
  $('account-email').textContent = user.email ?? '';
  $('status-text').textContent = status ? describeStatus(status) : 'Memuat status…';
  $('status-request').hidden = !status?.requestId;
  $('status-request').textContent = status?.requestId ? `ID permintaan: ${status.requestId}` : '';
  const actions = allowedActions(status);
  $('request-panel').hidden = !actions.request;
  $('request').textContent = status?.state === 'failed'
    ? 'Kirim ulang permintaan' : 'Kirim permintaan hapus akun';
  $('cancel').hidden = !actions.cancel;
}

function say(text) {
  $('message').textContent = text ?? '';
}

async function main() {
  void loadSupport();
  const [app, authSdk, fnSdk, config, appCheckConfig] = await Promise.all([
    import(`${SDK}/firebase-app.js`),
    import(`${SDK}/firebase-auth.js`),
    import(`${SDK}/firebase-functions.js`),
    loadConfig(),
    LOCAL ? null : loadAppCheckConfig(),
  ]);
  const firebase = app.initializeApp(config);
  // B2-19: App Check dipasang sebelum layanan Firebase lain dipakai.
  const appCheck = appCheckPlan({ local: LOCAL, config: appCheckConfig });
  if (appCheck.mode === 'recaptcha-v3') {
    const checkSdk = await import(`${SDK}/firebase-app-check.js`);
    checkSdk.initializeAppCheck(firebase, {
      provider: new checkSdk.ReCaptchaV3Provider(appCheck.siteKey),
      isTokenAutoRefreshEnabled: true,
    });
    // B2-20: inventaris SDK berubah (reCAPTCHA) → disclosure di halaman.
    $('appcheck-active').hidden = false;
  } else if (appCheck.mode === 'missing') {
    $('appcheck-missing').hidden = false;
  }
  const auth = authSdk.getAuth(firebase);
  const functions = fnSdk.getFunctions(firebase, REGION);
  if (LOCAL) {
    authSdk.connectAuthEmulator(auth, 'http://127.0.0.1:9099', { disableWarnings: true });
    fnSdk.connectFunctionsEmulator(functions, '127.0.0.1', 5001);
  }

  const flow = createDeletionFlow({
    signInWithPassword: (email, password) => authSdk.signInWithEmailAndPassword(auth, email, password),
    signInWithGoogle: () => authSdk.signInWithPopup(auth, new authSdk.GoogleAuthProvider()),
    signOut: () => authSdk.signOut(auth),
    currentUser: () => auth.currentUser,
    call: async (name, data) => {
      // Server menegakkan App Check di cloud: tanpa konfigurasi, jangan
      // memanggil (hasilnya hanya penolakan yang terlihat seperti sesi habis).
      if (appCheck.mode === 'missing') {
        throw Object.assign(new Error(APP_CHECK_UNCONFIGURED), { code: APP_CHECK_UNCONFIGURED });
      }
      return (await fnSdk.httpsCallable(functions, name)(data)).data;
    },
  });

  let status = null;
  const show = (result) => {
    if (result?.busy || result?.stale) return;
    if (result?.status) status = result.status;
    say(result?.ok === false ? result.message : '');
    render(auth.currentUser, status);
  };
  const setBusy = (on) => {
    for (const id of ['signin-submit', 'signin-google', 'request', 'cancel', 'refresh', 'signout']) {
      $(id).disabled = on;
    }
  };
  let running = false;
  let refreshQueued = false;
  const run = async (action) => {
    running = true;
    setBusy(true);
    try {
      show(await action());
    } finally {
      running = false;
      setBusy(false);
      if (refreshQueued) {
        refreshQueued = false;
        void run(flow.refresh);
      }
    }
  };

  // Status hanya direset saat identitas berganti; refresh diantre bila
  // operasi lain (mis. login) masih berjalan.
  let shownUid = null;
  authSdk.onAuthStateChanged(auth, (user) => {
    if ((user?.uid ?? null) !== shownUid) {
      shownUid = user?.uid ?? null;
      status = null;
      $('confirm').checked = false;
      say('');
    }
    render(user, status);
    if (!user || status) return;
    if (running) refreshQueued = true;
    else void run(flow.refresh);
  });

  $('signin-form').addEventListener('submit', (event) => {
    event.preventDefault();
    const password = $('password').value;
    $('password').value = '';
    void run(() => flow.signIn($('email').value, password));
  });
  $('signin-google').addEventListener('click', () => void run(flow.signInWithGoogle));
  $('request').addEventListener('click', () => void run(() => flow.request($('confirm').checked)));
  $('cancel').addEventListener('click', () => {
    if (window.confirm('Batalkan permintaan hapus akun?')) void run(flow.cancel);
  });
  $('refresh').addEventListener('click', () => void run(flow.refresh));
  $('signout').addEventListener('click', () => void run(flow.signOut));
}

main().catch((error) => say(errorMessage(error)));

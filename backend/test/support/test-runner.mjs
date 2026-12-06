import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';

// Harness wiring, bukan kode produk.
//
// `firebase emulators:exec` meng-export FIRESTORE_EMULATOR_HOST dan
// FIREBASE_AUTH_EMULATOR_HOST ke proses anak, TETAPI tidak pernah meng-export
// alamat Functions emulator. Akibatnya client callable (firebase/functions)
// pada tes terisolasi tidak punya target dan setup-nya gagal dengan
// 'Set FUNCTIONS_EMULATOR_HOST for the isolated local test.'.
//
// Runner ini menanyakan Emulator Hub (FIREBASE_EMULATOR_HUB) untuk port Functions
// yang sebenarnya sedang serve, lalu meng-export FUNCTIONS_EMULATOR_HOST sebelum
// menjalankan node --test. Host dipaksa ke loopback (127.0.0.1): binding dev
// boleh 0.0.0.0, namun client tes hanya boleh menyentuh emulator lokal, dan
// 0.0.0.0 tetap menerima koneksi loopback. Port diselaraskan otomatis dengan
// emulator yang berjalan, jadi tidak ada angka port yang di-hardcode.
async function resolveFunctionsHost() {
  const hub = process.env.FIREBASE_EMULATOR_HUB;
  assert.ok(hub, 'FIREBASE_EMULATOR_HUB belum diatur; jalankan lewat firebase emulators:exec.');
  const res = await fetch(`http://${hub}/emulators`, { signal: AbortSignal.timeout(5000) });
  assert.equal(res.status, 200, 'Emulator Hub tidak mengembalikan inventaris emulator.');
  const info = await res.json();
  const port = info?.functions?.port;
  assert.ok(Number.isInteger(port) && port > 0, 'Hub tidak melaporkan port Functions emulator.');
  return `127.0.0.1:${port}`;
}

const functionsHost = await resolveFunctionsHost();
const env = { ...process.env, FUNCTIONS_EMULATOR_HOST: functionsHost };

// Glob diekspansi oleh shell (shell:true) seperti perintah test sebelumnya.
const child = spawn('node --test --test-concurrency=1 test/*.test.mjs', {
  stdio: 'inherit',
  env,
  shell: true,
});

child.on('exit', (code, signal) => {
  process.exit(signal ? 1 : code ?? 1);
});
child.on('error', (error) => {
  console.error(error);
  process.exit(1);
});

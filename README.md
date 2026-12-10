# SIMANJA — Sistem Informasi Manajemen Keuangan

Aplikasi keuangan pribadi berbasis **Flutter/Dart**, dengan **Firebase Authentication**, **Cloud Firestore**, dan **Cloud Functions (Node.js 22)**. Fokus presentasi: pencatatan pemasukan/pengeluaran per akun, ringkasan keuangan, dan batas fitur yang dapat didemokan secara jujur.

## Mulai di sini

- **Penguji Android:** lihat [instalasi APK](#instalasi-apk-android).
- **Presenter:** gunakan [fitur dan batas demo](#fitur-dan-batas-demo); jangan menyamakan fitur dalam kode dengan layanan cloud yang sudah tersedia.
- **Pengembang:** lihat [menjalankan pengembangan](#menjalankan-pengembangan), [konfigurasi Firebase](#menghubungkan-project-firebase-asli), dan [syarat release](#syarat-mode-release).
- **Bukti pengujian:** [catatan verifikasi](#verifikasi-dan-handoff) merupakan hasil historis bertanggal, bukan bukti bahwa revisi atau APK terbaru sudah lolos.

## Fitur dan batas demo

| Area | Implementasi dan batas |
| --- | --- |
| Akun | Daftar/masuk email-password, reset password, profil/preferensi; Google opsional sesuai konfigurasi target. |
| Transaksi | Tambah, baca, ubah, hapus pemasukan/pengeluaran per UID; data akun dipisahkan oleh rules Firestore. |
| Dasbor, Data, Analitik | Ringkasan, tabel, grafik, dan ekspor CSV dari transaksi pengguna; perhitungan dilakukan di perangkat. |
| Notifikasi laporan | Notifikasi lokal dengan izin perangkat, bukan push FCM; pengiriman bergantung pengaturan OS. |
| Asisten AI | Tab kedua navigasi bawah (ikon robot, menggantikan tab Aset; tidak lagi dibuka dari Profil). Memakai callable `sendAiChatMessage` (Gemini); mengirim prompt/riwayat percakapan, bukan otomatis seluruh profil/transaksi. Persetujuan privasi diminta sekali per sesi, jatah 20 pesan/hari per akun. Riwayat hanya di memori dan dikosongkan saat logout/pergantian akun. Jawaban bergantung backend Functions: saat ini hanya lewat [mode hybrid](#batas-ai-hybrid-untuk-demo) karena Functions belum di-deploy ke cloud. |
| Aset/rekening | Belum tersedia; halaman Aset (data contoh) tidak lagi ditampilkan di navigasi. Foto profil masih lokal, bukan Firebase Storage. |
| Hapus akun | UI, callable, serta worker tersedia dalam kode dan dicatat diuji di emulator; permintaan diterima **bukan** berarti penghapusan selesai. Lihat [kontrak dan batasnya](#permintaan-hapus-akun-cloud-functions-b10). |

Alur demo inti: daftar/masuk → tambah pemasukan dan pengeluaran → edit/hapus transaksi → lihat Dasbor/Data/Analitik → ekspor CSV → (mode hybrid) tanya Asisten AI → logout dan masuk akun lain untuk menunjukkan isolasi data. Akun baru kosong; jangan menyajikan data contoh sebagai transaksi pengguna.

**Lingkungan:** pengembangan default memakai Firebase Emulator (`demo-simanja`). Catatan staging di bawah sudah mencakup login Google nyata pada build debug, tetapi tidak membuktikan seluruh fitur cloud siap. Status deployment dan ketersediaan APK harus diperiksa pada kandidat rilis terkait; README ini tidak menyatakan APK telah diunggah atau seluruh pengujian telah lolos.

### Batas AI hybrid untuk demo

Demo **hybrid hanya dipresentasikan sebagai jalur debug**, bukan fitur mandiri APK release: Auth/Firestore memakai staging cloud, sedangkan Functions memakai emulator lokal melalui `FUNCTIONS_EMULATOR_HOST` dan `FIREBASE_FUNCTIONS_PORT`. Komputer yang menjalankan Functions serta koneksi perangkat tetap diperlukan. Validator menerima override tersebut hanya pada staging non-rilis dan menolaknya pada release/production; jangan membawanya ke konfigurasi rilis.

Build hybrid untuk demo memakai mode **profile** (AOT, selancar release, tanpa banner debug; validator tetap menganggapnya non-rilis). Khusus build profile:

- ditandatangani kunci rilis bila `frontend/android/key.properties` ada, sehingga bisa dipasang menimpa APK release tanpa uninstall dan sesi login tetap ada (`frontend/android/app/build.gradle.kts`);
- HTTP tanpa TLS hanya diizinkan ke `127.0.0.1`/`localhost` (`frontend/android/app/src/profile/res/xml/network_security_config.xml`); lalu lintas lain tetap HTTPS. Build release tidak berubah.

Langkah demo (Linux, HP Android tersambung USB dengan USB debugging aktif):

1. Pastikan kunci Gemini ada di `backend/functions/.secret.local` sebagai `GEMINI_API_KEY=...` (diabaikan Git; jangan di-commit).
2. Build dan pasang sekali dari `frontend/`:

   ```bash
   flutter build apk --profile --dart-define-from-file=config/firebase.staging.json \
     --dart-define=FUNCTIONS_EMULATOR_HOST=127.0.0.1 --dart-define=FIREBASE_FUNCTIONS_PORT=5001
   adb install -r build/app/outputs/flutter-apk/app-profile.apk
   ```

3. Setiap kali akan demo, dari `backend/` (terminal dibiarkan terbuka):

   ```bash
   adb reverse tcp:5001 tcp:5001
   npx firebase emulators:start --only functions --project <ID project staging>
   ```

   Tunggu `All emulators ready`. Ulangi `adb reverse` bila kabel sempat dicabut. Functions emulator tanpa emulator Auth/Firestore memakai layanan **cloud staging** (kuota dan penghitungan pemakaian tercatat di Firestore staging).
4. Di HP buka tab **Asisten AI** → *Tinjau privasi AI* → centang persetujuan → *Setuju untuk sesi ini*.

Laptop perlu internet (Gemini dan Firestore). Bila Functions tidak berjalan, chat menampilkan "Pesan belum terkirim" dan tombol *Coba lagi*; fitur lain tetap normal.

Untuk AI pada release, callable/model cloud harus disiapkan dan diuji pada target yang disetujui (deploy Functions membutuhkan paket Blaze, `firebase functions:secrets:set GEMINI_API_KEY`, dan registrasi App Check). Adanya UI chat atau keberhasilan demo hybrid tidak membuktikan AI release tersedia; pada APK release saat ini callable belum ter-deploy (HTTP 404) sehingga tab Asisten AI menampilkan "Pesan belum terkirim". Lihat [routing Firebase](frontend/lib/core/firebase_environment.dart), [gateway AI](frontend/lib/services/cloud_ai_chat_gateway.dart), dan [callable backend](backend/functions/src/index.js).

## Instalasi APK Android

1. Buka [GitHub Releases SIMANJA](https://github.com/MichaelDpy/SiManja/releases).
2. Pilih rilis yang ingin diuji, baca catatan versi, lingkungan backend, dan keterbatasannya; unduh berkas **`.apk`** dari bagian **Assets**, bukan arsip source code.
3. Jika belum ada rilis atau aset APK, instalasi dari Releases belum tersedia; jangan menganggapnya sudah diunggah.
4. Di Android, buka APK dan izinkan instalasi dari aplikasi pengunduh bila diminta. Setelah instalasi, nonaktifkan kembali izin tersebut bila tidak diperlukan.
5. Jalankan aplikasi dengan koneksi yang sesuai catatan rilis. APK debug/emulator/hybrid dapat memerlukan komputer demo; APK release harus memenuhi syarat di bawah.

Jika pembaruan ditolak karena sertifikat berbeda, gunakan paket dengan penandatangan yang sesuai. Jangan langsung menghapus aplikasi: data lokal dapat hilang.

## Syarat mode release

- Pilih `SIMANJA_ENV=staging` atau `production` secara eksplisit, dengan konfigurasi Firebase valid untuk platformnya. Mode dev/emulator ditolak; tidak ada fallback ke data dummy.
- Jangan sertakan override emulator maupun App Check debug. Siapkan App Check dan layanan target; Google login memerlukan konfigurasi serta fingerprint penandatangan yang sesuai.
- Siapkan signing rilis Android; tanpa `frontend/android/key.properties` build berhenti, bukan memakai signing debug. Lihat [signing rilis Android](#signing-rilis-android).
- Fitur yang membutuhkan Functions (AI/hapus akun) memerlukan backend cloud yang tersedia dan telah diverifikasi. Build APK berhasil tidak sama dengan fitur backend siap.
- Uji kandidat APK pada perangkat nyata, auth, CRUD, rules/isolasi akun, App Check, serta fitur yang akan didemokan sebelum menyatakan lolos. Build/publish/deploy membutuhkan persetujuan pemilik dan tidak dilakukan oleh langkah dokumentasi ini.

Contoh build dari `frontend/`, setelah konfigurasi dan signing disiapkan:

```powershell
flutter pub get
flutter build apk --release --dart-define-from-file=config/firebase.staging.json
```

Output standar Flutter: `frontend/build/app/outputs/flutter-apk/app-release.apk`. Ini lokasi hasil build, **bukan bukti build berhasil atau aset sudah tersedia di Releases**.

## Struktur dan stack

| Lokasi | Isi |
| --- | --- |
| [frontend/](frontend/) | Flutter/Dart, layar aplikasi, model, state, aset, dan pengujian |
| [frontend/lib/repositories/](frontend/lib/repositories/) | Akses profil/transaksi berbasis Firebase |
| [backend/](backend/) | Firebase Emulator, security rules, indeks Firestore, dan tes integrasi |
| [backend/functions/](backend/functions/) | Cloud Functions v2, AI, dan pipeline hapus akun |
| [backend/hosting/account-deletion/](backend/hosting/account-deletion/) | Jalur web permintaan hapus akun |

State memakai `AppState/ChangeNotifier`; grafik memakai `fl_chart`, ekspor berbagi memakai `share_plus`, dan notifikasi memakai `flutter_local_notifications`. Versi dependensi: [pubspec Flutter](frontend/pubspec.yaml) dan [package backend](backend/package.json).

Alur data: `Auth → UID → repository → AppState/ChangeNotifier → UI`. Bootstrap ada di [firebase_bootstrap.dart](frontend/lib/core/firebase_bootstrap.dart); detail operasional dan catatan historis dipertahankan di bawah.

## Menjalankan pengembangan

Lingkungan verifikasi: Flutter 3.47.2/Dart 3.13.2, Node.js 22.20.0, JDK 25.0.2. Tooling backend mensyaratkan Node.js minimal 22.16.0. Perintah berikut memakai PowerShell dari root repository.

Terminal pertama:

```powershell
cd backend
npm.cmd ci
npm.cmd run emulators
```

Terminal kedua:

```powershell
cd frontend
flutter pub get
flutter run --dart-define=USE_FIREBASE_EMULATORS=true --dart-define=FIREBASE_PROJECT_ID=demo-simanja
```

Auth memakai port `9099`, Firestore `8080`, dan UI emulator `http://127.0.0.1:4000`. Konfigurasi server ada di `backend/firebase.json`. Host aplikasi ditentukan oleh target:

| Target | Host aplikasi |
| --- | --- |
| Android Emulator standar | Default `10.0.2.2` |
| iOS Simulator, desktop, atau browser pada komputer yang sama | Default `127.0.0.1` |
| Perangkat fisik | IP LAN komputer, melalui `--dart-define=FIREBASE_EMULATOR_HOST=IP_KOMPUTER` (perlu host emulator `0.0.0.0` secara manual) |

Server emulator kini mengikat ke `127.0.0.1` saja (lihat `backend/firebase.json`), sehingga tidak terbuka tanpa autentikasi ke jaringan lokal. Android Emulator standar tetap berfungsi karena `10.0.2.2` diteruskan ke loopback komputer. Perangkat fisik tidak dapat terhubung pada konfigurasi bawaan; bila memang diperlukan, jalankan emulator dengan host `0.0.0.0` secara manual hanya selama pengujian tersebut, pada jaringan yang Anda percaya. Bila mengubah port server, samakan `FIREBASE_AUTH_PORT` dan `FIREBASE_FIRESTORE_PORT` pada `--dart-define`. Akses HTTP emulator Android disiapkan pada konfigurasi **debug**. Target selain Android belum diverifikasi secara manual. Rujukan koneksi: [Firebase Emulator Suite](https://firebase.google.com/docs/emulator-suite/connect_and_prototype).

Buat akun demo melalui tombol daftar pada aplikasi atau melalui UI Auth Emulator. Transaksi akun baru memang kosong. Tidak ada seed otomatis dari `MockData`; data contoh hanya boleh ditambahkan secara eksplisit pada emulator. Reset password di emulator menghasilkan tautan lokal, bukan email sungguhan.

Data server emulator secara default hilang ketika emulator dihentikan. Untuk menyimpan sesi demo, jalankan `npx.cmd firebase emulators:export .cache/demo-data --project demo-simanja` dari `backend/` saat emulator masih berjalan. Pada start berikutnya gunakan:

```powershell
# Dari backend/, setelah hasil export tersedia.
npx.cmd firebase emulators:start --project demo-simanja --import=.cache/demo-data --export-on-exit=.cache/demo-data
```

Folder `.cache/` tidak ikut Git. Jangan memakai perintah pengujian untuk menyimpan data demo; tes membersihkan data emulator pengujiannya.

## Menghubungkan project Firebase asli

Pilih project yang benar di Firebase Console, daftarkan aplikasi sesuai target, aktifkan provider **Email/Password** di Authentication, dan siapkan database Cloud Firestore `(default)`. Android memakai application ID **`com.simanja.app`** (keputusan tim 26 November 2026), jadi daftarkan aplikasi Android Firebase dengan ID tersebut. Bundle ID iOS masih `com.example.simanja` karena target iOS belum diputuskan. Ikuti [setup Flutter](https://firebase.google.com/docs/flutter/setup) dan [Auth email/password](https://firebase.google.com/docs/auth/flutter/password-auth).

### Lingkungan Firebase (dev / staging / production)

Satu-satunya sumber konfigurasi adalah Dart define yang dibaca `frontend/lib/core/firebase_environment.dart`. Nilai itu divalidasi sebelum `FirebaseBootstrap` memanggil `Firebase.initializeApp`, dan hanya ada satu app Firebase default.

| `SIMANJA_ENV` | Backend | Aturan |
| --- | --- | --- |
| `dev` (default bila tidak diisi) | Firebase Emulator, project `demo-*` | Ditolak pada build rilis. `FIREBASE_EMULATOR_HOST` opsional, berupa IP/host tanpa skema atau port. |
| `staging` | Project cloud non-produksi | Wajib `FIREBASE_PROJECT_ID`, `FIREBASE_API_KEY`, `FIREBASE_APP_ID`, `FIREBASE_MESSAGING_SENDER_ID` dengan format Firebase yang sah. |
| `production` | Project cloud rilis | Aturannya sama dengan staging. Hanya aktif bila dipilih eksplisit, tidak pernah dipilih otomatis. |

Untuk staging/production, nilai berikut ditolak: project `demo-*`, placeholder `ISI_…`, App ID platform lain (misalnya App ID web pada build Android), App ID yang sender-nya tidak cocok, dan `FIREBASE_EMULATOR_HOST`. Target Web/desktop juga wajib `FIREBASE_AUTH_DOMAIN`, dan iOS wajib `FIREBASE_IOS_BUNDLE_ID`. Flag lama `USE_FIREBASE_EMULATORS` masih diterima: `true` berarti dev, `false` berarti staging. Flag itu ditolak bila bertentangan dengan `SIMANJA_ENV`.

Konfigurasi yang tidak valid menampilkan halaman "Konfigurasi Firebase tidak valid" beserta nama field yang bermasalah, tanpa menampilkan nilainya dan tanpa tombol coba lagi, karena aplikasi harus di-build ulang. Kegagalan runtime (jaringan atau emulator mati) menampilkan tombol "Coba lagi". Tidak ada fallback ke emulator atau data dummy.

Salin contoh di `frontend/config/` menjadi `firebase.<env>.json` lalu isi dengan nilai asli dari Firebase Console. File `firebase.*.json` diabaikan Git, kecuali `*.example.json` yang berisi placeholder:

```powershell
# Dari frontend/.
Copy-Item config/firebase.staging.example.json config/firebase.staging.json
```

```powershell
flutter run --dart-define-from-file=config/firebase.staging.json
```

**Login Google (opsional).** Aktifkan provider Google di Firebase Console → Authentication. Untuk Android, isi `GOOGLE_SERVER_CLIENT_ID` dengan *Web client ID* OAuth project (`…apps.googleusercontent.com`, bukan secret), lalu daftarkan fingerprint SHA-1/SHA-256 setiap kunci yang dipakai: debug tiap laptop, upload, dan Play App Signing. Kalau nilainya kosong, tombol Google tidak ditampilkan di Android. Di Web, login Google memakai popup Firebase, termasuk popup tiruan dari Auth Emulator.

Dengan setelan default Firebase "satu akun per email" (terbukti di Auth Emulator):
- Login Google memakai email akun password yang **belum terverifikasi**: UID tetap sama, tetapi Firebase mencabut password-nya.
- Bila email itu **sudah terverifikasi**, kedua metode tetap aktif.
- Aplikasi tidak pernah menggabungkan dua UID. Google milik akun lain ditolak.
- Melepas metode masuk terakhir dicegah di aplikasi, karena server Firebase sendiri mengizinkannya.

App ID berbeda untuk setiap platform, jadi siapkan file per target bila perlu. Konfigurasi client ini bukan secret server, tetapi setiap anggota mengisi target miliknya sendiri. Pengujian cloud masih parsial: lihat catatan staging bertanggal di bawah; keberhasilan login debug bukan validasi production atau seluruh layanan.

### App Check per lingkungan (C11, B2-19)

| Lingkungan | Aplikasi Flutter | Halaman web hapus akun | Callable |
| --- | --- | --- | --- |
| dev (emulator `demo-*`) | Tidak diaktifkan (`AppCheckMode.localEmulator`) | Tidak diaktifkan (localhost) | Tidak menegakkan, hanya bila Functions/Auth/Firestore Emulator loopback lengkap |
| staging | Play Integrity / App Attest; provider debug hanya bila `SIMANJA_APP_CHECK_DEBUG=true` di build non-rilis | reCAPTCHA v3 dari `backend/hosting/account-deletion/app-check.json` (`{"siteKey": "..."}`) | Menegakkan (`enforceAppCheck: true`) |
| production | Play Integrity / App Attest; debug ditolak | reCAPTCHA v3 seperti staging | Menegakkan |

- App Check diaktifkan sesudah `initializeApp` dan sebelum layanan lain dipakai (`FirebaseBootstrap`, `main.js`). Token tidak pernah dibaca, disimpan atau dicetak aplikasi; token debug dibuat SDK lalu didaftarkan di Console oleh pemilik project.
- Halaman web tanpa `app-check.json` yang valid tidak memanggil callable (server pasti menolak) dan menampilkan "verifikasi aplikasi belum dikonfigurasi" alih-alih pesan login. Site key reCAPTCHA bersifat publik; daftarkan domain Hosting di konsol reCAPTCHA dan provider di Firebase Console → App Check. CSP header/meta sudah mengizinkan domain reCAPTCHA.
- Flutter Web memakai `SIMANJA_APP_CHECK_WEB_SITE_KEY` (wajib bila Web dipakai di cloud).
- **Belum diverifikasi di cloud:** registrasi app di App Check, SHA-256 untuk Play Integrity, site key, dan enforcement Firestore/Functions di Console menunggu project staging dan izin deploy (VALIDATION_BLOCKED). Firebase menyarankan reCAPTCHA Enterprise untuk integrasi baru; v3 dipakai agar sama dengan C11 sampai pemilik project memutuskan.

### Inventaris target staging (B2-20, 1 Desember 2026)

Diperiksa read-only dengan Firebase CLI milik anggota yang diundang ke project, tanpa deploy. Selalu pakai `--project simanja-staging` secara eksplisit: repo sengaja tidak punya `.firebaserc`, karena satu alias otomatis menjadi project aktif sehingga `firebase deploy` tanpa `--project` bisa mengenai staging.

| Item | Staging (`simanja-staging`) | Lokal/emulator |
| --- | --- | --- |
| Aplikasi | 1 aplikasi Android, package `com.simanja.app`; belum ada aplikasi Web/iOS | — |
| SHA fingerprint Android | SHA-1 dan SHA-256 kunci **debug laptop Nopal** terdaftar 2 Desember 2026 (OAuth client Android terbentuk). Kunci debug laptop lain, upload key, dan Play App Signing belum | — |
| Login Google | Provider `google.com` aktif dan Web client ID cocok dengan `GOOGLE_SERVER_CLIENT_ID`; login nyata **berhasil** di Galaxy A35 (Android 16, build debug, 2 Desember 2026) sampai beranda dan Profil. App Check belum terdaftar (403, SDK memakai token placeholder); reauth/link/unlink Google di HP belum diuji | Auth Emulator |
| Firestore | `(default)`, Native, Standard | Emulator demo |
| Index | Sama dengan `firestore.indexes.json` (1 index `transactions`) | Sama |
| Rules (perilaku) | Baca tanpa login ke `users/{id}`, `users/{id}/transactions`, `accountLifecycle/{id}`, `accountDeletionJobs/{id}` → 403 `PERMISSION_DENIED` | Tes rules emulator |
| Rules (isi ruleset) | Belum dibandingkan dengan `firestore.rules` (CLI tidak menampilkan ruleset ter-deploy; cek di Console → Firestore → Rules) | — |
| Functions | **Belum ada** yang di-deploy (butuh Blaze) | 3 callable + scheduler di emulator |
| Hosting | Site `simanja-staging.web.app` ada, belum ada isi (404) | Hosting Emulator |
| App Check | Tidak dapat dibaca lewat CLI; belum ada aplikasi yang terbukti terdaftar | Kebijakan diuji unit |

Perintah read-only yang dipakai (dari `backend/`):

```powershell
npx firebase apps:list --project simanja-staging
```

```powershell
npx firebase firestore:indexes --project simanja-staging
```

```powershell
npx firebase functions:list --project simanja-staging
```

Langkah lanjutan yang butuh izin pemilik project (Michael) dan belum dilakukan: daftarkan SHA-1/SHA-256 yang tersisa (debug laptop lain, upload, Play App Signing), daftarkan aplikasi di App Check (Play Integrity, lalu Web/reCAPTCHA bila web dipakai), aktifkan Blaze lalu deploy Functions dan Hosting, kemudian uji aplikasi sah lolos dan token App Check kosong/palsu ditolak di URL nyata.

### Signing rilis Android

Build debug/profile memakai kunci debug lokal Android SDK. Build rilis (`flutter build apk --release` / `appbundle`) **hanya** memakai kunci rilis dari `frontend/android/key.properties`. Tanpa file itu, build rilis berhenti dengan pesan "memerlukan kunci rilis" dan tidak pernah memakai kunci debug.

Pemilik rilis membuat keystore di luar repository, lalu menulis `frontend/android/key.properties`:

```properties
storeFile=C:/lokasi/aman/upload-keystore.jks
storePassword=...
keyAlias=upload
keyPassword=...
```

`key.properties`, `*.jks`, `*.keystore`, dan `*.p12` diabaikan Git. Jangan mengirim keystore atau password lewat chat, PR, atau file bersama. Fingerprint SHA-1/SHA-256 sertifikat (bukan rahasia) didaftarkan ke Firebase/Google untuk login Google: kunci debug setiap laptop berbeda, sedangkan fingerprint kunci rilis dan Play App Signing dicatat saat kunci tersebut tersedia.

**Input kandidat rilis Android (B2-21, 1 Desember 2026):**

| Input | Nilai | Sumber |
| --- | --- | --- |
| Package / applicationId | `com.simanja.app` | `android/app/build.gradle.kts` (B02) |
| Nama di launcher | `SIMANJA` | `AndroidManifest.xml` |
| Versi | `1.0.0+1` (versionName+versionCode) | `pubspec.yaml`; naikkan `+N` untuk setiap unggahan Play |
| minSdk / targetSdk / compileSdk | 24 / 36 / 36 | Snapshot Flutter 3.47.2; guard lokal build menolak targetSdk < 36 |
| Toolchain native | AGP 9.1.0, NDK 28.2 (16 KB default), Gradle 9.3.1 | `settings.gradle.kts`, Flutter SDK |
| Config Firebase | `--dart-define-from-file=config/firebase.production.json` (dibuat lokal dari contoh, diabaikan Git) | Satu-satunya sumber; plugin `google-services` dihapus karena menggagalkan build tanpa `google-services.json` dan menjadi sumber kedua |
| Signing | `android/key.properties` + keystore di luar Git | Tanpa itu rilis berhenti; tidak ada fallback debug |

Fingerprint yang harus didaftarkan terpisah ke Firebase (login Google, Play Integrity): (1) kunci debug tiap laptop, (2) **upload key** milik pemilik rilis, (3) **Play App Signing** dari Play Console setelah aplikasi dibuat. Ketiganya berbeda dan tidak boleh tertukar.

Inventaris historis izin manifest pada B2-21 (bukan daftar lengkap versi kini; notifikasi lokal dapat meminta izin runtime): `INTERNET` dan `ACCESS_NETWORK_STATE` (Firebase Auth/Firestore), `WAKE_LOCK` (reCAPTCHA/App Check), `USE_BIOMETRIC` dan `USE_FINGERPRINT` (dependensi transitif `androidx.biometric`; aplikasi tidak memakai biometrik), `c2dm.RECEIVE` dan `READ_GSERVICES` (`firebase-iid`/cloud-messaging yang dibawa SDK Cloud Functions; aplikasi tidak mengirim push). Izin SDK tidak dicabut tanpa uji perangkat; keputusan menghapusnya (`tools:node="remove"`) dan isi formulir Data safety menunggu pemilik produk.

Verifikasi 16 KB pada APK debug: `zipalign -c -P 16 4` lulus, segmen LOAD library arm64/x86_64 ber-align 2^14–2^16. AAB rilis perlu dicek ulang pada kandidat rilis (`bundletool dump config` → `PAGE_ALIGNMENT_16K`).

Konfigurasi client tidak memerlukan service-account/private key. Password dikelola Firebase Auth dan tidak disimpan pada dokumen Firestore. Jangan memasukkan token CLI atau private credential ke repository.

Rules lokal tidak otomatis berlaku di cloud. Setelah pengguna benar-benar memilih project tujuan, deploy rules dilakukan dari `backend/` menggunakan `npx.cmd firebase deploy --only firestore:rules --project ID_PROJECT_YANG_DIPILIH`. Ganti placeholder dengan ID yang telah diperiksa; perintah ini **belum dijalankan** pada pekerjaan ini. Rujukan: [deploy Firebase Security Rules](https://firebase.google.com/docs/rules/manage-deploy).

## Permintaan hapus akun (Cloud Functions, B10)

Layanan tepercaya berada di `backend/functions/`: Node 22, `firebase-functions` v2, region `us-central1` sampai region R00 diputuskan. Layanan ini **hanya diuji di Firebase Emulator**. Deploy membutuhkan paket Blaze serta keputusan target dan region, jadi belum dilakukan.

| Callable | Perilaku |
| --- | --- |
| `getAccountDeletionStatus` | Status milik pemanggil: `none` / `requested` / `processing` / `completed` / `failed` / `cancelled` |
| `requestAccountDeletion({requestId})` | Wajib login dengan `auth_time` ≤ 5 menit dan akun Auth aktif. Membuat `requested` sekali saja; permintaan ulang mengembalikan status yang ada (idempoten, berbasis transaction). |
| `cancelAccountDeletion()` | Hanya `requested` dari `none`/`cancelled` (belum cleanup). Retry dari `failed` tidak dapat dibatalkan. Tanpa permintaan, status tidak berubah. |

UID selalu diambil dari token Auth. Field `uid` di payload diabaikan. Status disimpan di `accountLifecycle/{uid}`, koleksi khusus Admin SDK: rules client default-deny sehingga aplikasi tidak bisa membaca atau mengubahnya. Kontrak lanjutan (pembekuan write C09, worker pembersihan B11, revokasi dan retensi B12, UI B13) memakai status `requested`/`processing`/`failed`/`completed` sebagai sinyal beku. Client Dart ada di `frontend/lib/services/account_deletion_service.dart`.

Emulator Functions berjalan di port `5001` dan ikut menyala lewat `npm.cmd run emulators`. Script itu juga memasang dependensi `functions/` lebih dulu. Untuk perangkat fisik, port 5001 juga harus dapat dijangkau, sama seperti 9099 dan 8080.

### Kontrak R-DELETE (B2-07, masukan C09)

Sumber kode: `backend/functions/src/deletion.js` (produsen), `frontend/lib/services/account_deletion_service.dart` (konsumen). Rules C09 menegakkan pembekuan.

| Status | Arti | Write normal pengguna | Dapat dibatalkan |
| --- | --- | --- | --- |
| `none` (dokumen tidak ada) | Tidak ada permintaan | Dibuka | — |
| `requested` | Diterima, menunggu worker (B11) | **Beku** | Hanya permintaan dari `none`/`cancelled`, bukan retry dari `failed` |
| `processing` | Worker menghapus data | **Beku** | Tidak |
| `failed` | Worker gagal; data mungkin sudah terhapus sebagian | **Beku** | Tidak (ulang dengan `requestId` baru → `requested`) |
| `completed` | Selesai | **Beku** (tombstone) | Tidak |
| `cancelled` | Dibatalkan sebelum ada data yang dihapus | Dibuka | — |

- **Transisi sah:** `none|cancelled|failed → requested` (callable), `requested → cancelled` hanya bila `previousState` adalah `none`/`cancelled` (belum cleanup). Retry dari `failed` tetap `requested` dan tidak dapat dibatalkan. Worker B11: `requested → processing → completed|failed` melalui Admin SDK, transaction + `version`. Pertahankan `previousState` saat retry idempoten; perubahan checkpoint tanpa transisi status tidak boleh menulis ulang asal transisi.
- **Dokumen:** `accountLifecycle/{uid}`, berisi `state`, `requestId`, `requestedAtMs`, `updatedAtMs`, `version`, `previousState`, dan opsional `cancelledAtMs`. Tanpa email/PII. Hanya Admin SDK yang boleh membaca dan menulis; client tidak punya akses baca maupun tulis.
- **Pembekuan C09:** hanya dokumen lifecycle yang tidak ada atau `state: cancelled` yang mengizinkan write normal. `requested`/`processing`/`failed`/`completed`, state tak dikenal, atau field state tidak valid menolak write; `state: none` bukan pengganti menghilangkan dokumen. Akses baca milik pemilik tetap mengikuti UID, lifecycle sendiri tetap admin-only, dan delete parent profil tetap ditolak. Tes C09 membuktikan pending write dan replay token lama setelah Auth dihapus tidak membuat ulang data ketika tombstone `completed` dipertahankan; B2-12 melengkapi finalisasi/retensi worker nyata.
- **Otorisasi:** UID hanya dari token, `auth_time` ≤ 300 detik untuk permintaan, akun Auth aktif. `requestId` = kunci idempotensi (permintaan ulang tidak membuat job kedua). Error memakai `HttpsError` dengan `details.reason`: `unauthenticated`, `requires-recent-login`, `invalid-request-id`, `account-disabled`, `account-not-found`, `deletion-not-cancellable`. Dokumen lifecycle dengan state tidak valid (termasuk `none` tersimpan) ditolak semua callable dengan `failed-precondition` / `invalid-lifecycle`; klien tidak boleh me-resetnya lewat request/cancel.
- **Status setelah Auth dihapus:** sesi tidak dapat diperbarui seperti akun aktif; jangan mengasumsikan semua token lama langsung hilang. Status tetap memerlukan token pemilik yang diterima layanan, tanpa pencarian publik berbasis UID. Bukti minimum bagi pengguna adalah `requestId` saat permintaan diterima. Jalur status setelah sesi tidak dapat dipakai lagi (bila diperlukan) dirancang di B2-16 dengan verifikasi identitas, bukan membuka `accountLifecycle`. Tombstone tetap melindungi write dari token lama.
- **Retensi tombstone:** dokumen `completed` dipertahankan sebagai pengaman anti-rekreasi. **Durasinya belum diputuskan (OPEN, pemilik data/C12)**: `TOMBSTONE_RETENTION` di `deletion.js` mencatat status OPEN tanpa durasi, dan tidak ada purge/TTL otomatis (bukan TTL tebakan). Isi tombstone minimum (whitelist): `state`, `previousState`, `requestId`, `requestedAtMs`, `completedAtMs`, `updatedAtMs`, `version` — tanpa email/nama. Record `accountDeletionJobs/{uid}` (kode error dan waktu, tanpa data pribadi) ikut tertahan sampai keputusan yang sama.
- **Job worker (B2-08):** `accountDeletionJobs/{uid}` (admin-only, default-deny client) menyimpan tahap (`transactions → profile → auth → done`), cursor, lease berversi (2 menit), percobaan (maks 5, backoff 30 detik s.d. 30 menit), dan batas 24 jam. Klaim memindahkan `requested → processing` dalam satu transaction. Bila percobaan habis, job dan lifecycle menjadi `failed` (tetap beku, `recoveryOwner: operations`). Pemicu otomatis baru dipasang di B2-13. Kode: `backend/functions/src/deletion-job.js` dan `deletion-job-store.js`.
- **Tahap transaksi (B2-09):** `cleanTransactions` menghapus `users/{uid}/transactions` beserta subkoleksi bersarangnya per halaman (default 200, maks 500), checkpoint cursor setelah setiap halaman, dan berhenti (lease dilepas tanpa menambah percobaan) setelah 25 halaman atau 60 detik. Tahap baru maju ke `profile` setelah halaman kosong, sapuan akhir (termasuk dokumen bersarang yang induknya sudah tidak ada) dan pemeriksaan ulang kosong. Crash sebelum checkpoint aman diulang (idempoten); lease basi berhenti tanpa mencatat kegagalan. Kode: `backend/functions/src/deletion-transactions.js`.
- **Tahap profil dan inventory (B2-10):** `cleanProfile` menghapus dokumen `users/{uid}` (bukan recursive delete) hanya bila tidak ada subkoleksi berisi data di bawahnya, lalu memverifikasi ulang dokumen dan subkoleksi sebelum maju ke `auth`; dokumen yang sudah hilang aman diulang. Inventory server (`SERVER_INVENTORY`): `users/{uid}/transactions` (B2-09), `users/{uid}` (B2-10), user Firebase Auth (B2-11). Subkoleksi di luar inventory menghentikan tahap dengan `unknown-subcollection:<nama>` (tidak dihapus diam-diam) sampai pemilik data menambahkannya ke kontrak. Di luar server dan tidak diklaim ikut terhapus: foto profil (lokal di perangkat), file CSV yang sudah dibagikan ke penerima, dan cache perangkat lain (R-SESSION C08). `accountLifecycle/{uid}` (tombstone) dan job dipertahankan. Kode: `backend/functions/src/deletion-profile.js`, helper bersama `deletion-stage.js`.
- **Tahap Auth dan revokasi (B2-11):** `cleanAuth` menjalankan revokasi provider → `revokeRefreshTokens` → checkpoint `revoked` → `deleteUser` → verifikasi user hilang → tahap `done`. `auth/user-not-found` di setiap langkah dianggap sudah terhapus (aman diulang, termasuk crash setelah delete sebelum checkpoint); tidak ada langkah yang membuat user baru. Kebijakan provider (`PROVIDER_REVOCATION`): `password` hilang bersama user Auth; `google.com` tidak punya token di server, jadi pemutusan grant Google dilakukan client setelah permintaan diterima (B2-14, `GoogleSignIn.disconnect`, Android) dan tidak diklaim server. Provider lain (mis. `apple.com`, PENDING_SCOPE) wajib punya adapter server; tanpa adapter tahap gagal dengan `provider-revoke-unavailable:<id>` dan user tidak dihapus. Revoke refresh token tidak membuat ID token lama langsung tidak berlaku (hingga ±1 jam), jadi freeze lifecycle C09 tetap menjadi pengaman. Tahap ini tidak menandai lifecycle `completed` (B2-12). Job hanya menyimpan kode error, bukan email/token. Kode: `backend/functions/src/deletion-auth.js`.
- **Completion (B2-12):** `completeDeletion` (via `completeJob`) hanya berjalan bila job sudah di tahap `done` dan lifecycle `processing` dengan `requestId` sama; dalam satu transaction lifecycle menjadi tombstone `completed` dan job ditutup (`status: done`). Dipanggil sebelum semua tahap selesai → `stage-not-reached` tanpa menambah percobaan; diulang → `already-completed` tanpa mengubah tombstone. Setelah `completed`: write client (termasuk pending write offline dan token lama setelah user Auth dihapus) ditolak rules C09; callable `requestAccountDeletion` menolak (`account-not-found`), `cancelAccountDeletion` menolak (`deletion-not-cancellable`), dan status hanya untuk UID token sendiri. Data yang sudah terhapus tidak dapat dipulihkan dari aplikasi; backup/salinan luar (CSV yang dibagikan, cache perangkat) tidak diklaim hilang seketika. Kode: `backend/functions/src/deletion-complete.js`.
- **Pipeline worker (B2-13):** scheduled function `sweepAccountDeletions` (tiap 10 menit, 1 instance, timeout 540 detik, tanpa retry otomatis) memanggil `sweepDeletionJobs`: kandidat = lifecycle `requested`, job `pending` yang backoff/yield-nya habis, dan job `leased` yang lease-nya kedaluwarsa; maks 25 akun atau 6 menit per sweep. Tiap akun: klaim → transaksi → profil → Auth → completed dengan satu lease; berhenti pada yield/failure/lease-lost dengan checkpoint dan freeze tetap, lalu dilanjutkan sweep berikutnya. Job yang lewat deadline 24 jam ditutup `failed` (job + lifecycle, `recoveryOwner: operations`). Dipilih scheduler, bukan trigger Firestore langsung: permintaan `requested` masih dapat dibatalkan sampai sweep berikutnya mengklaimnya (maks ±10 menit, bukan janji jendela tetap), dan tidak ada self-write trigger atau loop tidur. Query satu field (tanpa index komposit). Tidak ada endpoint reset/force-complete. Deploy butuh Blaze + Cloud Scheduler dan tidak dilakukan otomatis; Functions Emulator mengabaikan scheduler tanpa PubSub Emulator, jadi tes E2E memanggil `sweepAccountDeletions.run()` dan handler yang sama. Kode: `backend/functions/src/deletion-pipeline.js`, `index.js`.
- **UI konfirmasi (B2-14):** route `/account-deletion` (`frontend/lib/screens/account_deletion_page.dart`), dibuka dari Keamanan Akun → Hapus akun; pintu dari Profil dipasang A1-19. Halaman menampilkan cakupan (yang dihapus, yang tidak ikut terhapus, catatan minimum yang ditahan), ekspor CSV opsional, centang persetujuan, lalu verifikasi ulang provider yang tepat (password atau Google, akun OAuth tidak diminta password). Batal/verifikasi kedaluwarsa tidak mengirim; tap ganda = satu permintaan; ID idempotensi dipakai ulang saat kirim ulang setelah error/offline dan diganti setelah `failed`/`cancelled`. Hasil `requested` ditampilkan sebagai "diterima — belum selesai" (bukan sukses), bisa dibatalkan selama `requested`; tidak ada signOut sebagai pengganti hapus. Hasil untuk UID lama tidak ditampilkan bila sesi berganti. Untuk akun Google, grant dicabut setelah permintaan diterima; kegagalan pencabutan dilaporkan dengan petunjuk manual.
- **Status lintas restart (B2-15):** `DeletionStatusController` (`frontend/lib/core/deletion_status_controller.dart`, dibuat `SessionGate`) memuat status server setiap sesi/UID dimulai, saat aplikasi kembali aktif, setelah sinyal halaman hapus akun, dan berkala (30 detik selama requested/processing; retry bertahap s.d. 5 menit saat error). Data sesi dihentikan lewat hook C08 `suspendSessionData` hanya setelah server menjawab status beku, dan dibuka lagi (`resumeSessionData`) hanya setelah server menjawab `none`/`cancelled`; error/poll gagal mempertahankan status terakhir. Status beku terakhir yang dikonfirmasi server disimpan lokal per UID (`simanja_deletion_status.json` di direktori dukungan aplikasi: state, requestId, waktu) sehingga restart offline tetap terkunci. Selama beku, beranda diganti `DeletionLockPage` (batal bila requested, kirim ulang bila failed, perbarui, keluar); `completed` menampilkan tanda terima lalu "Selesai & keluar" menghapus catatan lokal dan signOut tanpa login ulang. Status terikat UID; jawaban untuk UID lama dibuang. Batas C08: suspend mengosongkan data RAM dan me-retire lease ekspor, bukan secure erase cache Firestore perangkat.
- **Sesi tidak berlaku (B2-18):** `SessionController.validateSession` memuat ulang user Auth saat aplikasi kembali aktif (dibatasi 30 detik) dan saat callable status menolak token (`unauthenticated`). Hanya kode server `user-disabled`, `user-not-found`, `user-token-expired`/`invalid-user-token` yang mengakhiri sesi: akses data ditutup (`clearSession`), keluar lokal dari SDK, lalu halaman masuk menampilkan alasannya (`SessionEndReason`). Error jaringan tidak mengakhiri sesi dan tidak disebut dicabut (`offlineUncertain`). Sesi yang hilang dari SDK tanpa logout aplikasi diberi alasan umum "Sesi berakhir"; logout dari aplikasi tanpa pemberitahuan. Hasil pemeriksaan untuk UID lama dibuang (ABA). Batas: tidak membatalkan RPC yang sedang berjalan, tidak menghapus cache disk, dan bukan logout global perangkat lain; token yang dicabut tetap dapat dipakai sampai ditolak server (maks ±1 jam masa ID token).
- **Jalur web (B2-16):** halaman Hosting `backend/hosting/account-deletion/` (lokal: Hosting Emulator port 5002, `/account-deletion/`). Alur terautentikasi: pemilik akun masuk dengan Firebase Auth yang sama (email/password atau Google), lalu halaman memanggil callable yang sama (`getAccountDeletionStatus`, `requestAccountDeletion`, `cancelAccountDeletion`); UID tidak pernah dikirim, status hanya untuk akun yang masuk. Kredensial salah dan akun tidak ada memberi pesan yang sama. Password dikosongkan setelah dikirim, tidak pernah masuk URL/storage/log; form `method=post`, DOM diisi lewat `textContent`. Cakupan, data yang ditahan, dan retensi (OPEN, C12) ditulis sama dengan aplikasi. Kontak dukungan dibaca dari `support.json` dan hanya tampil bila diisi — belum ada alamat resmi (BLOCKED, pemilik produk). Header `X-Frame-Options`/`Referrer-Policy`/`nosniff`/`no-store` dikonfigurasi di `firebase.json` tetapi tidak diterapkan Hosting Emulator; dibuktikan pada URL hosted di B2-17. Belum di-deploy. Logika: `deletion-web.js` (diuji di Node), glue browser: `main.js` (Firebase JS SDK 12.19.0 dari gstatic).
- **Keamanan web (B2-17):** CSP ketat di header Hosting (`frame-ancestors 'none'`, tanpa `unsafe-inline`/`unsafe-eval`, tanpa localhost) plus meta CSP di halaman (berlaku juga di Hosting Emulator; menambah koneksi emulator 127.0.0.1). Uji negatif HTTP mentah ke callable: tanpa token/token palsu → `UNAUTHENTICATED`; permintaan lintas situs tanpa header Authorization (cookie tidak dipakai callable) tidak membawa identitas, jadi CSRF tidak berlaku; token basi (`auth_time` > 5 menit) → `requires-recent-login`; metode/JSON/payload invalid → 4xx dan `invalid-request-id` tanpa stack; replay (requestId sama/berbeda, paralel) tidak membuat proses kedua dan `uid` payload diabaikan. Penyalahgunaan login dibatasi throttling Firebase Auth; App Check: lihat bagian App Check per lingkungan. **URL hosted belum ada:** deploy butuh izin pemilik project, `--project simanja-staging`, dan Blaze untuk Functions (VALIDATION_BLOCKED; inventaris staging B2-20).
- **Region/target:** `us-central1` sementara sampai region R00 diputuskan; client dan server memakai konstanta yang sama. Hanya diuji di emulator; deploy membutuhkan Blaze dan target project.

## Schema dan perilaku penyimpanan

| Lokasi | Field |
| --- | --- |
| `users/{uid}` | `name`, `phone`, `address`, `city`, `job` berupa string; `monthlyIncome` integer nonnegatif; `darkMode`, `notifEnabled` boolean; `createdAt`, `updatedAt` server Timestamp |
| `users/{uid}/transactions/{id}` | `category`, `description` string; `amount` integer positif; `isIncome` boolean; `date` Timestamp; `createdAt`, `updatedAt` server Timestamp |

Nominal maksimal `9007199254740991` rupiah agar konversi ke model `double` tetap tepat. ID transaksi berasal dari document ID acak Firestore; create memeriksa benturan dan edit mempertahankan ID serta `createdAt`. Tanggal disimpan sebagai instant tengah malam kalender lokal; tampilan tanggal dapat berbeda bila zona waktu perangkat berubah.

Profil dibuat idempoten ketika dokumen belum ada. Penyimpanan berikutnya hanya mengirim field yang berubah. Email identitas berasal dari Auth dan read-only pada Profil. Rules membatasi akses sesuai UID, memvalidasi schema/tipe/batas, dan menolak path lain. Penghapusan akun memakai alur terpisah dengan status server dan worker (lihat bagian Permintaan hapus akun); bukan delete profil langsung dari client.

Satu stream transaksi aktif mengisi Dasbor, Transaksi, Data, dan Analitik. Logout/pergantian UID membatalkan stream, membersihkan data, dan mengabaikan callback sesi lama. Tidak ada fallback transaksi dummy saat error. UI membedakan loading, kosong, cache, write tertunda, dan error/retry; sukses mutasi menunggu konfirmasi repository. Bootstrap profil dan create transaksi melalui transaction membutuhkan koneksi server. Cache mengikuti SDK/platform; belum ada antrean offline khusus. Profil dimuat saat membuka sesi/retry, belum realtime antarperangkat.

Foto masih lokal pada sesi/perangkat dan dikosongkan saat logout/pergantian akun; belum Firebase Storage. Pencatatan aset/rekening belum tersedia; tab Aset diganti tab Asisten AI dan kode `AssetPage`/`AssetCalculator` dipertahankan untuk pengembangan berikutnya. Analitik serta CSV dihitung di perangkat; ringkasan notifikasi bukan push notification. Backlog berikutnya: aset/rekening cloud dan mutasi saldo, anggaran/target tabungan, Storage, serta FCM. Cloud Functions dan alur hapus akun sudah ada dalam kode; deployment dan verifikasi cloud menyeluruh tetap pekerjaan terpisah.

## Verifikasi dan handoff

Jalankan tes backend saat emulator pengembangan sudah dihentikan agar port tidak bertabrakan:

```powershell
# Dari backend/: menyalakan Auth/Firestore Emulator, menjalankan tes, lalu menghentikannya.
npm.cmd test
```

Tes memakai project demo dan endpoint lokal. Pengujian rules menggunakan client pemilik, akun lain, serta tanpa sesi; integrasi Auth memeriksa login ulang, reset password hingga kredensial baru, persistensi, dan listener antarclient.

Catatan historis 19 November 2026 (tidak dijalankan ulang dalam pembaruan README):

| Pemeriksaan | Hasil |
| --- | --- |
| `flutter analyze --no-pub` dari `frontend/` | Bersih |
| `flutter test --no-pub` dari `frontend/` | Seluruh 167 tes lulus |
| `npm.cmd test` dari `backend/` | Seluruh 66 tes emulator lulus |
| APK debug Android | Berhasil dibangun dengan opsi Kotlin sementara di bawah |
| Runtime pada perangkat fisik/iOS dan project cloud asli | Belum diuji; tidak ada deploy cloud |

Uji widget gabungan memakai repository/Auth pengujian untuk menjalankan login → tambah/edit transaksi → tabel/grafik → simpan profil → logout → akun B kosong → login ulang A → hapus. Uji emulator terpisah membuktikan perilaku Auth/Firestore nyata. Dua tes aset lama disesuaikan dengan dataset saat ini (enam kategori, total Rp 87.000.000) dan navigasi chip yang dapat digeser, tanpa mengubah fitur aset.

Pada verifikasi C8, build awal gagal pada cache incremental Kotlin Windows dan berhasil dengan opsi sementara. Perbaikan tanggal 20 November 2026 menyimpan `kotlin.incremental=false` dan `kotlin.compiler.execution.strategy=in-process` pada `frontend/android/gradle.properties`, sehingga build standar berikut sudah berhasil tanpa flag tambahan:

```powershell
# Dari frontend/.
flutter build apk --debug --no-pub
```

APK ada di `frontend/build/app/outputs/apk/debug/app-debug.apk` dan tidak ikut Git. Pada pemeriksaan 20 November 2026, startup dari proses baru juga berhasil menampilkan halaman awal di Android Emulator Pixel 7a. Pada pemeriksaan tersebut perangkat fisik/iOS belum diverifikasi; catatan staging berikutnya mencakup login Google di Android fisik, bukan seluruh alur.

### Pemeriksaan integrasi akhir (A8, 26 November 2026)

| Pemeriksaan | Hasil |
| --- | --- |
| `flutter analyze --no-pub` dari `frontend/` | Bersih |
| `flutter test --no-pub` dari `frontend/` | Seluruh 187 tes lulus, termasuk `test/layout_audit_test.dart` (enam tab pada 320/360/412/landscape × teks 1,0/1,5 × terang/gelap, rotasi, periode Dasbor) |
| `npm.cmd test` dari `backend/` | Seluruh 66 tes emulator lulus |
| `flutter build apk --debug --no-pub` dari `frontend/` | Berhasil (`build/app/outputs/flutter-apk/app-debug.apk`) |
| Uji manual alur lengkap (daftar/login → CRUD → Data/Dasbor/Analitik → profil → buka ulang → logout → akun kedua) | **Belum dijalankan pada A8.** Akan diuji manual di HP Android oleh tim; alur yang sama sudah tercakup tes widget dan tes emulator di atas |
| iOS, project Firebase asli | Belum diuji |

A8 memperbaiki overflow pada layar sempit/teks besar (Dasbor, Aset, Transaksi, Profil), state tab yang hilang saat rotasi, filter periode Dasbor yang tertinggal setelah CRUD, dan avatar Dasbor tanpa fallback saat file foto lokal hilang.

Untuk presentasi, gunakan [fitur dan batas demo](#fitur-dan-batas-demo) di awal README. Catatan pengujian di atas dipertahankan sebagai riwayat; ulangi verifikasi pada kandidat rilis sebelum membuat klaim terbaru.

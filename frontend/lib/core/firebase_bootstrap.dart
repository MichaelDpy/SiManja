import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';

import 'firebase_environment.dart';
import 'app_check_policy.dart';
import 'firebase_app_check_setup.dart';
import 'app_diagnostics.dart';
import 'firestore_cache_policy.dart';
import 'session_artifacts.dart';

/// Satu-satunya titik inisialisasi Firebase (app default).
///
/// Lingkungan dipilih melalui `SIMANJA_ENV` dan divalidasi oleh
/// [FirebaseEnvironmentConfig] sebelum `Firebase.initializeApp` dipanggil.
/// Konfigurasi tidak valid melempar [FirebaseConfigException]; tidak ada
/// fallback ke emulator atau data dummy.
abstract final class FirebaseBootstrap {
  static FirebaseApp? _app;
  static FirebaseEnvironmentConfig? _config;
  static const _emulatorAppName = 'simanja-emulator';
  static bool _emulatorsConnected = false;
  static final _appCheck = AppCheckInitializer();

  static FirebaseApp get app => _app ?? Firebase.app();
  static FirebaseAuth get auth => FirebaseAuth.instanceFor(app: app);
  static FirebaseFirestore get firestore =>
      FirebaseFirestore.instanceFor(app: app);

  /// Region harus sama dengan backend/functions/src/index.js (REGION).
  static const functionsRegion = 'us-central1';
  static FirebaseFunctions get functions =>
      FirebaseFunctions.instanceFor(app: app, region: functionsRegion);

  /// Konfigurasi aktif; null sebelum inisialisasi berhasil divalidasi.
  static FirebaseEnvironmentConfig? get config => _config;

  /// Lingkungan build ini memakai emulator. Konfigurasi tidak valid → false,
  /// sehingga UI tidak menjanjikan perilaku emulator.
  static bool get useEmulators {
    try {
      return (_config ??= FirebaseEnvironmentConfig.fromEnvironment())
          .usesEmulators;
    } on FirebaseConfigException {
      return false;
    }
  }

  static String? get projectId => _config?.projectId;

  static Future<void> initialize() async {
    try {
      await _initialize();
    } catch (error, stack) {
      AppDiagnostics.instance.recordError(
        error,
        operation: DiagnosticOperation.bootstrap,
      );
      // Hanya debug: pesan/stack mentah tidak boleh bocor di rilis.
      if (kDebugMode) debugPrint('Bootstrap gagal: $error\n$stack');
      rethrow;
    }
  }

  /// Opsi placeholder untuk app [DEFAULT] saat memakai emulator demo.
  /// Nilainya sengaja bukan kredensial nyata: app ini tidak pernah dipakai
  /// untuk trafik, hanya supaya plugin punya [DEFAULT] yang bisa dibaca.
  static FirebaseOptions _demoDefaultOptions(
    FirebaseEnvironmentConfig config,
  ) => FirebaseOptions(
    apiKey: 'demo-api-key',
    appId: '1:000000000000:android:0000000000000000',
    messagingSenderId: '000000000000',
    projectId: config.projectId,
  );

  /// Menelan `duplicate-app`; error lain dilempar ulang.
  @visibleForTesting
  static Future<void> ensureDemoDefaultApp(Future<void> Function() init) async {
    try {
      await init();
    } on FirebaseException catch (error) {
      if (error.code != 'duplicate-app') rethrow;
    }
  }

  static Future<void> _initialize() async {
    // Validasi selalu lebih dulu: konfigurasi salah tidak boleh membuat app.
    final config = _config ?? FirebaseEnvironmentConfig.fromEnvironment();
    final appCheckPolicy = AppCheckPolicy.resolve(
      environment: config.environment,
      platform: FirebaseEnvironmentConfig.currentPlatform(),
      releaseBuild: kReleaseMode,
      platformSupported:
          kIsWeb ||
          {
            TargetPlatform.android,
            TargetPlatform.iOS,
            TargetPlatform.macOS,
          }.contains(defaultTargetPlatform),
      debugProvider: const String.fromEnvironment(
        'SIMANJA_APP_CHECK_DEBUG',
        defaultValue: 'false',
      ),
      webSiteKey: const String.fromEnvironment(
        'SIMANJA_APP_CHECK_WEB_SITE_KEY',
      ),
    );
    _config = config;

    if (_app == null) {
      final existing = Firebase.apps
          .where((item) => item.name == defaultFirebaseAppName)
          .firstOrNull;
      if (config.usesEmulators) {
        // Di Android, FirebaseInitProvider sudah membuat [DEFAULT] dari
        // google-services.json (project cloud) sebelum kode Dart jalan, dan
        // app itu tidak selalu terdaftar di `Firebase.apps` saat ini dipanggil.
        // Membuat [DEFAULT] sendiri karena itu gagal `core/duplicate-app`.
        // Emulator selalu memakai app bernama sendiri: bebas bentrok dan
        // dijamin tidak menyentuh project cloud.
        _app = Firebase.apps
            .where((item) => item.name == _emulatorAppName)
            .firstOrNull;
        _app ??= await Firebase.initializeApp(
          name: _emulatorAppName,
          demoProjectId: config.projectId,
        );
        // Plugin Firestore/Functions menyentuh app [DEFAULT] saat membuat
        // platform instance, sekalipun dipakai lewat `instanceFor`. Tanpa
        // google-services.json yang valid, [DEFAULT] tidak pernah ada dan
        // plugin melempar `core/no-app`. Siapkan [DEFAULT] demo sebagai
        // cadangan; seluruh trafik tetap lewat app emulator di atas.
        await ensureDemoDefaultApp(
          () => Firebase.initializeApp(options: _demoDefaultOptions(config)),
        );
      } else if (existing != null &&
          existing.options.projectId != config.projectId) {
        throw StateError('App Firebase default memakai project berbeda.');
      } else if (existing != null) {
        _app = existing;
      } else {
        _app = await Firebase.initializeApp(
          options: FirebaseOptions(
            apiKey: config.apiKey,
            appId: config.appId,
            messagingSenderId: config.messagingSenderId,
            projectId: config.projectId,
            authDomain: config.authDomain.isEmpty ? null : config.authDomain,
            iosBundleId: config.iosBundleId.isEmpty ? null : config.iosBundleId,
          ),
        );
      }
    }

    // Must finish after Firebase init and before accessing service instances.
    await _appCheck.initialize(
      appCheckPolicy,
      activate: (policy) => activateFirebaseAppCheck(app, policy),
    );

    FirestoreCachePolicy.configure(firestore);
    try {
      await SessionExportStore.instance.prepare();
    } catch (error) {
      AppDiagnostics.instance.recordError(
        error,
        operation: DiagnosticOperation.exportPreparation,
      );
      // Finance/Auth can start; export retries preparation and fails safely.
    }

    final targets = config.emulatorTargets(
      isAndroidDevice:
          !kIsWeb && defaultTargetPlatform == TargetPlatform.android,
    );
    if (!_emulatorsConnected) {
      if (targets.auth case final host?) {
        await auth.useAuthEmulator(
          host,
          config.authPort,
          automaticHostMapping: false,
        );
      }
      if (targets.firestore case final host?) {
        firestore.useFirestoreEmulator(
          host,
          config.firestorePort,
          automaticHostMapping: false,
        );
      }
      if (targets.functions case final host?) {
        functions.useFunctionsEmulator(
          host,
          config.functionsPort,
          automaticHostMapping: false,
        );
        if (targets.auth == null && kDebugMode) {
          debugPrint(
            'SIMANJA HYBRID: Auth+Firestore cloud, '
            'Functions $host:${config.functionsPort}',
          );
        }
      }
      _emulatorsConnected = true;
    }
  }
}

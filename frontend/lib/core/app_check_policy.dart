import 'dart:async';

import 'firebase_environment.dart';

enum AppCheckMode { localEmulator, debug, attested }

/// Build-time configuration only. Never stores or accepts attestation tokens.
class AppCheckPolicy {
  const AppCheckPolicy._(this.mode, this.platform, this.webSiteKey);
  final AppCheckMode mode;
  final FirebaseAppPlatform platform;
  final String webSiteKey;

  static AppCheckPolicy resolve({
    required FirebaseEnvironment environment,
    required FirebaseAppPlatform platform,
    required bool releaseBuild,
    bool platformSupported = true,
    String debugProvider = 'false',
    String webSiteKey = '',
  }) {
    void invalid(String message) =>
        throw FirebaseConfigException(environment, [message]);
    if (debugProvider != 'true' && debugProvider != 'false') {
      invalid('SIMANJA_APP_CHECK_DEBUG harus true atau false.');
    }
    final debug = debugProvider == 'true';
    if (debug &&
        (releaseBuild || environment == FirebaseEnvironment.production)) {
      invalid('Provider debug App Check hanya untuk staging non-rilis.');
    }
    if (environment.usesEmulators) {
      if (releaseBuild) {
        invalid('App Check lokal tidak boleh dipakai pada rilis.');
      }
      if (debug) {
        invalid('Emulator demo tidak memerlukan provider debug cloud.');
      }
      return AppCheckPolicy._(AppCheckMode.localEmulator, platform, '');
    }
    if (!platformSupported) {
      invalid('App Check cloud hanya disiapkan untuk Android, Apple, dan Web.');
    }
    if (debug && platform == FirebaseAppPlatform.web) {
      invalid('Provider debug build ini hanya mendukung Android dan Apple.');
    }
    final key = webSiteKey.trim();
    if (platform == FirebaseAppPlatform.web &&
        !RegExp(r'^[A-Za-z0-9_-]{20,200}$').hasMatch(key)) {
      invalid('SIMANJA_APP_CHECK_WEB_SITE_KEY diperlukan untuk App Check web.');
    }
    return AppCheckPolicy._(
      debug ? AppCheckMode.debug : AppCheckMode.attested,
      platform,
      platform == FirebaseAppPlatform.web ? key : '',
    );
  }

  bool matches(AppCheckPolicy other) =>
      mode == other.mode &&
      platform == other.platform &&
      webSiteKey == other.webSiteKey;
}

/// One awaited setup, shared by concurrent callers. Failed setup can be retried.
/// Completion means SDK activation, not proof of a valid cloud attestation.
class AppCheckInitializer {
  AppCheckPolicy? _policy;
  Future<void>? _initializing;

  Future<void> initialize(
    AppCheckPolicy policy, {
    required Future<void> Function(AppCheckPolicy) activate,
  }) {
    if (_policy != null && !_policy!.matches(policy)) {
      return Future.error(
        StateError('Konfigurasi App Check berubah. Mulai ulang aplikasi.'),
      );
    }
    if (_initializing != null) return _initializing!;
    _policy = policy;
    final operation = Future<void>.sync(
      () => policy.mode == AppCheckMode.localEmulator ? null : activate(policy),
    );
    return _initializing = operation.then<void>(
      (_) {},
      onError: (Object error, StackTrace stack) {
        _initializing = null;
        _policy = null;
        Error.throwWithStackTrace(error, stack);
      },
    );
  }
}

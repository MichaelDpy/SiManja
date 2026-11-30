import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:simanja/core/app_check_policy.dart';
import 'package:simanja/core/firebase_environment.dart';

void main() {
  AppCheckPolicy policy({
    FirebaseEnvironment environment = FirebaseEnvironment.staging,
    FirebaseAppPlatform platform = FirebaseAppPlatform.android,
    bool release = false,
    String debug = 'false',
    String webKey = '',
  }) => AppCheckPolicy.resolve(
    environment: environment,
    platform: platform,
    releaseBuild: release,
    debugProvider: debug,
    webSiteKey: webKey,
  );

  test('cloud uses attestation; debug is explicit and never valid in production/release', () {
    expect(policy().mode, AppCheckMode.attested);
    expect(policy(debug: 'true').mode, AppCheckMode.debug);
    for (final environment in FirebaseEnvironment.values) {
      expect(
        () => policy(environment: environment, release: true, debug: 'true'),
        throwsA(isA<FirebaseConfigException>()),
      );
    }
    expect(
      () => policy(environment: FirebaseEnvironment.production, debug: 'true'),
      throwsA(isA<FirebaseConfigException>()),
    );
    expect(
      () => policy(debug: 'FALSE'),
      throwsA(isA<FirebaseConfigException>()),
    );
    expect(
      policy(environment: FirebaseEnvironment.production, release: true).mode,
      AppCheckMode.attested,
    );
  });

  test(
    'demo emulator skips cloud attestation and cannot become a release bypass',
    () async {
      final setup = AppCheckInitializer();
      var calls = 0;
      final local = policy(environment: FirebaseEnvironment.dev);
      expect(local.mode, AppCheckMode.localEmulator);
      await setup.initialize(
        local,
        activate: (_) async {
          calls++;
        },
      );
      expect(calls, 0);
      expect(
        () => policy(environment: FirebaseEnvironment.dev, release: true),
        throwsA(isA<FirebaseConfigException>()),
      );
      expect(
        () => policy(environment: FirebaseEnvironment.dev, debug: 'true'),
        throwsA(isA<FirebaseConfigException>()),
      );
    },
  );

  test(
    'cloud web needs a site key and never falls back to disabled protection',
    () {
      for (final key in ['', 'placeholder', 'https://invalid.example/key']) {
        expect(
          () => policy(platform: FirebaseAppPlatform.web, webKey: key),
          throwsA(isA<FirebaseConfigException>()),
        );
      }
      final web = policy(
        platform: FirebaseAppPlatform.web,
        webKey: 'public-site-key-fixture-12345',
      );
      expect(web.webSiteKey, 'public-site-key-fixture-12345');
      expect(
        () => policy(
          platform: FirebaseAppPlatform.web,
          debug: 'true',
          webKey: 'public-site-key-fixture-12345',
        ),
        throwsA(isA<FirebaseConfigException>()),
      );
      expect(policy(webKey: 'ignored-for-native').webSiteKey, isEmpty);
    },
  );

  test(
    'unsupported desktop cloud cannot use a native debug fallback in release',
    () {
      expect(
        () => AppCheckPolicy.resolve(
          environment: FirebaseEnvironment.production,
          platform: FirebaseAppPlatform.web,
          releaseBuild: true,
          platformSupported: false,
          webSiteKey: 'public-site-key-fixture-12345',
        ),
        throwsA(isA<FirebaseConfigException>()),
      );
    },
  );

  test(
    'activation is awaited, shared by concurrent callers and not repeated',
    () async {
      final setup = AppCheckInitializer();
      final gate = Completer<void>();
      var calls = 0;
      var completed = false;
      Future<void> activate(AppCheckPolicy _) {
        calls++;
        return gate.future;
      }

      final first = setup
          .initialize(policy(), activate: activate)
          .then((_) => completed = true);
      final second = setup.initialize(policy(), activate: activate);
      await Future<void>.delayed(Duration.zero);
      expect(calls, 1);
      expect(completed, isFalse);
      gate.complete();
      await Future.wait([first, second]);
      await setup.initialize(policy(), activate: activate);
      expect(calls, 1);
      expect(completed, isTrue);
    },
  );

  test('activation failure fails closed and permits retry; mode cannot change in place', () async {
    final setup = AppCheckInitializer();
    await expectLater(
      setup.initialize(
        policy(),
        activate: (_) => throw StateError('SDK failure'),
      ),
      throwsStateError,
    );
    var calls = 0;
    await setup.initialize(
      policy(),
      activate: (_) async {
        calls++;
      },
    );
    expect(calls, 1);
    await expectLater(
      setup.initialize(
        policy(debug: 'true'),
        activate: (_) async {
          calls++;
        },
      ),
      throwsStateError,
    );
    expect(calls, 1);
  });
}

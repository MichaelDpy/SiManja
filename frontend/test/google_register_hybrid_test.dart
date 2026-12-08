import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:simanja/core/firebase_environment.dart';
import 'package:simanja/screens/auth_form_page.dart';

import 'support/session_auth.dart';

void main() {
  const button = Key('register-google');

  Future<void> pump(
    WidgetTester tester,
    SessionAuth auth, {
    bool register = true,
  }) => tester.pumpWidget(
    MaterialApp(
      home: AuthFormPage(register: register, auth: auth),
      routes: {'/home': (_) => const Scaffold(body: Text('Home tes'))},
    ),
  );

  VoidCallback? onPressed(WidgetTester tester) =>
      tester.widget<OutlinedButton>(find.byKey(button)).onPressed;

  testWidgets('daftar: tombol Google aktif lalu masuk ke home', (tester) async {
    final auth = SessionAuth()..googleSignInAvailable = true;
    await pump(tester, auth);
    expect(find.text('Daftar dengan Google'), findsOneWidget);
    expect(onPressed(tester), isNotNull);
    await tester.ensureVisible(find.byKey(button));
    await tester.tap(find.byKey(button));
    await tester.pumpAndSettle();
    expect(auth.googleCalls, ['signIn']);
    expect(find.text('Home tes'), findsOneWidget);
  });

  testWidgets('daftar: batal memilih akun tanpa pesan error', (tester) async {
    final auth = SessionAuth()
      ..googleSignInAvailable = true
      ..googleEmail = null;
    await pump(tester, auth);
    await tester.ensureVisible(find.byKey(button));
    await tester.tap(find.byKey(button));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('auth-result')), findsNothing);
    expect(onPressed(tester), isNotNull);
  });

  testWidgets('daftar: belum dikonfigurasi tampil nonaktif + alasan', (
    tester,
  ) async {
    await pump(tester, SessionAuth());
    expect(onPressed(tester), isNull);
    expect(
      find.text('Login Google belum dikonfigurasi di aplikasi ini.'),
      findsOneWidget,
    );
  });

  testWidgets('pulihkan password: tanpa tombol Google', (tester) async {
    await pump(tester, SessionAuth(), register: false);
    expect(find.byKey(button), findsNothing);
  });

  group('emulator per layanan', () {
    FirebaseEnvironmentConfig staging({
      String functionsHost = '',
      bool release = false,
    }) => FirebaseEnvironmentConfig.resolve(
      env: 'staging',
      projectId: 'simanja-staging',
      apiKey: 'AIza${'a' * 35}',
      appId: '1:123456789012:android:abcdef',
      messagingSenderId: '123456789012',
      functionsEmulatorHost: functionsHost,
      platform: FirebaseAppPlatform.android,
      releaseBuild: release,
    );

    test('hybrid: hanya Functions ke lokal', () {
      expect(
        staging(functionsHost: '127.0.0.1')
            .emulatorTargets(isAndroidDevice: true),
        (auth: null, firestore: null, functions: '127.0.0.1'),
      );
    });

    test('perilaku lama tetap', () {
      expect(staging().emulatorTargets(isAndroidDevice: true), (
        auth: null,
        firestore: null,
        functions: null,
      ));
      final dev = FirebaseEnvironmentConfig.resolve(
        platform: FirebaseAppPlatform.android,
        releaseBuild: false,
      );
      expect(dev.emulatorTargets(isAndroidDevice: true), (
        auth: '10.0.2.2',
        firestore: '10.0.2.2',
        functions: '10.0.2.2',
      ));
    });

    test('ditolak di rilis, dev, dan host berskema', () {
      final rejected = throwsA(isA<FirebaseConfigException>());
      expect(
        () => staging(functionsHost: '127.0.0.1', release: true),
        rejected,
      );
      expect(() => staging(functionsHost: 'http://127.0.0.1'), rejected);
      expect(
        () => FirebaseEnvironmentConfig.resolve(
          functionsEmulatorHost: '127.0.0.1',
          platform: FirebaseAppPlatform.android,
          releaseBuild: false,
        ),
        rejected,
      );
    });
  });
}

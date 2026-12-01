import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:simanja/core/app_state.dart';
import 'package:simanja/core/deletion_status_controller.dart';
import 'package:simanja/core/session_controller.dart';
import 'package:simanja/main.dart';
import 'package:simanja/screens/login_page.dart';
import 'package:simanja/screens/main_shell.dart';
import 'package:simanja/services/account_deletion_service.dart';
import 'package:simanja/services/auth_service.dart';

import 'support/memory_profiles.dart';
import 'support/memory_transactions.dart';
import 'support/session_auth.dart';

/// B2-18: sesi definitif tidak berlaku (dinonaktifkan/dihapus/token ditolak)
/// menutup akses dengan penjelasan; offline tidak disebut dicabut.
Future<void> tick() => Future<void>.delayed(Duration.zero);

FirebaseAuthException authError(String code) =>
    FirebaseAuthException(code: code);

/// Reload yang bisa ditahan untuk menguji pergantian akun di tengah await.
class HeldReloadAuth extends SessionAuth {
  HeldReloadAuth({super.currentUser});
  Completer<void>? held;

  @override
  Future<SessionUser?> reloadUser() async {
    final gate = held;
    if (gate != null) {
      reloads++;
      await gate.future;
      if (reloadFailure != null) throw reloadFailure!;
      return currentUser;
    }
    return super.reloadUser();
  }
}

class UnauthenticatedGateway implements AccountDeletionGateway {
  @override
  Future<DeletionStatus> status() async => throw const AccountDeletionException(
    'unauthenticated',
    'unauthenticated',
  );
  @override
  Future<DeletionStatus> request(ReauthGrant grant, {String? requestId}) =>
      throw UnimplementedError();
  @override
  Future<DeletionStatus> cancel() => throw UnimplementedError();
}

const userA = SessionUser(
  'A',
  'a@example.test',
  emailVerified: true,
  providerIds: [passwordProviderId],
);
const userB = SessionUser(
  'B',
  'b@example.test',
  emailVerified: true,
  providerIds: [passwordProviderId],
);

void main() {
  group('klasifikasi error', () {
    test('hanya kode server yang membuktikan sesi tidak berlaku', () {
      expect(
        definitiveSessionEnd(authError('user-disabled')),
        SessionEndReason.disabled,
      );
      expect(
        definitiveSessionEnd(authError('user-not-found')),
        SessionEndReason.deleted,
      );
      expect(
        definitiveSessionEnd(authError('user-token-expired')),
        SessionEndReason.expired,
      );
      expect(
        definitiveSessionEnd(authError('invalid-user-token')),
        SessionEndReason.expired,
      );
      for (final code in [
        'network-request-failed',
        'unavailable',
        'too-many-requests',
        'internal-error',
        'requires-recent-login',
      ]) {
        expect(definitiveSessionEnd(authError(code)), isNull, reason: code);
      }
      expect(definitiveSessionEnd(StateError('x')), isNull);
      expect(isOfflineAuthError(authError('network-request-failed')), isTrue);
      expect(isOfflineAuthError(authError('user-disabled')), isFalse);
    });

    test('pesan offline tidak ada; pesan sesi tidak menyebut offline', () {
      for (final reason in SessionEndReason.values) {
        final message = sessionEndMessage(reason);
        expect(message, isNotEmpty);
        expect(message.toLowerCase(), isNot(contains('koneksi')));
      }
      expect(
        sessionEndMessage(SessionEndReason.ended),
        isNot(contains('dicabut')),
      );
    });
  });

  group('SessionController', () {
    late SessionAuth auth;
    late AppState state;
    late SessionController controller;
    late DateTime now;

    Future<void> start(SessionAuth a) async {
      auth = a;
      state = AppState.forTesting();
      now = DateTime(2026, 12, 1, 10);
      controller = SessionController(auth, state: state, now: () => now);
      await tick();
      await tick();
    }

    tearDown(() async {
      controller.dispose();
      await auth.events.close();
      state.dispose();
    });

    for (final entry in {
      'user-disabled': SessionEndReason.disabled,
      'user-not-found': SessionEndReason.deleted,
      'user-token-expired': SessionEndReason.expired,
    }.entries) {
      test('${entry.key} saat validasi → keluar dengan alasan', () async {
        await start(SessionAuth(currentUser: userA));
        expect(controller.user?.uid, 'A');
        expect(state.sessionUid, 'A');

        auth.reloadFailure = authError(entry.key);
        await controller.validateSession();
        await tick();

        expect(auth.signOutCalls, 1);
        expect(controller.user, isNull);
        expect(controller.endReason, entry.value);
        expect(state.sessionUid, isNull);
      });
    }

    test('offline: sesi tetap, tidak ada alasan, tidak keluar', () async {
      await start(SessionAuth(currentUser: userA));
      auth.reloadFailure = authError('network-request-failed');
      await controller.validateSession();
      await tick();

      expect(auth.signOutCalls, 0);
      expect(controller.user?.uid, 'A');
      expect(controller.endReason, isNull);
      expect(controller.offlineUncertain, isTrue);
      expect(state.sessionUid, 'A');

      // Pemeriksaan berikutnya berhasil → ketidakpastian hilang.
      auth.reloadFailure = null;
      auth.serverEmailVerified = true;
      await controller.validateSession(force: true);
      expect(controller.offlineUncertain, isFalse);
      expect(controller.user?.uid, 'A');
    });

    test('error lain (mis. too-many-requests) tidak mengakhiri sesi', () async {
      await start(SessionAuth(currentUser: userA));
      auth.reloadFailure = authError('too-many-requests');
      await controller.validateSession();
      expect(auth.signOutCalls, 0);
      expect(controller.user?.uid, 'A');
      expect(controller.offlineUncertain, isFalse);
    });

    test('validasi dibatasi interval kecuali force', () async {
      await start(SessionAuth(currentUser: userA));
      auth.serverEmailVerified = true;
      await controller.validateSession();
      await controller.validateSession();
      expect(auth.reloads, 1);
      now = now.add(const Duration(seconds: 31));
      await controller.validateSession();
      expect(auth.reloads, 2);
      await controller.validateSession(force: true);
      expect(auth.reloads, 3);
    });

    test('refreshUser: sesi definitif tidak berlaku → null tanpa lempar; '
        'offline tetap dilempar', () async {
      await start(SessionAuth(currentUser: userA));
      auth.reloadFailure = authError('network-request-failed');
      await expectLater(
        controller.refreshUser(),
        throwsA(isA<FirebaseAuthException>()),
      );
      expect(controller.user?.uid, 'A');

      auth.reloadFailure = authError('user-disabled');
      expect(await controller.refreshUser(), isNull);
      await tick();
      expect(controller.endReason, SessionEndReason.disabled);
    });

    test('refresh bersamaan berbagi satu reload', () async {
      final held = HeldReloadAuth(currentUser: userA);
      await start(held);
      held.held = Completer<void>();
      final first = controller.refreshUser();
      final second = controller.validateSession(force: true);
      held.held!.complete();
      await Future.wait([first, second]);
      expect(held.reloads, 1);
      expect(controller.user?.uid, 'A');
    });

    test('logout dari aplikasi tidak memberi alasan', () async {
      await start(SessionAuth(currentUser: userA));
      await controller.signOut();
      await tick();
      expect(controller.user, isNull);
      expect(controller.endReason, isNull);
    });

    test(
      'sesi hilang dari SDK tanpa logout → alasan umum, bukan dicabut',
      () async {
        await start(SessionAuth(currentUser: userA));
        auth.emit(null);
        await tick();
        expect(controller.user, isNull);
        expect(controller.endReason, SessionEndReason.ended);
        expect(state.sessionUid, isNull);

        // Akun lain masuk → alasan lama dibuang.
        auth.emit(userB);
        await tick();
        expect(controller.endReason, isNull);
      },
    );

    test('ABA: akun berganti selama reload → error lama tidak menutup '
        'sesi akun baru', () async {
      final held = HeldReloadAuth(currentUser: userA);
      await start(held);
      held.held = Completer<void>();
      final pending = controller.validateSession();
      await tick();

      held.emit(userB);
      await tick();
      held.reloadFailure = authError('user-disabled');
      held.held!.complete();
      await pending;
      await tick();

      expect(held.signOutCalls, 0);
      expect(controller.user?.uid, 'B');
      expect(controller.endReason, isNull);
      expect(state.sessionUid, 'B');
    });

    test('layanan menolak token → status meminta validasi Auth', () async {
      await start(SessionAuth(currentUser: userA));
      auth.reloadFailure = authError('user-token-expired');
      final deletion = DeletionStatusController(
        session: controller,
        gateway: UnauthenticatedGateway(),
        store: MemoryDeletionLockStore(),
      );
      addTearDown(deletion.dispose);
      await deletion.refresh();
      await tick();
      await tick();

      expect(auth.reloads, greaterThanOrEqualTo(1));
      expect(controller.user, isNull);
      expect(controller.endReason, SessionEndReason.expired);
    });
  });

  group('SimanjaApp', () {
    setUpAll(() async {
      GoogleFonts.config.allowRuntimeFetching = false;
      await initializeDateFormatting('id_ID', null);
    });
    setUp(() {
      AppState.instance.clearSession();
      AppState.instance.useProfileRepository(MemoryProfiles());
      AppState.instance.useTransactionRepository(MemoryTransactions());
    });

    Future<SessionAuth> openHome(WidgetTester tester) async {
      tester.view.physicalSize = const Size(412, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final auth = SessionAuth(currentUser: userA);
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox());
        await auth.events.close();
        AppState.instance.clearSession();
      });
      await tester.pumpWidget(SimanjaApp(initialRoute: '/home', auth: auth));
      await tester.pumpAndSettle();
      expect(find.byType(MainShell), findsOneWidget);
      return auth;
    }

    Future<void> resume(WidgetTester tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
    }

    testWidgets('akun dinonaktifkan saat kembali ke aplikasi → masuk dengan '
        'penjelasan; Back tidak membuka beranda', (tester) async {
      final auth = await openHome(tester);
      auth.reloadFailure = authError('user-disabled');
      await resume(tester);

      expect(find.byType(MainShell), findsNothing);
      expect(find.byType(LoginPage), findsOneWidget);
      expect(find.byKey(const Key('login-session-ended')), findsOneWidget);
      expect(
        find.text(sessionEndMessage(SessionEndReason.disabled)),
        findsOneWidget,
      );
      expect(AppState.instance.sessionUid, isNull);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(MainShell), findsNothing);
    });

    testWidgets('offline saat kembali ke aplikasi → tetap di beranda tanpa '
        'klaim dicabut', (tester) async {
      final auth = await openHome(tester);
      auth.reloadFailure = authError('network-request-failed');
      await resume(tester);

      expect(auth.reloads, 1);
      expect(auth.signOutCalls, 0);
      expect(find.byType(MainShell), findsOneWidget);
      expect(find.byKey(const Key('login-session-ended')), findsNothing);
      expect(find.textContaining('dicabut'), findsNothing);
    });

    testWidgets('logout dari Profil → halaman masuk tanpa pemberitahuan', (
      tester,
    ) async {
      final auth = await openHome(tester);
      await tester.tap(find.byIcon(Icons.person_outline));
      await tester.pumpAndSettle();
      final logout = find.byKey(const Key('profile-logout'));
      await tester.scrollUntilVisible(
        logout,
        200,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.tap(logout);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('confirm-logout')));
      await tester.pumpAndSettle();

      expect(auth.signOutCalls, 1);
      expect(find.byType(LoginPage), findsOneWidget);
      expect(find.byKey(const Key('login-session-ended')), findsNothing);
    });
  });
}

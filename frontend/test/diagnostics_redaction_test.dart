import 'dart:convert';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:simanja/core/app_diagnostics.dart';
import 'package:simanja/core/app_state.dart';
import 'package:simanja/services/auth_service.dart';
import 'package:simanja/services/account_deletion_service.dart';

class FailingAuth extends Fake implements FirebaseAuth {
  FailingAuth(this.error);
  final FirebaseAuthException error;
  @override
  Future<UserCredential> createUserWithEmailAndPassword({
    required String email,
    required String password,
  }) async => throw error;
  @override
  Future<UserCredential> signInWithEmailAndPassword({
    required String email,
    required String password,
  }) async => throw error;
  @override
  Future<void> sendPasswordResetEmail({
    required String email,
    ActionCodeSettings? actionCodeSettings,
  }) async => throw error;
  @override
  Future<void> signOut() async => throw error;
}

class UnusedAuth extends Fake implements AuthGateway {}

void main() {
  const sensitive =
      'user@example.test password=Secret! token=abc uid=private '
      '/users/private/transactions rent prompt=saldo';

  setUp(() {
    AppDiagnostics.instance.enabled = true;
    AppDiagnostics.instance.clear();
  });
  tearDown(() => AppDiagnostics.instance.clear());

  test('real AuthService boundaries preserve SDK failure and capture only safe metadata', () async {
    final error = FirebaseAuthException(
      code: 'configuration-not-found',
      message: sensitive,
    );
    final auth = AuthService(FailingAuth(error));
    for (final operation in [
      () => auth.signUp('user@example.test', 'Secret!'),
      () => auth.signIn('user@example.test', 'Secret!'),
      () => auth.resetPassword('user@example.test'),
      auth.signOut,
    ]) {
      await expectLater(operation(), throwsA(same(error)));
    }
    expect(AppDiagnostics.instance.events.map((e) => e.operation), [
      DiagnosticOperation.signUp,
      DiagnosticOperation.signIn,
      DiagnosticOperation.resetPassword,
      DiagnosticOperation.signOut,
    ]);
    expect(
      jsonEncode(
        AppDiagnostics.instance.events.map((e) => e.toJson()).toList(),
      ),
      isNot(contains('Secret!')),
    );
  });

  test('real deletion service records correlation without changing the domain error', () async {
    final id = 'diag_${'b' * 32}';
    final service = CloudAccountDeletionService((name, data) async {
      throw FirebaseFunctionsException(
        code: 'internal',
        message: sensitive,
        details: {
          'correlationId': id,
          'reason': 'invalid-lifecycle',
          'token': sensitive,
        },
      );
    }, UnusedAuth());
    await expectLater(
      service.status(),
      throwsA(
        isA<AccountDeletionException>()
            .having((e) => e.code, 'code', 'internal')
            .having((e) => e.reason, 'reason', 'invalid-lifecycle'),
      ),
    );
    expect(AppDiagnostics.instance.events.single.serverCorrelationId, id);
    expect(
      AppDiagnostics.instance.events.single.operation,
      DiagnosticOperation.deletionStatus,
    );
  });

  test(
    'projects errors into a fixed schema without retaining sensitive text',
    () {
      final store = AppDiagnostics();
      final errors = <Object>[
        FirebaseAuthException(code: 'email-already-in-use', message: sensitive),
        FirebaseException(
          plugin: 'cloud_firestore',
          code: 'permission-denied',
          message: sensitive,
        ),
        PlatformException(
          code: sensitive,
          message: sensitive,
          details: {'token': sensitive},
        ),
        StateError(sensitive),
        FormatException(sensitive, sensitive),
        FirebaseFunctionsException(
          code: 'internal',
          message: sensitive,
          details: {'uid': sensitive, 'correlationId': sensitive},
        ),
      ];
      for (final error in errors) {
        store.recordError(error, operation: DiagnosticOperation.signUp);
      }
      final payload = jsonEncode(store.events.map((e) => e.toJson()).toList());
      expect(payload, isNot(contains(sensitive)));
      for (final forbidden in [
        'user@example',
        'Secret!',
        'private',
        'rent',
        'saldo',
        'token',
      ]) {
        expect(payload, isNot(contains(forbidden)));
      }
      expect(store.events.map((e) => e.source), [
        DiagnosticSource.auth,
        DiagnosticSource.firestore,
        DiagnosticSource.plugin,
        DiagnosticSource.app,
        DiagnosticSource.app,
        DiagnosticSource.functions,
      ]);
      for (final event in store.events) {
        expect(event.toJson().keys.toSet(), {
          'schema',
          'source',
          'operation',
          'code',
          'correlationId',
          'occurredAt',
          'unhandled',
        });
        expect(event.correlationId, matches(r'^diag_[0-9a-f]{32}$'));
      }
      expect(
        store.events.map((e) => e.correlationId).toSet(),
        hasLength(errors.length),
      );
    },
  );

  test('retains only a correctly shaped server correlation, never callable details', () {
    final store = AppDiagnostics();
    final serverId = 'diag_${'a' * 32}';
    store.recordError(
      FirebaseFunctionsException(
        code: 'internal',
        message: sensitive,
        details: {'correlationId': serverId, 'email': sensitive},
      ),
      operation: DiagnosticOperation.deletionRequest,
    );
    expect(store.events.single.serverCorrelationId, serverId);
    expect(
      jsonEncode(store.events.single.toJson()),
      isNot(contains(sensitive)),
    );
  });

  test('bounds memory, expires events, and disabling purges the buffer', () {
    var now = DateTime.utc(2026, 11, 30);
    final store = AppDiagnostics(
      capacity: 2,
      maxAge: const Duration(minutes: 1),
      clock: () => now,
    );
    for (var i = 0; i < 3; i++) {
      store.recordError(
        StateError(sensitive),
        operation: DiagnosticOperation.signIn,
      );
    }
    expect(store.events, hasLength(2));
    expect(() => store.events.clear(), throwsUnsupportedError);
    now = now.add(const Duration(minutes: 1));
    expect(store.events, isEmpty);
    store.recordError(
      StateError(sensitive),
      operation: DiagnosticOperation.signIn,
    );
    store.enabled = false;
    expect(store.events, isEmpty);
    expect(
      store.recordError(
        StateError(sensitive),
        operation: DiagnosticOperation.signIn,
      ),
      isNull,
    );
  });

  test('diagnostics failure is isolated and session clear discards events', () {
    final broken = AppDiagnostics(clock: () => throw StateError(sensitive));
    expect(
      broken.recordError(
        StateError(sensitive),
        operation: DiagnosticOperation.signIn,
      ),
      isNull,
    );
    AppDiagnostics.instance.recordError(
      StateError(sensitive),
      operation: DiagnosticOperation.signIn,
    );
    AppState.forTesting().clearSession();
    expect(AppDiagnostics.instance.events, isEmpty);
  });

  test(
    'missing Auth configuration gets actionable text without raw SDK data',
    () {
      for (final error in [
        FirebaseAuthException(
          code: 'configuration-not-found',
          message: sensitive,
        ),
        FirebaseAuthException(
          code: 'internal-error',
          message: 'CONFIGURATION_NOT_FOUND $sensitive',
        ),
      ]) {
        expect(
          authErrorMessage(error),
          contains('Authentication dan Email/Password'),
        );
        expect(authErrorMessage(error), isNot(contains(sensitive)));
        expect(diagnosticErrorCode(error), 'configuration-not-found');
      }
      expect(
        authErrorMessage(
          FirebaseAuthException(code: 'internal-error', message: sensitive),
        ),
        'Permintaan akun gagal. Silakan coba lagi.',
      );
    },
  );
}

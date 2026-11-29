import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:simanja/screens/account_deletion_page.dart';
import 'package:simanja/services/account_deletion_service.dart';
import 'package:simanja/services/auth_service.dart';

import 'support/session_auth.dart';

/// Gateway palsu (fake) — bukan bukti callable/provider nyata.
class FakeDeletionGateway implements AccountDeletionGateway {
  DeletionStatus current = const DeletionStatus(DeletionState.none);
  Object? statusFailure;
  Object? requestFailure;
  Completer<void>? pendingRequest;
  final requests = <String?>[];
  final grants = <ReauthGrant>[];
  int cancels = 0;

  @override
  Future<DeletionStatus> status() async {
    if (statusFailure != null) throw statusFailure!;
    return current;
  }

  @override
  Future<DeletionStatus> request(ReauthGrant grant, {String? requestId}) async {
    requests.add(requestId);
    grants.add(grant);
    await pendingRequest?.future;
    if (requestFailure != null) throw requestFailure!;
    return current = DeletionStatus(
      DeletionState.requested,
      requestId: requestId,
      requestedAt: DateTime(2026, 11, 29, 10),
      created: true,
    );
  }

  @override
  Future<DeletionStatus> cancel() async {
    cancels++;
    return current = const DeletionStatus(DeletionState.cancelled);
  }
}

class FakeGoogleRevoker implements GoogleAccessRevoker {
  FakeGoogleRevoker(this.result);
  final GoogleAccessResult result;
  int calls = 0;
  @override
  Future<GoogleAccessResult> revoke() async {
    calls++;
    return result;
  }
}

/// Grant yang sudah kedaluwarsa saat dipakai (umur > 5 menit).
class ExpiredGrantAuth extends SessionAuth {
  ExpiredGrantAuth({super.currentUser});
  @override
  Future<ReauthGrant> reauthenticateWithPassword(
    String password,
    SensitiveOperation operation,
  ) async => ReauthGrant(
    uid: currentUser!.uid,
    operation: operation,
    grantedAt: DateTime.now().subtract(const Duration(minutes: 6)),
  );
}

const passwordUser = SessionUser(
  'A',
  'a@example.com',
  emailVerified: true,
  providerIds: ['password'],
);
const googleUser = SessionUser(
  'G',
  'g@gmail.com',
  emailVerified: true,
  providerIds: [googleProviderId],
);

void main() {
  setUpAll(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    await initializeDateFormatting('id_ID', null);
  });

  Future<void> open(
    WidgetTester tester, {
    required SessionAuth auth,
    required FakeDeletionGateway gateway,
    GoogleAccessRevoker? google,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                key: const Key('open'),
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => AccountDeletionPage(
                      auth: auth,
                      gateway: gateway,
                      googleRevoker:
                          google ??
                          FakeGoogleRevoker(GoogleAccessResult.unavailable),
                    ),
                  ),
                ),
                child: const Text('buka'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('open')));
    await tester.pumpAndSettle();
  }

  Future<void> tapKey(WidgetTester tester, String key) async {
    await tester.ensureVisible(find.byKey(Key(key)));
    await tester.tap(find.byKey(Key(key)));
    await tester.pumpAndSettle();
  }

  Future<void> confirmAndVerify(WidgetTester tester) async {
    await tapKey(tester, 'deletion-understood');
    await tapKey(tester, 'deletion-submit');
    await tester.enterText(
      find.byKey(const Key('reauth-password')),
      'Password123!',
    );
    await tester.tap(find.byKey(const Key('reauth-submit')));
    await tester.pumpAndSettle();
  }

  FilledButton submitButton(WidgetTester tester) =>
      tester.widget<FilledButton>(find.byKey(const Key('deletion-submit')));

  testWidgets(
    'cakupan & retensi tampil; kirim butuh persetujuan; Batal tidak mengirim',
    (tester) async {
      final gateway = FakeDeletionGateway();
      await open(
        tester,
        auth: SessionAuth(currentUser: passwordUser),
        gateway: gateway,
      );

      expect(find.text('Yang akan dihapus'), findsOneWidget);
      expect(find.text('Yang tidak ikut terhapus'), findsOneWidget);
      expect(
        find.textContaining('Foto profil yang tersimpan lokal'),
        findsOneWidget,
      );
      expect(find.textContaining('Opsional: ekspor transaksi'), findsOneWidget);
      expect(submitButton(tester).onPressed, isNull);

      await tapKey(tester, 'deletion-back');
      expect(find.byType(AccountDeletionPage), findsNothing);
      expect(gateway.requests, isEmpty);
    },
  );

  testWidgets('batal verifikasi ulang → permintaan tidak dikirim', (
    tester,
  ) async {
    final gateway = FakeDeletionGateway();
    await open(
      tester,
      auth: SessionAuth(currentUser: passwordUser),
      gateway: gateway,
    );
    await tapKey(tester, 'deletion-understood');
    await tapKey(tester, 'deletion-submit');
    await tester.tap(find.byKey(const Key('reauth-cancel')));
    await tester.pumpAndSettle();

    expect(gateway.requests, isEmpty);
    expect(find.text('Dibatalkan. Permintaan tidak dikirim.'), findsOneWidget);
  });

  testWidgets('verifikasi kedaluwarsa → permintaan tidak dikirim', (
    tester,
  ) async {
    final gateway = FakeDeletionGateway();
    await open(
      tester,
      auth: ExpiredGrantAuth(currentUser: passwordUser),
      gateway: gateway,
    );
    await confirmAndVerify(tester);

    expect(gateway.requests, isEmpty);
    expect(find.textContaining('Verifikasi sudah kedaluwarsa'), findsOneWidget);
  });

  testWidgets(
    'diterima menampilkan status (bukan selesai); tanpa signOut; batal kembali ke form',
    (tester) async {
      final auth = SessionAuth(currentUser: passwordUser);
      final gateway = FakeDeletionGateway();
      await open(tester, auth: auth, gateway: gateway);
      await confirmAndVerify(tester);

      expect(gateway.requests, hasLength(1));
      expect(gateway.requests.single, startsWith('req_'));
      expect(gateway.grants.single.operation, SensitiveOperation.deleteAccount);
      expect(
        find.byKey(const Key('deletion-status-requested')),
        findsOneWidget,
      );
      expect(find.text('Permintaan diterima — belum selesai'), findsOneWidget);
      expect(find.text('Akun telah dihapus'), findsNothing);
      expect(auth.signOutCalls, 0);

      await tapKey(tester, 'deletion-cancel');
      await tester.tap(find.byKey(const Key('deletion-cancel-confirm')));
      await tester.pumpAndSettle();
      expect(gateway.cancels, 1);
      expect(
        find.text('Permintaan dibatalkan. Akun tetap aktif.'),
        findsOneWidget,
      );
      expect(find.byKey(const Key('deletion-submit')), findsOneWidget);
      expect(submitButton(tester).onPressed, isNull); // persetujuan direset
    },
  );

  testWidgets('tap ganda saat mengirim → satu permintaan logis', (
    tester,
  ) async {
    final gateway = FakeDeletionGateway()..pendingRequest = Completer<void>();
    await open(
      tester,
      auth: SessionAuth(currentUser: passwordUser),
      gateway: gateway,
    );
    await confirmAndVerify(tester);

    expect(submitButton(tester).onPressed, isNull); // sibuk
    await tester.tap(
      find.byKey(const Key('deletion-submit')),
      warnIfMissed: false,
    );
    await tester.pump();
    gateway.pendingRequest!.complete();
    await tester.pumpAndSettle();
    expect(gateway.requests, hasLength(1));
  });

  testWidgets(
    'offline/error menjaga konteks; kirim ulang memakai ID yang sama',
    (tester) async {
      final gateway = FakeDeletionGateway()
        ..requestFailure = const AccountDeletionException('unavailable');
      await open(
        tester,
        auth: SessionAuth(currentUser: passwordUser),
        gateway: gateway,
      );
      await confirmAndVerify(tester);

      expect(
        find.textContaining('Layanan belum dapat dihubungi'),
        findsOneWidget,
      );
      expect(find.byKey(const Key('deletion-status-requested')), findsNothing);
      expect(submitButton(tester).onPressed, isNotNull); // centang tetap

      gateway.requestFailure = null;
      await tapKey(tester, 'deletion-submit');
      await tester.enterText(
        find.byKey(const Key('reauth-password')),
        'Password123!',
      );
      await tester.tap(find.byKey(const Key('reauth-submit')));
      await tester.pumpAndSettle();

      expect(gateway.requests, hasLength(2));
      expect(gateway.requests[1], gateway.requests[0]);
      expect(
        find.byKey(const Key('deletion-status-requested')),
        findsOneWidget,
      );
    },
  );

  testWidgets('hasil untuk UID lama tidak tampil setelah sesi berganti', (
    tester,
  ) async {
    final auth = SessionAuth(currentUser: passwordUser);
    final gateway = FakeDeletionGateway()..pendingRequest = Completer<void>();
    await open(tester, auth: auth, gateway: gateway);
    await confirmAndVerify(tester);

    auth.emit(
      const SessionUser('B', 'b@example.com', providerIds: ['password']),
    );
    gateway.pendingRequest!.complete();
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('deletion-session-changed')), findsOneWidget);
    expect(find.byKey(const Key('deletion-status-requested')), findsNothing);
  });

  testWidgets(
    'akun Google: verifikasi lewat Google (tanpa password) lalu grant Google dicabut',
    (tester) async {
      final auth = SessionAuth(currentUser: googleUser)
        ..googleSignInAvailable = true;
      final gateway = FakeDeletionGateway();
      final google = FakeGoogleRevoker(GoogleAccessResult.revoked);
      await open(tester, auth: auth, gateway: gateway, google: google);
      await tapKey(tester, 'deletion-understood');
      await tapKey(tester, 'deletion-submit');
      expect(find.byKey(const Key('reauth-password')), findsNothing);
      await tester.tap(find.byKey(const Key('reauth-google')));
      await tester.pumpAndSettle();

      expect(gateway.requests, hasLength(1));
      expect(google.calls, 1);
      expect(find.byKey(const Key('deletion-google-revoked')), findsOneWidget);
    },
  );

  testWidgets(
    'pencabutan Google gagal dilaporkan jujur, permintaan tetap diterima',
    (tester) async {
      final auth = SessionAuth(currentUser: googleUser)
        ..googleSignInAvailable = true;
      final gateway = FakeDeletionGateway();
      await open(
        tester,
        auth: auth,
        gateway: gateway,
        google: FakeGoogleRevoker(GoogleAccessResult.failed),
      );
      await tapKey(tester, 'deletion-understood');
      await tapKey(tester, 'deletion-submit');
      await tester.tap(find.byKey(const Key('reauth-google')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('deletion-google-failed')), findsOneWidget);
      expect(
        find.byKey(const Key('deletion-status-requested')),
        findsOneWidget,
      );
    },
  );

  testWidgets('akun password tidak memanggil pencabutan Google', (
    tester,
  ) async {
    final google = FakeGoogleRevoker(GoogleAccessResult.revoked);
    await open(
      tester,
      auth: SessionAuth(currentUser: passwordUser),
      gateway: FakeDeletionGateway(),
      google: google,
    );
    await confirmAndVerify(tester);
    expect(google.calls, 0);
  });

  testWidgets('status gagal dimuat → pesan jujur dan coba lagi', (
    tester,
  ) async {
    final gateway = FakeDeletionGateway()
      ..statusFailure = const AccountDeletionException('unavailable');
    await open(
      tester,
      auth: SessionAuth(currentUser: passwordUser),
      gateway: gateway,
    );
    expect(find.byKey(const Key('deletion-load-error')), findsOneWidget);

    gateway.statusFailure = null;
    await tester.tap(find.text('Coba lagi'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('deletion-submit')), findsOneWidget);
  });

  testWidgets(
    'status processing: tidak bisa dibatalkan dan tidak ada form kirim',
    (tester) async {
      final gateway = FakeDeletionGateway()
        ..current = const DeletionStatus(
          DeletionState.processing,
          requestId: 'req_x',
        );
      await open(
        tester,
        auth: SessionAuth(currentUser: passwordUser),
        gateway: gateway,
      );
      expect(
        find.byKey(const Key('deletion-status-processing')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('deletion-cancel')), findsNothing);
      expect(find.byKey(const Key('deletion-submit')), findsNothing);
    },
  );

  testWidgets(
    'status failed: kirim ulang memakai ID baru, bukan ID permintaan lama',
    (tester) async {
      final gateway = FakeDeletionGateway()
        ..current = const DeletionStatus(
          DeletionState.failed,
          requestId: 'req_lama_00000001',
        );
      await open(
        tester,
        auth: SessionAuth(currentUser: passwordUser),
        gateway: gateway,
      );
      expect(find.text('Kirim ulang permintaan'), findsOneWidget);
      await confirmAndVerify(tester);
      expect(gateway.requests.single, isNot('req_lama_00000001'));
      expect(
        find.byKey(const Key('deletion-status-requested')),
        findsOneWidget,
      );
    },
  );
}

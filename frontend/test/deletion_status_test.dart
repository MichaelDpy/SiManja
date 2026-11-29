import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:simanja/core/app_state.dart';
import 'package:simanja/core/deletion_status_controller.dart';
import 'package:simanja/screens/login_page.dart';
import 'package:simanja/screens/session_gate.dart';
import 'package:simanja/services/account_deletion_service.dart';
import 'package:simanja/services/auth_service.dart';
import 'package:simanja/widgets/session_scope.dart';

import 'support/memory_profiles.dart';
import 'support/memory_transactions.dart';
import 'support/session_auth.dart';

/// Gateway palsu per UID (fake) — callable nyata dibuktikan di backend.
class UidGateway implements AccountDeletionGateway {
  UidGateway(this.auth);
  final SessionAuth auth;
  final statuses = <String, DeletionStatus>{};
  Object? failure;
  Completer<void>? pending;
  Object? cancelFailure;
  int statusCalls = 0;
  int cancels = 0;

  @override
  Future<DeletionStatus> status() async {
    statusCalls++;
    final uid = auth.currentUser!.uid; // UID token saat panggilan dimulai
    await pending?.future;
    if (failure != null) throw failure!;
    return statuses[uid] ?? const DeletionStatus(DeletionState.none);
  }

  @override
  Future<DeletionStatus> request(ReauthGrant grant, {String? requestId}) =>
      throw UnimplementedError();

  @override
  Future<DeletionStatus> cancel() async {
    cancels++;
    final uid = auth.currentUser!.uid;
    if (cancelFailure != null) throw cancelFailure!;
    return statuses[uid] = const DeletionStatus(DeletionState.cancelled);
  }
}

class Home extends StatelessWidget {
  const Home({super.key});
  @override
  Widget build(BuildContext context) {
    final session = SessionScope.maybeOf(context)!;
    return Scaffold(body: Text('Home ${session.user!.uid}'));
  }
}

const userA = SessionUser('A', 'a@example.test', providerIds: ['password']);
const userB = SessionUser('B', 'b@example.test', providerIds: ['password']);
const requested = DeletionStatus(
  DeletionState.requested,
  requestId: 'req_A_000000000001',
);
const processing = DeletionStatus(
  DeletionState.processing,
  requestId: 'req_A_000000000001',
);

void main() {
  setUpAll(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    await initializeDateFormatting('id_ID', null);
  });
  setUp(() {
    AppState.instance.clearSession();
    AppState.instance.useProfileRepository(MemoryProfiles());
    AppState.instance.useTransactionRepository(MemoryTransactions());
  });

  Future<void> pump(
    WidgetTester tester,
    SessionAuth auth,
    UidGateway gateway,
    DeletionLockStore store,
  ) async {
    Route<void> route(RouteSettings settings) => MaterialPageRoute<void>(
      settings: settings,
      builder: (_) => settings.name == '/login'
          ? LoginPage(auth: auth)
          : SessionGate(
              auth: auth,
              state: AppState.instance,
              deletionGateway: gateway,
              deletionStore: store,
              homeBuilder: (_) => const Home(),
            ),
    );
    await tester.pumpWidget(
      MaterialApp(
        initialRoute: '/home',
        onGenerateInitialRoutes: (name) => [route(RouteSettings(name: name))],
        onGenerateRoute: route,
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> cleanup(WidgetTester tester, SessionAuth auth) async {
    await tester.pumpWidget(const SizedBox());
    await auth.events.close();
  }

  testWidgets(
    'restart dengan status requested dari server → halaman kunci, data dihentikan',
    (tester) async {
      final auth = SessionAuth(currentUser: userA);
      addTearDown(() => cleanup(tester, auth));
      final gateway = UidGateway(auth)..statuses['A'] = requested;
      final store = MemoryDeletionLockStore();
      await pump(tester, auth, gateway, store);

      expect(
        find.byKey(const Key('deletion-status-requested')),
        findsOneWidget,
      );
      expect(find.text('Home A'), findsNothing);
      expect(AppState.instance.dataAccessSuspended, isTrue);
      expect(store.entries['A']?['state'], 'requested');
    },
  );

  testWidgets('status none → beranda normal, data tidak dihentikan', (
    tester,
  ) async {
    final auth = SessionAuth(currentUser: userA);
    addTearDown(() => cleanup(tester, auth));
    await pump(tester, auth, UidGateway(auth), MemoryDeletionLockStore());
    expect(find.text('Home A'), findsOneWidget);
    expect(AppState.instance.dataAccessSuspended, isFalse);
  });

  testWidgets('restart offline dengan status beku tersimpan → tetap terkunci', (
    tester,
  ) async {
    final auth = SessionAuth(currentUser: userA);
    addTearDown(() => cleanup(tester, auth));
    final store = MemoryDeletionLockStore();
    await store.write('A', processing);
    final gateway = UidGateway(auth)
      ..failure = const AccountDeletionException('unavailable');
    await pump(tester, auth, gateway, store);

    expect(find.byKey(const Key('deletion-status-processing')), findsOneWidget);
    expect(find.byKey(const Key('lock-stale')), findsOneWidget);
    expect(find.text('Home A'), findsNothing);
    expect(AppState.instance.dataAccessSuspended, isTrue);
  });

  testWidgets(
    'poll gagal/jaringan putus tidak mengubah processing menjadi completed atau membuka data',
    (tester) async {
      final auth = SessionAuth(currentUser: userA);
      addTearDown(() => cleanup(tester, auth));
      final gateway = UidGateway(auth)..statuses['A'] = processing;
      await pump(tester, auth, gateway, MemoryDeletionLockStore());

      gateway.failure = const AccountDeletionException('unavailable');
      await tester.pump(const Duration(seconds: 31)); // poll berkala
      await tester.pumpAndSettle();
      expect(gateway.statusCalls, greaterThanOrEqualTo(2));
      expect(
        find.byKey(const Key('deletion-status-processing')),
        findsOneWidget,
      );
      expect(find.text('Akun telah dihapus'), findsNothing);
      expect(find.byKey(const Key('lock-stale')), findsOneWidget);
      expect(AppState.instance.dataAccessSuspended, isTrue);
    },
  );

  testWidgets(
    'C11: polling respects server retry delay and preserves the frozen state',
    (tester) async {
      final auth = SessionAuth(currentUser: userA);
      addTearDown(() => cleanup(tester, auth));
      final gateway = UidGateway(auth)..statuses['A'] = processing;
      await pump(tester, auth, gateway, MemoryDeletionLockStore());
      gateway.failure = const AccountDeletionException(
        'resource-exhausted',
        'usage-rate-limit',
        Duration(seconds: 60),
      );
      await tester.pump(const Duration(seconds: 31));
      await tester.pumpAndSettle();
      final callsAfterLimit = gateway.statusCalls;
      await tester.pump(const Duration(seconds: 55));
      await tester.pumpAndSettle();
      expect(gateway.statusCalls, callsAfterLimit);
      expect(AppState.instance.dataAccessSuspended, isTrue);
      expect(
        find.byKey(const Key('deletion-status-processing')),
        findsOneWidget,
      );
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
      expect(gateway.statusCalls, callsAfterLimit + 1);
    },
  );

  testWidgets('cancel sah memulihkan data setelah konfirmasi server', (
    tester,
  ) async {
    final auth = SessionAuth(currentUser: userA);
    addTearDown(() => cleanup(tester, auth));
    final gateway = UidGateway(auth)..statuses['A'] = requested;
    final store = MemoryDeletionLockStore();
    await pump(tester, auth, gateway, store);

    await tester.tap(find.byKey(const Key('lock-cancel')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('lock-cancel-confirm')));
    await tester.pumpAndSettle();

    expect(gateway.cancels, 1);
    expect(find.text('Home A'), findsOneWidget);
    expect(AppState.instance.dataAccessSuspended, isFalse);
    expect(store.entries.containsKey('A'), isFalse);
  });

  testWidgets('cancel ditolak server → tetap terkunci dengan pesan jujur', (
    tester,
  ) async {
    final auth = SessionAuth(currentUser: userA);
    addTearDown(() => cleanup(tester, auth));
    final gateway = UidGateway(auth)
      ..statuses['A'] = requested
      ..cancelFailure = const AccountDeletionException(
        'failed-precondition',
        'deletion-not-cancellable',
      );
    await pump(tester, auth, gateway, MemoryDeletionLockStore());

    await tester.tap(find.byKey(const Key('lock-cancel')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('lock-cancel-confirm')));
    await tester.pumpAndSettle();

    expect(find.textContaining('tidak dapat dibatalkan'), findsOneWidget);
    expect(find.text('Home A'), findsNothing);
    expect(AppState.instance.dataAccessSuspended, isTrue);
  });

  testWidgets(
    'mid-job → completed: tanda terima lalu keluar tanpa login ulang, catatan lokal bersih',
    (tester) async {
      final auth = SessionAuth(currentUser: userA);
      addTearDown(() => cleanup(tester, auth));
      final gateway = UidGateway(auth)..statuses['A'] = processing;
      final store = MemoryDeletionLockStore();
      await pump(tester, auth, gateway, store);

      gateway.statuses['A'] = DeletionStatus(
        DeletionState.completed,
        requestId: 'req_A_000000000001',
        updatedAt: DateTime(2026, 11, 29, 12),
      );
      await tester.pump(const Duration(seconds: 31));
      await tester.pumpAndSettle();
      expect(find.text('Akun telah dihapus'), findsOneWidget);
      expect(find.byKey(const Key('lock-completed-at')), findsOneWidget);
      expect(find.textContaining('req_A_000000000001'), findsOneWidget);

      await tester.tap(find.byKey(const Key('lock-done')));
      await tester.pumpAndSettle();
      expect(auth.signOutCalls, 1);
      expect(store.entries, isEmpty);
      expect(find.byType(LoginPage), findsOneWidget);
      expect(AppState.instance.sessionUid, isNull);
    },
  );

  testWidgets(
    'status A tidak pindah ke B saat berganti akun (termasuk jawaban terlambat)',
    (tester) async {
      final auth = SessionAuth(currentUser: userA);
      addTearDown(() => cleanup(tester, auth));
      final gateway = UidGateway(auth)..statuses['A'] = requested;
      await pump(tester, auth, gateway, MemoryDeletionLockStore());
      expect(
        find.byKey(const Key('deletion-status-requested')),
        findsOneWidget,
      );

      gateway.pending = Completer<void>();
      // Aplikasi kembali aktif → status A diminta, jawabannya tertahan.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      auth.emit(userB);
      await tester.pump();
      gateway.pending!.complete();
      gateway.pending = null;
      await tester.pumpAndSettle();

      expect(find.text('Home B'), findsOneWidget);
      expect(find.byKey(const Key('deletion-status-requested')), findsNothing);
      expect(AppState.instance.dataAccessSuspended, isFalse);
    },
  );

  testWidgets('failed: tetap terkunci dan menawarkan kirim ulang', (
    tester,
  ) async {
    final auth = SessionAuth(currentUser: userA);
    addTearDown(() => cleanup(tester, auth));
    final gateway = UidGateway(auth)
      ..statuses['A'] = const DeletionStatus(DeletionState.failed);
    await pump(tester, auth, gateway, MemoryDeletionLockStore());
    expect(find.byKey(const Key('deletion-status-failed')), findsOneWidget);
    expect(find.byKey(const Key('lock-retry')), findsOneWidget);
    expect(find.byKey(const Key('lock-cancel')), findsNothing);
  });

  testWidgets('sinyal halaman hapus akun → status dimuat ulang dan dikunci', (
    tester,
  ) async {
    final auth = SessionAuth(currentUser: userA);
    addTearDown(() => cleanup(tester, auth));
    final gateway = UidGateway(auth);
    await pump(tester, auth, gateway, MemoryDeletionLockStore());
    expect(find.text('Home A'), findsOneWidget);

    gateway.statuses['A'] = requested;
    notifyDeletionStatusChanged();
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('deletion-status-requested')), findsOneWidget);
  });

  test(
    'FileDeletionLockStore: simpan, baca, hapus, file rusak diabaikan',
    () async {
      final dir = await Directory.systemTemp.createTemp('simanja_lock_');
      addTearDown(() => dir.delete(recursive: true));
      final store = FileDeletionLockStore(directory: () async => dir);
      expect(await store.read('A'), isNull);
      await store.write('A', requested);
      await store.write('B', processing);
      expect((await store.read('A'))!.state, DeletionState.requested);
      expect((await store.read('A'))!.requestId, 'req_A_000000000001');
      await store.clear('A');
      expect(await store.read('A'), isNull);
      expect((await store.read('B'))!.state, DeletionState.processing);
      await store.clear('B');
      expect(
        File('${dir.path}/simanja_deletion_status.json').existsSync(),
        isFalse,
      );

      File('${dir.path}/simanja_deletion_status.json')
          .writeAsStringSync('{rusak');
      expect(await store.read('A'), isNull);
    },
  );
}

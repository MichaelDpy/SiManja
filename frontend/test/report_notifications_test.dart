import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:simanja/core/app_state.dart';
import 'package:simanja/core/report_schedule.dart';
import 'package:simanja/models/transaction_model.dart';
import 'package:simanja/services/report_notifications.dart';
import 'package:simanja/widgets/report_notification_settings.dart';

class FakeGateway implements NotificationGateway {
  bool allow = true;
  bool channelBlocked = false;
  bool failSchedule = false;
  bool launchedFromNotification = false;
  bool _initialized = false;
  int requests = 0;
  final scheduled = <int, (String, String, DateTime)>{};

  @override
  Future<void> init() async {
    // Seperti plugin: detail peluncuran hanya dibaca sekali.
    if (!_initialized && launchedFromNotification) {
      openAnalyticsRequest.value = const ReportAnalyticsRequest();
    }
    _initialized = true;
  }

  @override
  Future<bool> requestPermission() async {
    requests++;
    return allow;
  }

  @override
  Future<bool> permissionGranted() async => allow && !channelBlocked;
  @override
  Future<void> schedule(int id, String title, String body, DateTime at) async {
    if (failSchedule) throw StateError('alarm');
    scheduled[id] = (title, body, at);
  }

  @override
  Future<void> cancel(int id) async => scheduled.remove(id);
  @override
  Future<Map<int, DateTime?>> pending() async => {
    for (final e in scheduled.entries) e.key: e.value.$3,
  };
  @override
  Future<void> cancelAll() async {
    await init();
    scheduled.clear();
  }
}

void main() {
  // Senin, 7 Des 2026 10.00.
  final now = DateTime(2026, 12, 7, 10);
  const weekly = ReportPref(enabled: true, day: DateTime.monday);
  const monthly = ReportPref(enabled: true, day: 1);

  test('jadwal berikutnya, termasuk jam yang sudah lewat', () {
    DateTime w(ReportPref p) => nextFire(ReportKind.weekly, p, now);
    DateTime m(ReportPref p, [DateTime? from]) =>
        nextFire(ReportKind.monthly, p, from ?? now);
    expect(w(weekly), DateTime(2026, 12, 14, 8));
    expect(w(weekly.copyWith(hour: 11)), DateTime(2026, 12, 7, 11));
    expect(w(weekly.copyWith(day: DateTime.sunday)), DateTime(2026, 12, 13, 8));
    expect(m(monthly), DateTime(2027, 1, 1, 8));
    expect(m(monthly.copyWith(day: 7)), DateTime(2027, 1, 7, 8));
    expect(m(monthly.copyWith(day: 7, hour: 11)), DateTime(2026, 12, 7, 11));
    expect(
      m(monthly.copyWith(day: 28), DateTime(2027, 2, 1)),
      DateTime(2027, 2, 28, 8),
    );
  });

  test('tidak ada transaksi di periode → tidak ada notifikasi', () {
    expect(plannedFires(ReportKind.weekly, weekly, now, []), isEmpty);
    expect(
      plannedFires(ReportKind.weekly, weekly, now, [DateTime.utc(2026, 11, 1)]),
      isEmpty,
    );
    expect(
      plannedFires(ReportKind.monthly, monthly, now, [DateTime.utc(2026, 12)]),
      [DateTime(2027, 1, 1, 8)],
    );
  });

  // Kasus HP asli: Selasa 8 Des 07.22, transaksi baru ada hari ini.
  final tuesday = DateTime(2026, 12, 8, 7, 22);
  const today = ReportPref(
    enabled: true,
    day: DateTime.tuesday,
    hour: 7,
    minute: 29,
  );

  test('hari ini dan jam masih di depan → jadwal hari ini', () {
    expect(
      plannedFires(ReportKind.weekly, today, tuesday, [
        DateTime.utc(2026, 12, 8),
      ]).first,
      DateTime(2026, 12, 8, 7, 29),
    );
  });

  test('jam lewat diganti jam mendatang → pindah ke hari ini, jadwal lama '
      'tergantikan', () async {
    SharedPreferences.setMockInitialValues({});
    final gateway = FakeGateway();
    final state = AppState.forTesting()..reset();
    await state.beginSession('a', 'a@x.test');
    await state.addTransaction(
      TransactionModel(
        id: 't1',
        category: 'Makan',
        description: 'x',
        amount: 1,
        isIncome: false,
        date: DateTime.utc(2026, 12, 8),
      ),
    );
    final service = ReportNotifications(gateway, state, now: () => tuesday);
    Iterable<DateTime> times() => gateway.scheduled.values.map((v) => v.$3);

    await service.update(ReportKind.weekly, today.copyWith(minute: 9));
    expect(times(), [DateTime(2026, 12, 15, 7, 9)]);

    await service.update(ReportKind.weekly, today);
    expect(
      times(),
      unorderedEquals([
        DateTime(2026, 12, 8, 7, 29),
        DateTime(2026, 12, 15, 7, 29),
      ]),
    );
  });

  testWidgets('sudah terkirim lalu jam diubah: jadwal hari ini; jam lewat: '
      'minggu depan; teks sama dengan yang dipasang', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final gateway = FakeGateway();
    final state = AppState.forTesting()..reset();
    await state.beginSession('a', 'a@x.test');
    await state.addTransaction(
      TransactionModel(
        id: 't1',
        category: 'Makan',
        description: 'x',
        amount: 1,
        isIncome: false,
        date: DateTime.utc(2026, 12, 8),
      ),
    );
    var clock = DateTime(2026, 12, 8, 7, 40);
    final service = ReportNotifications(gateway, state, now: () => clock);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ReportNotificationSettings(notifications: service),
        ),
      ),
    );
    Future<void> setTime(int hour, int minute) async {
      await service.update(
        ReportKind.weekly,
        today.copyWith(hour: hour, minute: minute),
      );
      await tester.pumpAndSettle();
    }

    DateTime first() =>
        (gateway.scheduled.values.map((v) => v.$3).toList()..sort()).first;

    await setTime(7, 49);
    // 07.49 terkirim: alarmnya hilang dari daftar tertunda.
    gateway.scheduled.removeWhere((_, v) => v.$3.day == 8);
    clock = DateTime(2026, 12, 8, 8, 5);

    await setTime(8, 30);
    expect(first(), DateTime(2026, 12, 8, 8, 30));
    expect(find.text('Berikutnya: Selasa, 8 Des 08.30'), findsOneWidget);

    await setTime(7, 59);
    expect(first(), DateTime(2026, 12, 15, 7, 59));
    expect(find.text('Berikutnya: Selasa, 15 Des 07.59'), findsOneWidget);
  });

  group('layanan', () {
    late FakeGateway gateway;
    late AppState state;
    late ReportNotifications service;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      gateway = FakeGateway();
      state = AppState.forTesting()..reset();
      await state.beginSession('a', 'a@x.test');
      await state.addTransaction(
        TransactionModel(
          id: 't1',
          category: 'Makan',
          description: 'Rahasia',
          amount: 12345,
          isIncome: false,
          date: DateTime.utc(2026, 12, 7),
        ),
      );
      service = ReportNotifications(gateway, state, now: () => now);
      await service.sync();
    });

    Future<void> enable(ReportKind kind, bool on) =>
        service.update(kind, service.prefs[kind]!.copyWith(enabled: on));

    test('toggle independen, isi netral, dan preferensi bertahan', () async {
      expect(gateway.requests, 0);
      await enable(ReportKind.monthly, true);
      expect(gateway.scheduled.values.map((v) => v.$1), ['Laporan bulanan']);
      await enable(ReportKind.weekly, true);
      expect(gateway.scheduled, hasLength(2));
      await enable(ReportKind.monthly, false);
      expect(gateway.scheduled.values.single.$1, 'Laporan mingguan');
      expect(
        gateway.scheduled.values.single.$2,
        'Laporan mingguan kamu sudah siap. Ketuk untuk lihat detail.',
      );

      final reopened = ReportNotifications(gateway, state, now: () => now);
      await reopened.sync();
      expect(reopened.prefs[ReportKind.weekly]!.enabled, isTrue);
      expect(reopened.prefs[ReportKind.monthly]!.enabled, isFalse);
    });

    test('logout dan ganti akun membatalkan jadwal akun lama', () async {
      await enable(ReportKind.weekly, true);
      expect(gateway.scheduled, isNotEmpty);
      await state.clearSession();
      await service.sync();
      expect(gateway.scheduled, isEmpty);
      await state.beginSession('b', 'b@x.test');
      await service.sync();
      expect(gateway.scheduled, isEmpty);
      expect(service.prefs[ReportKind.weekly]!.enabled, isFalse);
    });

    testWidgets('izin ditolak → toggle tetap OFF dengan pesan', (tester) async {
      gateway.allow = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ReportNotificationSettings(notifications: service),
          ),
        ),
      );
      const key = Key('report-notif-weekly');
      await tester.tap(find.byKey(key));
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(find.byKey(key)).value, isFalse);
      expect(find.text(ReportNotifications.denied), findsOneWidget);
      expect(gateway.scheduled, isEmpty);
    });

    test('cold start dari notifikasi: sesi belum pulih tidak membuang '
        'permintaan Analitik maupun jadwal', () async {
      await enable(ReportKind.weekly, true);
      final before = Map.of(gateway.scheduled);
      openAnalyticsRequest.value = null;
      addTearDown(() => openAnalyticsRequest.value = null);
      gateway.launchedFromNotification = true;
      gateway._initialized = false;

      final fresh = AppState.forTesting();
      final cold = ReportNotifications(gateway, fresh, now: () => now);
      await cold.sync();
      expect(openAnalyticsRequest.value, isNotNull);
      expect(gateway.scheduled, before);

      // Pemeriksaan Auth gagal juga bukan logout.
      await fresh.clearSession(confirmed: false);
      await cold.sync();
      expect(gateway.scheduled, before);

      await fresh.clearSession();
      await cold.sync();
      expect(gateway.scheduled, isEmpty);
      expect(openAnalyticsRequest.value, isNull);
    });

    test(
      'channel diblokir mematikan toggle, juga saat data belum siap',
      () async {
        await enable(ReportKind.weekly, true);
        gateway.channelBlocked = true;
        state.transactionsError = 'offline';
        await service.sync();
        expect(service.prefs[ReportKind.weekly]!.enabled, isFalse);
        expect(service.message, ReportNotifications.denied);
        expect(gateway.scheduled, isEmpty);

        await enable(ReportKind.weekly, true);
        expect(service.prefs[ReportKind.weekly]!.enabled, isFalse);
      },
    );

    testWidgets('schedule() gagal → status belum terjadwal, lalu pulih', (
      tester,
    ) async {
      gateway.failSchedule = true;
      // Dibuat di sini agar antreannya berjalan di zona tes widget.
      final service = ReportNotifications(gateway, state, now: () => now);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ReportNotificationSettings(notifications: service),
          ),
        ),
      );
      await tester.tap(find.byKey(const Key('report-notif-weekly')));
      await tester.pumpAndSettle();
      expect(find.text('Belum terjadwal'), findsOneWidget);
      expect(find.text(ReportNotifications.failed), findsOneWidget);

      gateway.failSchedule = false;
      await service.sync();
      await tester.pumpAndSettle();
      expect(find.text('Belum terjadwal'), findsNothing);
      expect(find.text(ReportNotifications.failed), findsNothing);
      expect(gateway.scheduled, isNotEmpty);
    });

    test('jadwal baru lewat tapi masih tertunda tidak dibatalkan', () async {
      var clock = DateTime(2026, 12, 14, 7);
      final late = ReportNotifications(gateway, state, now: () => clock);
      await late.sync();
      await late.update(
        ReportKind.weekly,
        late.prefs[ReportKind.weekly]!.copyWith(enabled: true),
      );
      final due = DateTime(2026, 12, 14, 8);
      Iterable<DateTime> times() => gateway.scheduled.values.map((v) => v.$3);
      expect(times(), [due]);

      clock = DateTime(2026, 12, 14, 8, 5);
      await state.addTransaction(
        TransactionModel(
          id: 't2',
          category: 'Makan',
          description: 'x',
          amount: 1,
          isIncome: false,
          date: DateTime.utc(2026, 12, 14),
        ),
      );
      await late.sync();
      expect(times(), unorderedEquals([due, DateTime(2026, 12, 21, 8)]));

      // Mematikan toggle tetap membatalkan semuanya.
      await late.update(
        ReportKind.weekly,
        late.prefs[ReportKind.weekly]!.copyWith(enabled: false),
      );
      expect(gateway.scheduled, isEmpty);
    });
  });
}

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/timezone.dart' as tz;

import '../core/app_state.dart';
import '../core/report_schedule.dart';

abstract class NotificationGateway {
  /// Juga membaca apakah app diluncurkan dari ketukan notifikasi.
  Future<void> init();
  Future<bool> requestPermission();
  Future<bool> permissionGranted();
  Future<void> schedule(int id, String title, String body, DateTime at);
  Future<void> cancel(int id);

  /// Jadwal yang belum terkirim: id → waktu kirim.
  Future<Map<int, DateTime?>> pending();
  Future<void> cancelAll();
}

/// Diketuk → MainShell membuka tab Analitik.
final openAnalyticsRequest = ValueNotifier<ReportAnalyticsRequest?>(null);

class ReportAnalyticsRequest {
  const ReportAnalyticsRequest({this.month});
  final DateTime? month;

  factory ReportAnalyticsRequest.fromResponse(NotificationResponse response) {
    final fire = DateTime.tryParse(response.payload ?? '');
    // Existing scheduled payloads store local fire time; monthly IDs are 5–8.
    final monthly =
        response.id != null && response.id! >= 5 && response.id! <= 8;
    return ReportAnalyticsRequest(
      month: monthly && fire != null
          ? DateTime(fire.year, fire.month - 1)
          : null,
    );
  }
}

void handleReportNotificationResponse(NotificationResponse response) {
  openAnalyticsRequest.value = ReportAnalyticsRequest.fromResponse(response);
}

class LocalNotificationGateway implements NotificationGateway {
  final _plugin = FlutterLocalNotificationsPlugin();
  late final Future<void> _ready = _init();

  @override
  Future<void> init() => _ready;

  Future<void> _init() async {
    await _plugin.initialize(
      settings: const InitializationSettings(
        android: AndroidInitializationSettings('@drawable/ic_stat_simanja'),
        iOS: DarwinInitializationSettings(
          requestAlertPermission: false,
          requestBadgePermission: false,
          requestSoundPermission: false,
        ),
      ),
      onDidReceiveNotificationResponse: handleReportNotificationResponse,
    );
    final launch = await _plugin.getNotificationAppLaunchDetails();
    if (launch?.didNotificationLaunchApp ?? false) {
      handleReportNotificationResponse(
        launch!.notificationResponse ??
            const NotificationResponse(
              notificationResponseType:
                  NotificationResponseType.selectedNotification,
            ),
      );
    }
  }

  AndroidFlutterLocalNotificationsPlugin? get _android => _plugin
      .resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin
      >();
  IOSFlutterLocalNotificationsPlugin? get _ios => _plugin
      .resolvePlatformSpecificImplementation<
        IOSFlutterLocalNotificationsPlugin
      >();

  @override
  Future<bool> requestPermission() async {
    await _ready;
    return await _android?.requestNotificationsPermission() ??
        await _ios?.requestPermissions(alert: true, sound: true) ??
        false;
  }

  @override
  Future<bool> permissionGranted() async {
    await _ready;
    final android = _android;
    if (android == null) {
      return (await _ios?.checkPermissions())?.isEnabled ?? false;
    }
    if (!(await android.areNotificationsEnabled() ?? false)) return false;
    // Channel bisa diblokir sendiri walau izin aplikasi masih aktif.
    final channels = await android.getNotificationChannels() ?? const [];
    return !channels.any(
      (c) => c.id == 'reports' && c.importance == Importance.none,
    );
  }

  @override
  Future<void> schedule(int id, String title, String body, DateTime at) async {
    await _ready;
    await _plugin.zonedSchedule(
      id: id,
      title: title,
      body: body,
      payload: at.toIso8601String(),
      // Sekali kirim pada satu instan, jadi UTC cukup (tanpa database zona).
      scheduledDate: tz.TZDateTime.from(at, tz.UTC),
      notificationDetails: const NotificationDetails(
        android: AndroidNotificationDetails(
          'reports',
          'Laporan keuangan',
          color: Color(0xFF52D6A4),
          colorized: false,
        ),
        iOS: DarwinNotificationDetails(),
      ),
      // shortcut: inexact (bisa telat beberapa menit), tanpa izin exact alarm.
      androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
    );
  }

  @override
  Future<void> cancel(int id) async {
    await _ready;
    await _plugin.cancel(id: id);
  }

  @override
  Future<Map<int, DateTime?>> pending() async {
    await _ready;
    return {
      for (final r in await _plugin.pendingNotificationRequests())
        r.id: DateTime.tryParse(r.payload ?? ''),
    };
  }

  @override
  Future<void> cancelAll() async {
    await _ready;
    await _plugin.cancelAll();
  }
}

/// Preferensi perangkat per akun + penjadwalan ulang saat data berubah.
class ReportNotifications extends ChangeNotifier {
  ReportNotifications(this.gateway, this.state, {DateTime Function()? now})
    : _now = now ?? DateTime.now {
    state.addListener(sync);
  }

  /// Diisi `main()`; null pada tes yang tidak memerlukannya.
  static ReportNotifications? instance;

  static const denied =
      'Notifikasi diblokir. Izinkan notifikasi SIMANJA dan kategori '
      '"Laporan keuangan" di Pengaturan HP kalau mau pakai fitur ini.';
  static const failed = 'Jadwal notifikasi gagal diperbarui. Coba lagi.';
  static const _owner = 'report_notif_owner';

  final NotificationGateway gateway;
  final AppState state;
  final DateTime Function() _now;

  final Map<ReportKind, ReportPref> prefs = _defaults();
  String? message;

  /// Jadwal terdekat yang benar-benar dipasang; nilai null = tidak ada,
  /// kunci absen = belum diketahui.
  final Map<ReportKind, DateTime?> next = {};

  /// Penjadwalan terakhir gagal; toggle ON belum berarti terjadwal.
  bool unscheduled = false;
  String? _applied;
  Future<void> _queue = Future.value();

  static Map<ReportKind, ReportPref> _defaults() => {
    ReportKind.weekly: const ReportPref(day: DateTime.monday),
    ReportKind.monthly: const ReportPref(day: 1),
  };

  Future<void> sync() => _queue = _queue.then((_) => _sync());

  Future<void> _sync() async {
    try {
      // Sebelum apa pun, agar ketukan peluncur terbaca walau sesi belum pulih.
      await gateway.init();
      final store = await SharedPreferences.getInstance();
      final uid = state.dataAccessSuspended ? null : state.sessionUid;
      // Auth belum menjawab: jangan batalkan atau buang apa pun.
      if (uid == null && !state.signedOut && !state.dataAccessSuspended) return;
      // Logout / ganti akun: buang jadwal akun lama sebelum apa pun.
      if (store.getString(_owner) != (uid ?? '')) {
        await gateway.cancelAll();
        await store.setString(_owner, uid ?? '');
        _applied = null;
        next.clear();
        message = null;
        unscheduled = false;
        if (uid == null) openAnalyticsRequest.value = null;
      }
      _load(store, uid);
      if (uid == null) return;
      // Izin diperiksa sebelum syarat data, agar berlaku juga saat offline.
      if (prefs.values.any((p) => p.enabled) &&
          !await gateway.permissionGranted()) {
        for (final kind in ReportKind.values) {
          await _save(store, uid, kind, prefs[kind]!.copyWith(enabled: false));
          await _cancelKind(kind);
        }
        _applied = null;
        unscheduled = false;
        message = denied;
        notifyListeners();
      }
      // Data belum termuat: jangan sentuh jadwal yang sudah ada.
      if (!state.profileReady ||
          state.transactionsLoading ||
          state.transactionsError != null ||
          (state.transactionsFromCache && state.transactions.isEmpty)) {
        return;
      }
      final now = _now();
      final dates = state.transactions.map((t) => t.date).toList();
      final plan = {
        for (final kind in ReportKind.values)
          kind: plannedFires(kind, prefs[kind]!, now, dates),
      };
      final signature = '$uid $plan';
      if (signature == _applied) return;
      _applied = null;
      for (final MapEntry(key: id, value: at)
          in (await gateway.pending()).entries) {
        // Mode inexact boleh telat: yang baru lewat dibiarkan terkirim.
        final late =
            at != null &&
            !at.isAfter(now) &&
            now.difference(at) < const Duration(days: 1);
        if (!late) await gateway.cancel(id);
      }
      for (final MapEntry(key: kind, value: fires) in plan.entries) {
        final label = kind == ReportKind.weekly ? 'mingguan' : 'bulanan';
        for (final fire in fires) {
          await gateway.schedule(
            _id(kind, fire),
            'Laporan $label',
            'Laporan $label kamu sudah siap. Ketuk untuk lihat detail.',
            fire,
          );
        }
      }
      _applied = signature;
      for (final MapEntry(key: kind, value: fires) in plan.entries) {
        next[kind] = fires.firstOrNull;
      }
      unscheduled = false;
      if (message == failed) message = null;
      notifyListeners();
    } catch (_) {
      unscheduled = true;
      message = failed;
      notifyListeners();
    }
  }

  /// ID mengikuti periode, bukan urutan, agar jadwal periode berikutnya tidak
  /// menimpa yang masih tertunda. Mingguan 1–4, bulanan 5–8.
  static int _id(ReportKind kind, DateTime fire) {
    final period = kind == ReportKind.weekly
        ? DateTime.utc(
                fire.year,
                fire.month,
                fire.day,
              ).millisecondsSinceEpoch ~/
              Duration.millisecondsPerDay ~/
              7
        : fire.year * 12 + fire.month;
    return kind.index * 4 + period % 4 + 1;
  }

  Future<void> _cancelKind(ReportKind kind) async {
    next.remove(kind);
    for (var i = 1; i <= 4; i++) {
      await gateway.cancel(kind.index * 4 + i);
    }
  }

  void _load(SharedPreferences store, String? uid) {
    var changed = false;
    for (final MapEntry(key: kind, value: fallback) in _defaults().entries) {
      final v = uid == null
          ? null
          : store.getStringList('report_notif_${uid}_${kind.name}');
      final next = v == null
          ? fallback
          : ReportPref(
              enabled: v[0] == '1',
              day: int.parse(v[1]),
              hour: int.parse(v[2]),
              minute: int.parse(v[3]),
            );
      final old = prefs[kind]!;
      changed |=
          old.enabled != next.enabled ||
          old.day != next.day ||
          old.hour != next.hour ||
          old.minute != next.minute;
      prefs[kind] = next;
    }
    if (changed) notifyListeners();
  }

  Future<void> _save(
    SharedPreferences store,
    String uid,
    ReportKind kind,
    ReportPref p,
  ) async {
    prefs[kind] = p;
    await store.setStringList('report_notif_${uid}_${kind.name}', [
      p.enabled ? '1' : '0',
      '${p.day}',
      '${p.hour}',
      '${p.minute}',
    ]);
  }

  /// Izin hanya diminta saat pengguna menyalakan toggle.
  Future<void> update(ReportKind kind, ReportPref next) async {
    final uid = state.sessionUid;
    if (uid == null) return;
    message = null;
    try {
      if (next.enabled && !prefs[kind]!.enabled) {
        if (!await gateway.requestPermission() ||
            !await gateway.permissionGranted()) {
          message = denied;
          notifyListeners();
          return;
        }
        // Akun berganti selama dialog izin terbuka.
        if (state.sessionUid != uid) return;
      }
      await _save(await SharedPreferences.getInstance(), uid, kind, next);
      notifyListeners();
      if (!next.enabled) {
        await _cancelKind(kind);
        _applied = null;
      }
      await sync();
    } catch (_) {
      message = 'Pengaturan notifikasi gagal disimpan. Coba lagi.';
      notifyListeners();
    }
  }
}

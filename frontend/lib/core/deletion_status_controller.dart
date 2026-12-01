import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../services/account_deletion_service.dart';
import '../services/auth_service.dart';
import 'app_state.dart';
import 'app_diagnostics.dart';
import 'session_controller.dart';

/// Sinyal dari halaman hapus akun (B2-14) bahwa status server baru saja
/// berubah (diterima/dibatalkan) sehingga controller perlu memuat ulang.
final deletionStatusSignal = ValueNotifier<int>(0);
void notifyDeletionStatusChanged() => deletionStatusSignal.value++;

/// B2-15: memulihkan status penghapusan akun lintas restart/sesi.
///
/// - Status dimuat dari server setiap kali sesi (UID) dimulai, saat aplikasi
///   kembali aktif, setelah sinyal halaman hapus akun, dan berkala selama
///   permintaan masih berjalan.
/// - Data sesi dihentikan ([AppState.suspendSessionData], hook C08) HANYA
///   setelah server menjawab status beku; dibuka lagi HANYA setelah server
///   menjawab `none`/`cancelled`. Error/poll gagal tidak mengubah status.
/// - Status terikat UID; hasil untuk UID lama dibuang.
class DeletionStatusController extends ChangeNotifier {
  DeletionStatusController({
    required this.session,
    required this.gateway,
    DeletionLockStore? store,
    this.pollInterval = const Duration(seconds: 30),
    this.maxRetryDelay = const Duration(minutes: 5),
  }) : store = store ?? FileDeletionLockStore() {
    session.addListener(_sessionChanged);
    deletionStatusSignal.addListener(_signalled);
    _sessionChanged();
  }

  final SessionController session;
  final AccountDeletionGateway gateway;
  final DeletionLockStore store;
  final Duration pollInterval;
  final Duration maxRetryDelay;

  AppState get _state => session.state;

  String? _uid;
  int _generation = 0;
  bool _disposed = false;
  Timer? _timer;
  int _failures = 0;
  Duration? _serverRetryDelay;

  /// Status server terakhir yang diketahui untuk UID sesi ini.
  DeletionStatus? status;

  /// true bila [status] berasal dari simpanan lokal (konfirmasi server
  /// sebelumnya) dan belum diperbarui dari server pada sesi ini.
  bool fromCache = false;
  bool loading = false;
  bool busy = false;

  /// Pesan bila pembaruan status gagal; status terakhir tetap dipakai.
  String? error;

  /// true bila status server membekukan data akun (requested/processing/
  /// failed/completed). UI menampilkan halaman status, bukan data akun.
  bool get locked => status?.state.freezesWrites ?? false;

  bool _isCurrent(int generation, String uid) =>
      !_disposed && generation == _generation && session.user?.uid == uid;

  void _sessionChanged() {
    final uid = session.user?.uid;
    if (uid == _uid) return;
    _uid = uid;
    _generation++;
    _timer?.cancel();
    _failures = 0;
    _serverRetryDelay = null;
    status = null;
    fromCache = false;
    error = null;
    loading = false;
    busy = false;
    if (uid != null) unawaited(_restoreThenRefresh(_generation, uid));
    _notify();
  }

  /// Restart/offline: status beku terakhir yang pernah dikonfirmasi server
  /// tetap mengunci data sampai server menjawab lain.
  Future<void> _restoreThenRefresh(int generation, String uid) async {
    DeletionStatus? cached;
    try {
      cached = await store.read(uid);
    } catch (_) {
      cached = null;
    }
    if (!_isCurrent(generation, uid)) return;
    if (status == null && cached != null && cached.state.freezesWrites) {
      status = cached;
      fromCache = true;
      if (_state.sessionUid == uid) _state.suspendSessionData();
      _notify();
    }
    await refresh();
  }

  void _signalled() => unawaited(refresh());

  /// Dipanggil saat aplikasi kembali aktif (restart/resume).
  void appResumed() => unawaited(refresh());

  Future<void> refresh() async {
    final uid = _uid;
    if (_disposed || uid == null || loading) return;
    final generation = _generation;
    _timer?.cancel();
    loading = true;
    _notify();
    try {
      final next = await gateway.status();
      if (!_isCurrent(generation, uid)) return;
      _failures = 0;
      _serverRetryDelay = null;
      error = null;
      await _apply(next, uid);
    } catch (e) {
      if (!_isCurrent(generation, uid)) return;
      _failures++;
      _serverRetryDelay = e is AccountDeletionException ? e.retryAfter : null;
      error = accountDeletionErrorMessage(e);
      // B2-18: layanan menolak token → minta Auth memastikan sesi masih
      // berlaku. Penolakan ini sendiri bukan bukti akun dicabut.
      if (e is AccountDeletionException && e.code == 'unauthenticated') {
        unawaited(session.validateSession(force: true));
      }
    } finally {
      if (_isCurrent(generation, uid)) {
        loading = false;
        _schedule(generation, uid);
        _notify();
      }
    }
  }

  /// Membatalkan permintaan (hanya `requested` yang diizinkan server).
  /// Data dibuka kembali setelah server mengonfirmasi `cancelled`.
  Future<void> cancel() async {
    final uid = _uid;
    if (_disposed || uid == null || busy) return;
    final generation = _generation;
    busy = true;
    error = null;
    _notify();
    try {
      final next = await gateway.cancel();
      if (!_isCurrent(generation, uid)) return;
      await _apply(next, uid);
    } catch (e) {
      if (_isCurrent(generation, uid)) error = accountDeletionErrorMessage(e);
    } finally {
      if (_isCurrent(generation, uid)) {
        busy = false;
        _notify();
      }
    }
  }

  Future<void> _apply(DeletionStatus next, String uid) async {
    status = next;
    fromCache = false;
    final state = next.state;
    if (state.freezesWrites) {
      if (_state.sessionUid == uid) _state.suspendSessionData();
      await _persist(() => store.write(uid, next));
    } else if (state == DeletionState.none ||
        state == DeletionState.cancelled) {
      await _persist(() => store.clear(uid));
      if (_state.dataAccessSuspended && _state.sessionUid == uid) {
        await _state.resumeSessionData(uid, session.user?.email ?? '');
      }
    }
    // unknown: tidak mengubah akses data.
    _notify();
  }

  Future<void> _persist(Future<void> Function() action) async {
    try {
      await action();
    } catch (error) {
      AppDiagnostics.instance.recordError(
        error,
        operation: DiagnosticOperation.deletionPersistence,
      );
    }
  }

  /// Penghapusan selesai dan pengguna menutup tanda terima: catatan lokal
  /// dihapus lalu keluar (akun Auth sudah tidak ada; tidak perlu login ulang).
  Future<void> acknowledgeCompleted() async {
    final uid = _uid;
    if (_disposed || uid == null || status?.state != DeletionState.completed) {
      return;
    }
    await _persist(() => store.clear(uid));
    await session.signOut();
  }

  void _schedule(int generation, String uid) {
    final state = status?.state;
    Duration? delay;
    if (error != null) {
      // Retry bertahap; status terakhir tetap berlaku.
      final factor = 1 << (_failures - 1).clamp(0, 10);
      final next = pollInterval * factor;
      delay = next > maxRetryDelay ? maxRetryDelay : next;
      final serverDelay = _serverRetryDelay;
      if (serverDelay != null && serverDelay > delay) delay = serverDelay;
    } else if (state != null && state.accepted) {
      delay = pollInterval;
    }
    if (delay == null) return;
    _timer = Timer(delay, () {
      if (_isCurrent(generation, uid)) unawaited(refresh());
    });
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    _timer?.cancel();
    session.removeListener(_sessionChanged);
    deletionStatusSignal.removeListener(_signalled);
    super.dispose();
  }
}

/// Pesan singkat untuk sesi yang sedang dikunci, dipakai halaman status.
String deletionLockedHint(SessionUser? user) => user == null
    ? 'Sesi berakhir.'
    : 'Akun ${user.email} sedang dalam proses penghapusan.';

/// Simpanan lokal status beku terakhir per UID (state, requestId, waktu).
abstract interface class DeletionLockStore {
  Future<DeletionStatus?> read(String uid);
  Future<void> write(String uid, DeletionStatus status);
  Future<void> clear(String uid);
}

Map<String, Object?> _encode(DeletionStatus status) => {
  'state': status.state.name,
  'requestId': status.requestId,
  'requestedAtMs': status.requestedAt?.millisecondsSinceEpoch,
  'updatedAtMs': status.updatedAt?.millisecondsSinceEpoch,
};

class MemoryDeletionLockStore implements DeletionLockStore {
  final entries = <String, Map<String, Object?>>{};

  @override
  Future<DeletionStatus?> read(String uid) async {
    final entry = entries[uid];
    return entry == null ? null : DeletionStatus.fromMap(entry);
  }

  @override
  Future<void> write(String uid, DeletionStatus status) async =>
      entries[uid] = _encode(status);

  @override
  Future<void> clear(String uid) async => entries.remove(uid);
}

/// File JSON kecil di direktori dukungan aplikasi (bukan cache/temp).
class FileDeletionLockStore implements DeletionLockStore {
  FileDeletionLockStore({Future<Directory> Function()? directory})
    : _directory = directory ?? getApplicationSupportDirectory;
  final Future<Directory> Function() _directory;
  Future<void> _queue = Future.value();

  Future<File> _file() async => File(
    '${(await _directory()).path}${Platform.pathSeparator}'
    'simanja_deletion_status.json',
  );

  Future<Map<String, Object?>> _readAll() async {
    final file = await _file();
    if (!await file.exists()) return {};
    try {
      final decoded = jsonDecode(await file.readAsString());
      return decoded is Map<String, Object?> ? decoded : {};
    } on FormatException {
      return {};
    }
  }

  Future<void> _update(void Function(Map<String, Object?> all) change) {
    final next = _queue.then((_) async {
      final all = await _readAll();
      change(all);
      final file = await _file();
      if (all.isEmpty) {
        if (await file.exists()) await file.delete();
        return;
      }
      await file.parent.create(recursive: true);
      await file.writeAsString(jsonEncode(all), flush: true);
    });
    _queue = next.catchError((Object _) {});
    return next;
  }

  @override
  Future<DeletionStatus?> read(String uid) async {
    await _queue;
    final entry = (await _readAll())[uid];
    return entry is Map ? DeletionStatus.fromMap(entry) : null;
  }

  @override
  Future<void> write(String uid, DeletionStatus status) =>
      _update((all) => all[uid] = _encode(status));

  @override
  Future<void> clear(String uid) => _update((all) => all.remove(uid));
}

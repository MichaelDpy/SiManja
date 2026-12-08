import 'dart:async';

import 'package:flutter/foundation.dart';

import '../services/auth_service.dart';
import 'app_state.dart';
import 'app_diagnostics.dart';

/// Memeriksa sesi Auth tanpa bergantung pada Navigator atau widget.
class SessionController extends ChangeNotifier {
  SessionController(
    this.auth, {
    AppState? state,
    DateTime Function()? now,
    this.validateInterval = const Duration(seconds: 30),
  }) : state = state ?? AppState.instance,
       _now = now ?? DateTime.now {
    this.state.addListener(_stateChanged);
    _subscribe();
  }

  void _stateChanged() {
    if (!_disposed) notifyListeners();
  }

  final AuthGateway auth;
  final AppState state;

  /// Jarak minimum antar pemeriksaan server saat aplikasi kembali aktif.
  final Duration validateInterval;
  final DateTime Function() _now;
  StreamSubscription<SessionUser?>? _subscription;
  int _generation = 0;
  bool _disposed = false;
  SessionUser? user;
  bool checking = true;
  bool signingOut = false;
  String? error;

  /// B2-18: alasan sesi terakhir berakhir tanpa logout dari aplikasi
  /// (ditampilkan di halaman masuk). Dikosongkan saat akun lain masuk.
  SessionEndReason? endReason;

  /// B2-18: pemeriksaan server terakhir gagal karena jaringan. Sesi lokal
  /// tetap dipakai dan tidak dianggap dicabut; status sebenarnya belum
  /// diketahui sampai pemeriksaan berikutnya berhasil.
  bool offlineUncertain = false;

  SessionEndReason? _pendingEndReason;
  Future<SessionUser?>? _inflight;
  int? _inflightGeneration;
  String? _inflightUid;
  bool _validating = false;
  DateTime? _lastValidated;

  void _subscribe() {
    final generation = ++_generation;
    _subscription?.cancel();
    checking = true;
    error = null;
    try {
      _subscription = auth.authStateChanges.listen(
        (next) => scheduleMicrotask(() => _receive(generation, next)),
        onError: (Object error) =>
            scheduleMicrotask(() => _failed(generation, error)),
        onDone: () => scheduleMicrotask(() => _failed(generation)),
      );
    } catch (error) {
      scheduleMicrotask(() => _failed(generation, error));
    }
  }

  bool _isCurrent(int generation) => !_disposed && generation == _generation;

  bool _sameUser(int generation, String uid) =>
      _isCurrent(generation) && user?.uid == uid;

  void _receive(int generation, SessionUser? next) {
    if (!_isCurrent(generation)) return;
    final previous = user;
    user = next;
    checking = false;
    error = null;
    if (next == null) {
      if (previous != null) {
        // Logout dari aplikasi tidak memberi alasan. Sesi yang hilang tanpa
        // logout (mis. SDK gagal memperbarui token) diberi alasan umum.
        endReason =
            _pendingEndReason ?? (signingOut ? null : SessionEndReason.ended);
      }
      _pendingEndReason = null;
      offlineUncertain = false;
      state.clearSession();
    } else if (previous?.uid != next.uid || previous?.email != next.email) {
      if (previous?.uid != next.uid) {
        endReason = null;
        offlineUncertain = false;
        _lastValidated = null;
      }
      // userChanges juga memancar saat token/verifikasi berubah; data sesi
      // hanya dimulai ulang bila identitasnya benar-benar berubah.
      unawaited(state.beginSession(next.uid, next.email));
    }
    notifyListeners();
  }

  void _failed(int generation, [Object? cause]) {
    if (!_isCurrent(generation)) return;
    user = null;
    checking = false;
    error = 'Sesi belum dapat diperiksa. Periksa koneksi lalu coba lagi.';
    state.clearSession(confirmed: false);
    AppDiagnostics.instance.recordError(
      cause ?? StateError('Auth stream ended'),
      operation: DiagnosticOperation.authStream,
      source: DiagnosticSource.auth,
    );
    notifyListeners();
  }

  /// Memuat ulang status Auth (mis. setelah pengguna membuka tautan
  /// verifikasi). Hasil untuk UID lain atau sesi yang sudah berganti diabaikan.
  /// Bila server menyatakan sesi tidak berlaku, sesi ditutup dan hasilnya
  /// null; error jaringan tetap dilempar tanpa mengakhiri sesi.
  /// Panggilan bersamaan (mis. banner verifikasi dan validasi saat kembali
  /// ke aplikasi) berbagi satu reload untuk sesi yang sama.
  Future<SessionUser?> refreshUser() {
    final before = user;
    if (_disposed || before == null) return Future.value(before);
    final inflight = _inflight;
    if (inflight != null &&
        _inflightGeneration == _generation &&
        _inflightUid == before.uid) {
      return inflight;
    }
    final future = _refresh(before);
    _inflight = future;
    _inflightGeneration = _generation;
    _inflightUid = before.uid;
    void clear() {
      if (identical(_inflight, future)) _inflight = null;
    }

    future.then((_) => clear(), onError: (Object _) => clear());
    return future;
  }

  Future<SessionUser?> _refresh(SessionUser before) async {
    final generation = _generation;
    final SessionUser? fresh;
    try {
      fresh = await auth.reloadUser();
    } catch (error) {
      if (!_sameUser(generation, before.uid)) return user;
      if (await _handleCheckError(generation, before.uid, error)) return null;
      rethrow;
    }
    if (!_sameUser(generation, before.uid)) return user;
    _setOffline(false);
    if (fresh != null && fresh.uid == before.uid && fresh != user) {
      user = fresh;
      notifyListeners();
    }
    return user;
  }

  /// B2-18: memeriksa ke server bahwa sesi masih berlaku (dipanggil saat
  /// aplikasi kembali aktif atau saat layanan menolak token). Dibatasi
  /// [validateInterval] kecuali [force]. Tidak melempar error.
  Future<void> validateSession({bool force = false}) async {
    final before = user;
    if (_disposed || before == null || signingOut || _validating) return;
    final now = _now();
    final last = _lastValidated;
    if (!force && last != null && now.difference(last) < validateInterval) {
      return;
    }
    _validating = true;
    _lastValidated = now;
    try {
      await refreshUser();
    } catch (error) {
      // Jaringan/error lain: sesi tetap; tidak ada klaim dicabut.
      AppDiagnostics.instance.recordError(
        error,
        operation: DiagnosticOperation.authStream,
        source: DiagnosticSource.auth,
      );
    } finally {
      _validating = false;
    }
  }

  /// true bila error sudah ditangani sebagai sesi definitif tidak berlaku.
  Future<bool> _handleCheckError(
    int generation,
    String uid,
    Object error,
  ) async {
    final reason = definitiveSessionEnd(error);
    if (reason == null) {
      _setOffline(isOfflineAuthError(error));
      return false;
    }
    await _endSession(generation, uid, reason);
    return true;
  }

  void _setOffline(bool value) {
    if (offlineUncertain == value || _disposed) return;
    offlineUncertain = value;
    notifyListeners();
  }

  /// Menutup akses data lebih dulu, lalu keluar lokal dari SDK. Tidak
  /// menjanjikan RPC yang sedang berjalan dibatalkan atau cache disk hilang.
  Future<void> _endSession(
    int generation,
    String uid,
    SessionEndReason reason,
  ) async {
    _pendingEndReason = reason;
    state.clearSession();
    try {
      await auth.signOut();
    } catch (error) {
      AppDiagnostics.instance.recordError(
        error,
        operation: DiagnosticOperation.signOut,
        source: DiagnosticSource.auth,
      );
    }
    if (_sameUser(generation, uid)) _receive(generation, null);
  }

  void retry() {
    if (_disposed || checking) return;
    _subscribe();
    notifyListeners();
  }

  Future<void> signOut() async {
    if (_disposed || signingOut) return;
    final generation = _generation;
    final revision = state.sessionRevision;
    signingOut = true;
    notifyListeners();
    try {
      await auth.signOut();
      if (_isCurrent(generation) && state.sessionRevision == revision) {
        _receive(generation, null);
      }
    } finally {
      if (!_disposed) {
        signingOut = false;
        notifyListeners();
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    state.removeListener(_stateChanged);
    _subscription?.cancel();
    super.dispose();
  }
}

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../core/deletion_status_controller.dart';
import '../services/account_deletion_service.dart';
import '../services/auth_service.dart';
import 'reauth_dialog.dart';

/// B2-14: konfirmasi dan pengiriman permintaan hapus akun (route
/// `/account-deletion`). Status berasal dari server (R-DELETE B10–B13);
/// "diterima" bukan "selesai", dan keluar akun bukan penghapusan.
///
/// Halaman terikat pada UID saat dibuka. Bila sesi berganti, hasil dan status
/// UID lama tidak ditampilkan dan aksi dinonaktifkan.
class AccountDeletionPage extends StatefulWidget {
  const AccountDeletionPage({
    super.key,
    this.auth,
    this.gateway,
    this.googleRevoker,
  });

  final AuthGateway? auth;
  final AccountDeletionGateway? gateway;
  final GoogleAccessRevoker? googleRevoker;

  @override
  State<AccountDeletionPage> createState() => _AccountDeletionPageState();
}

class _AccountDeletionPageState extends State<AccountDeletionPage> {
  late final AuthGateway _auth = widget.auth ?? AuthService.instance;
  late final AccountDeletionGateway _gateway =
      widget.gateway ?? CloudAccountDeletionService.instance;
  late final GoogleAccessRevoker _google =
      widget.googleRevoker ?? NativeGoogleAccessRevoker();

  String? _uid;
  StreamSubscription<SessionUser?>? _session;
  bool _sessionChanged = false;

  DeletionStatus? _status;
  bool _loading = true;
  String? _loadError;

  bool _understood = false;
  bool _busy = false;
  String? _message;
  GoogleAccessResult? _googleResult;

  /// Kunci idempotensi satu percobaan logis: dipakai ulang saat kirim ulang
  /// setelah error/offline, diganti hanya setelah permintaan baru diperlukan.
  String? _attemptId;

  @override
  void initState() {
    super.initState();
    _uid = _auth.currentUser?.uid;
    _session = _auth.authStateChanges.listen((user) {
      if (!mounted || _uid == null || user?.uid == _uid) return;
      setState(() {
        _sessionChanged = true;
        _status = null;
        _busy = false;
        _message = null;
      });
    });
    if (_uid == null) {
      _loading = false;
    } else {
      _load();
    }
  }

  @override
  void dispose() {
    _session?.cancel();
    super.dispose();
  }

  /// Hasil async hanya berlaku bila halaman masih ada dan sesinya sama.
  bool get _sameSession =>
      mounted &&
      !_sessionChanged &&
      _uid != null &&
      _auth.currentUser?.uid == _uid;

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _loadError = null;
    });
    try {
      final status = await _gateway.status();
      if (!_sameSession) return;
      setState(() {
        _status = status;
        // Permintaan lama sudah berakhir: kirim ulang wajib memakai ID baru
        // (job requestId lama yang failed tidak diklaim lagi oleh worker).
        if (status.state == DeletionState.failed ||
            status.state == DeletionState.cancelled) {
          _attemptId = null;
        }
      });
    } catch (error) {
      if (!_sameSession) return;
      setState(() => _loadError = accountDeletionErrorMessage(error));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _submit() async {
    if (_busy || !_understood || !_sameSession) return;
    final uid = _uid!;
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      final grant = await showReauthDialog(
        context,
        auth: _auth,
        operation: SensitiveOperation.deleteAccount,
      );
      if (!_sameSession) return;
      if (grant == null) {
        setState(() => _message = 'Dibatalkan. Permintaan tidak dikirim.');
        return;
      }
      if (!grant.allows(uid, SensitiveOperation.deleteAccount)) {
        setState(
          () => _message =
              'Verifikasi sudah kedaluwarsa. Ulangi verifikasi lalu coba lagi.',
        );
        return;
      }
      final requestId = _attemptId ??=
          CloudAccountDeletionService.newRequestId();
      final status = await _gateway.request(grant, requestId: requestId);
      if (!_sameSession) return;
      setState(() {
        _status = status;
        if (!status.state.accepted) _attemptId = null;
      });
      if (status.state.accepted) {
        await _revokeGoogle();
        // Halaman kunci B2-15 mengambil alih setelah sinyal ini.
        notifyDeletionStatusChanged();
      }
    } catch (error) {
      // Konteks (centang, ID percobaan) dipertahankan untuk kirim ulang.
      if (_sameSession) {
        setState(() => _message = accountDeletionErrorMessage(error));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _revokeGoogle() async {
    final user = _auth.currentUser;
    if (user == null || !user.providerIds.contains(googleProviderId)) return;
    final result = await _google.revoke();
    if (!mounted || !_sameSession) return;
    setState(() => _googleResult = result);
    // SnackBar di ScaffoldMessenger aplikasi tetap terlihat walau halaman
    // ini ditutup oleh halaman kunci.
    ScaffoldMessenger.maybeOf(context)
        ?.showSnackBar(SnackBar(content: Text(googleAccessMessage(result))));
  }

  Future<void> _cancel() async {
    if (_busy || !_sameSession) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Batalkan permintaan?'),
        content: const Text(
          'Akun dan data akan tetap ada dan dapat diubah lagi.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Tidak'),
          ),
          FilledButton(
            key: const Key('deletion-cancel-confirm'),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Batalkan permintaan'),
          ),
        ],
      ),
    );
    if (confirmed != true || !_sameSession) return;
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      final status = await _gateway.cancel();
      if (!_sameSession) return;
      setState(() {
        _status = status;
        _attemptId = null;
        _understood = false;
        _message = 'Permintaan dibatalkan. Akun tetap aktif.';
      });
      notifyDeletionStatusChanged();
    } catch (error) {
      if (_sameSession) {
        setState(() => _message = accountDeletionErrorMessage(error));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Hapus Akun')),
      body: SafeArea(child: _body(context)),
    );
  }

  Widget _body(BuildContext context) {
    if (_uid == null) {
      return const _Notice(
        key: Key('deletion-signed-out'),
        text: 'Masuk terlebih dahulu untuk mengelola penghapusan akun.',
      );
    }
    if (_sessionChanged) {
      return const _Notice(
        key: Key('deletion-session-changed'),
        text:
            'Sesi berganti. Buka kembali halaman ini dari akun yang ingin '
            'dihapus.',
      );
    }
    if (_loading && _status == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_status == null) {
      return _Notice(
        key: const Key('deletion-load-error'),
        text: _loadError ?? 'Status belum dapat dimuat.',
        action: FilledButton(onPressed: _load, child: const Text('Coba lagi')),
      );
    }
    final state = _status!.state;
    final showForm =
        state == DeletionState.none ||
        state == DeletionState.cancelled ||
        state == DeletionState.failed;
    return SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (state != DeletionState.none && state != DeletionState.cancelled)
            DeletionStatusCard(status: _status!),
          if (state.cancellable) ...[
            const SizedBox(height: 12),
            OutlinedButton(
              key: const Key('deletion-cancel'),
              onPressed: _busy ? null : _cancel,
              child: const Text('Batalkan permintaan'),
            ),
          ],
          if (state.accepted || state == DeletionState.failed) ...[
            const SizedBox(height: 8),
            TextButton(
              key: const Key('deletion-refresh'),
              onPressed: _busy || _loading ? null : _load,
              child: const Text('Perbarui status'),
            ),
          ],
          if (_googleResult != null) ...[
            const SizedBox(height: 8),
            _GoogleNotice(result: _googleResult!),
          ],
          if (showForm) ..._form(context, retry: state == DeletionState.failed),
          if (_message != null) ...[
            const SizedBox(height: 16),
            Semantics(
              liveRegion: true,
              child: Text(_message!, key: const Key('deletion-message')),
            ),
          ],
        ],
      ),
    );
  }

  List<Widget> _form(BuildContext context, {required bool retry}) {
    final tt = Theme.of(context).textTheme;
    return [
      if (retry) const SizedBox(height: 16),
      Text('Yang akan dihapus', style: tt.titleMedium),
      const SizedBox(height: 8),
      const _Bullet('Semua transaksi keuangan di akun ini.'),
      const _Bullet(
        'Profil (nama, telepon, alamat, kota, pekerjaan, '
        'pendapatan, preferensi).',
      ),
      const _Bullet('Akun masuk SIMANJA (email/password atau Google).'),
      const SizedBox(height: 16),
      Text('Yang tidak ikut terhapus', style: tt.titleMedium),
      const SizedBox(height: 8),
      const _Bullet('Foto profil yang tersimpan lokal di perangkat ini.'),
      const _Bullet(
        'File CSV yang sudah pernah kamu bagikan ke orang/aplikasi '
        'lain.',
      ),
      const _Bullet(
        'Data tersimpan di perangkat lain sampai aplikasi di sana '
        'keluar dari akun.',
      ),
      const _Bullet(
        'Catatan minimum penghapusan (ID permintaan dan waktu) '
        'untuk mencegah data dibuat ulang; masa simpannya mengikuti '
        'kebijakan retensi yang sedang ditetapkan.',
      ),
      const SizedBox(height: 16),
      Text('Sebelum lanjut', style: tt.titleMedium),
      const SizedBox(height: 8),
      const _Bullet(
        'Opsional: ekspor transaksi lewat menu Data → Ekspor CSV. '
        'Tidak wajib.',
      ),
      const _Bullet(
        'Setelah dikirim, data dikunci dan diproses otomatis '
        'dalam beberapa menit. Pembatalan hanya bisa sebelum proses '
        'dimulai.',
      ),
      const _Bullet('Data yang sudah terhapus tidak dapat dipulihkan.'),
      const SizedBox(height: 12),
      CheckboxListTile(
        key: const Key('deletion-understood'),
        contentPadding: EdgeInsets.zero,
        value: _understood,
        onChanged: _busy
            ? null
            : (v) => setState(() => _understood = v ?? false),
        title: const Text('Saya mengerti dan ingin menghapus akun ini.'),
        controlAffinity: ListTileControlAffinity.leading,
      ),
      const SizedBox(height: 12),
      FilledButton(
        key: const Key('deletion-submit'),
        style: FilledButton.styleFrom(
          backgroundColor: Theme.of(context).colorScheme.error,
          foregroundColor: Theme.of(context).colorScheme.onError,
        ),
        onPressed: _busy || !_understood ? null : _submit,
        child: Text(
          _busy
              ? 'Memproses…'
              : retry
              ? 'Kirim ulang permintaan'
              : 'Verifikasi & kirim permintaan',
        ),
      ),
      const SizedBox(height: 8),
      TextButton(
        key: const Key('deletion-back'),
        onPressed: _busy ? null : () => Navigator.of(context).maybePop(),
        child: const Text('Batal'),
      ),
    ];
  }
}

/// Kartu status penghapusan dari server (dipakai juga halaman kunci B2-15).
class DeletionStatusCard extends StatelessWidget {
  const DeletionStatusCard({super.key, required this.status});
  final DeletionStatus status;

  @override
  Widget build(BuildContext context) {
    final (title, detail) = switch (status.state) {
      DeletionState.requested => (
        'Permintaan diterima — belum selesai',
        'Akan diproses otomatis dalam beberapa menit. Selama menunggu, data '
            'akun dikunci dan tidak dapat diubah. Masih dapat dibatalkan '
            'sebelum proses dimulai.',
      ),
      DeletionState.processing => (
        'Sedang dihapus',
        'Proses sudah berjalan dan tidak dapat dibatalkan. Data akun tetap '
            'dikunci sampai selesai.',
      ),
      DeletionState.completed => (
        'Akun telah dihapus',
        'Data akun di server sudah dihapus. Kamu dapat menutup aplikasi.',
      ),
      DeletionState.failed => (
        'Penghapusan terhenti',
        'Sebagian data mungkin sudah terhapus dan akun tetap dikunci. Tim kami '
            'menindaklanjuti; kamu juga dapat mengirim ulang permintaan.',
      ),
      _ => ('Status tidak dikenali', 'Perbarui status atau coba lagi nanti.'),
    };
    final requestedAt = status.requestedAt;
    return Card(
      key: Key('deletion-status-${status.state.name}'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 8),
            Text(detail),
            if (status.requestId != null) ...[
              const SizedBox(height: 8),
              SelectableText('ID permintaan: ${status.requestId}'),
            ],
            if (requestedAt != null)
              Text(
                'Diajukan: '
                '${DateFormat('d MMM yyyy, HH:mm', 'id_ID').format(requestedAt)}',
              ),
          ],
        ),
      ),
    );
  }
}

class _GoogleNotice extends StatelessWidget {
  const _GoogleNotice({required this.result});
  final GoogleAccessResult result;

  @override
  Widget build(BuildContext context) => Text(
    key: Key('deletion-google-${result.name}'),
    googleAccessMessage(result),
  );
}

String googleAccessMessage(GoogleAccessResult result) =>
    result == GoogleAccessResult.revoked
    ? 'Akses Google untuk SIMANJA sudah dicabut.'
    : 'Akses Google untuk SIMANJA belum dapat dicabut dari aplikasi. '
          'Kamu dapat mencabutnya di Akun Google → Keamanan → Aplikasi '
          'pihak ketiga.';

class _Bullet extends StatelessWidget {
  const _Bullet(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 6),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('•  '),
        Expanded(child: Text(text)),
      ],
    ),
  );
}

class _Notice extends StatelessWidget {
  const _Notice({super.key, required this.text, this.action});
  final String text;
  final Widget? action;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(text, textAlign: TextAlign.center),
          if (action != null) ...[const SizedBox(height: 16), action!],
        ],
      ),
    ),
  );
}

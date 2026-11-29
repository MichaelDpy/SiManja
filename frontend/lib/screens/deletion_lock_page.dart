import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../core/deletion_status_controller.dart';
import '../services/account_deletion_service.dart';
import 'account_deletion_page.dart';

/// B2-15: pengganti beranda selama status penghapusan membekukan akun
/// (requested/processing/failed/completed). Tidak menampilkan data akun.
class DeletionLockPage extends StatelessWidget {
  const DeletionLockPage({super.key, required this.controller});
  final DeletionStatusController controller;

  Future<void> _confirmCancel(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Batalkan permintaan?'),
        content: const Text(
          'Akun dan data akan dibuka kembali setelah server mengonfirmasi '
          'pembatalan.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Tidak'),
          ),
          FilledButton(
            key: const Key('lock-cancel-confirm'),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Batalkan permintaan'),
          ),
        ],
      ),
    );
    if (ok == true) await controller.cancel();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final status = controller.status!;
        final state = status.state;
        final completed = state == DeletionState.completed;
        return Scaffold(
          appBar: AppBar(
            title: Text(completed ? 'Akun Dihapus' : 'Penghapusan Akun'),
            automaticallyImplyLeading: false,
          ),
          body: SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  DeletionStatusCard(status: status),
                  if (completed && status.updatedAt != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      key: const Key('lock-completed-at'),
                      'Selesai: ${DateFormat('d MMM yyyy, HH:mm', 'id_ID').format(status.updatedAt!)}',
                    ),
                  ],
                  if (controller.fromCache || controller.error != null) ...[
                    const SizedBox(height: 12),
                    Semantics(
                      liveRegion: true,
                      child: Text(
                        key: const Key('lock-stale'),
                        [
                          'Menampilkan status terakhir yang diketahui.',
                          if (controller.error != null) controller.error!,
                        ].join(' '),
                      ),
                    ),
                  ],
                  const SizedBox(height: 16),
                  if (state.cancellable)
                    OutlinedButton(
                      key: const Key('lock-cancel'),
                      onPressed: controller.busy
                          ? null
                          : () => _confirmCancel(context),
                      child: const Text('Batalkan permintaan'),
                    ),
                  if (state == DeletionState.failed)
                    FilledButton(
                      key: const Key('lock-retry'),
                      onPressed: controller.busy
                          ? null
                          : () =>
                                Navigator.of(context)
                                    .pushNamed('/account-deletion'),
                      child: const Text('Kirim ulang permintaan'),
                    ),
                  if (!completed)
                    TextButton(
                      key: const Key('lock-refresh'),
                      onPressed: controller.loading || controller.busy
                          ? null
                          : controller.refresh,
                      child: Text(
                        controller.loading ? 'Memperbarui…' : 'Perbarui status',
                      ),
                    ),
                  if (completed)
                    FilledButton(
                      key: const Key('lock-done'),
                      onPressed: controller.acknowledgeCompleted,
                      child: const Text('Selesai & keluar'),
                    )
                  else
                    TextButton(
                      key: const Key('lock-sign-out'),
                      onPressed: controller.busy
                          ? null
                          : controller.session.signOut,
                      child: const Text('Keluar'),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

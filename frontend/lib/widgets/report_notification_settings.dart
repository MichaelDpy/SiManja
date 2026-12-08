import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../core/report_schedule.dart';
import '../services/report_notifications.dart';

/// Pengaturan notifikasi laporan di Profil.
class ReportNotificationSettings extends StatefulWidget {
  const ReportNotificationSettings({super.key, required this.notifications});
  final ReportNotifications notifications;

  @override
  State<ReportNotificationSettings> createState() =>
      _ReportNotificationSettingsState();
}

class _ReportNotificationSettingsState
    extends State<ReportNotificationSettings> {
  /// Toggle yang sedang diproses (izin + penjadwalan).
  ReportKind? _busy;

  ReportNotifications get notifications => widget.notifications;

  /// Jam kirim bisa terlewat selagi app di latar: hitung ulang saat kembali.
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onResume: notifications.sync);
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  Future<void> _toggle(ReportKind kind, ReportPref next) async {
    setState(() => _busy = kind);
    await notifications.update(kind, next);
    if (mounted) setState(() => _busy = null);
  }

  static const _days = [
    'Senin',
    'Selasa',
    'Rabu',
    'Kamis',
    'Jumat',
    'Sabtu',
    'Minggu',
  ];
  static const _months = [
    'Jan', 'Feb', 'Mar', 'Apr', 'Mei', 'Jun', //
    'Jul', 'Agu', 'Sep', 'Okt', 'Nov', 'Des',
  ];

  static String _nextLabel(DateTime? at) {
    if (at == null) return 'Belum ada jadwal: periodenya belum ada transaksi';
    String two(int n) => '$n'.padLeft(2, '0');
    return 'Berikutnya: ${_days[at.weekday - 1]}, ${at.day} '
        '${_months[at.month - 1]} ${two(at.hour)}.${two(at.minute)}';
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: notifications,
    builder: (context, _) => Material(
      type: MaterialType.transparency,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final kind in ReportKind.values) ..._rows(context, kind),
          if (notifications.message != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Text(
                notifications.message!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
        ],
      ),
    ),
  );

  List<Widget> _rows(BuildContext context, ReportKind kind) {
    final p = notifications.prefs[kind]!;
    final weekly = kind == ReportKind.weekly;
    final time = TimeOfDay(hour: p.hour, minute: p.minute);
    final cs = Theme.of(context).colorScheme;
    return [
      ListTileTheme.merge(
        // Sejajar dengan _SwitchRow di Profil (ikon 18, jarak 12).
        minLeadingWidth: 18,
        horizontalTitleGap: 12,
        child: SwitchListTile(
          key: Key('report-notif-${kind.name}'),
          contentPadding: const EdgeInsets.symmetric(horizontal: 16),
          secondary: _busy == kind
              ? const SizedBox.square(
                  dimension: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Icon(
                  weekly
                      ? Icons.calendar_view_week_outlined
                      : Icons.calendar_month_outlined,
                  color: cs.onSurfaceVariant,
                  size: 18,
                ),
          title: Text(
            weekly ? 'Laporan Mingguan' : 'Laporan Bulanan',
            style: GoogleFonts.lato(color: cs.onSurface, fontSize: 13),
          ),
          subtitle: Text(
            _busy == kind
                ? 'Memproses…'
                : p.enabled && notifications.unscheduled
                ? 'Belum terjadwal'
                : 'Hanya muncul jika ada transaksi',
            style: GoogleFonts.lato(color: cs.onSurfaceVariant, fontSize: 11),
          ),
          activeThumbColor: cs.primary,
          activeTrackColor: cs.primary.withValues(alpha: 0.4),
          value: p.enabled,
          onChanged: _busy != null
              ? null
              : (v) => _toggle(kind, p.copyWith(enabled: v)),
        ),
      ),
      if (p.enabled)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Wrap(
            spacing: 16,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              DropdownButton<int>(
                value: p.day,
                items: [
                  for (var d = 1; d <= (weekly ? 7 : 28); d++)
                    DropdownMenuItem(
                      value: d,
                      child: Text(weekly ? _days[d - 1] : 'Tanggal $d'),
                    ),
                ],
                onChanged: (d) =>
                    notifications.update(kind, p.copyWith(day: d)),
              ),
              TextButton.icon(
                icon: const Icon(Icons.schedule),
                label: Text('Jam ${time.format(context)}'),
                onPressed: () async {
                  final picked = await showTimePicker(
                    context: context,
                    initialTime: time,
                  );
                  if (picked == null) return;
                  await notifications.update(
                    kind,
                    notifications.prefs[kind]!.copyWith(
                      hour: picked.hour,
                      minute: picked.minute,
                    ),
                  );
                },
              ),
            ],
          ),
        ),
      if (p.enabled &&
          !notifications.unscheduled &&
          notifications.next.containsKey(kind))
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Text(
            _nextLabel(notifications.next[kind]),
            style: GoogleFonts.lato(color: cs.onSurfaceVariant, fontSize: 11),
          ),
        ),
    ];
  }
}

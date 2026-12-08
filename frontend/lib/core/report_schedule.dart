/// Aturan murni jadwal notifikasi laporan; tanpa plugin agar dapat diuji.
enum ReportKind { weekly, monthly }

class ReportPref {
  const ReportPref({
    this.enabled = false,
    required this.day,
    this.hour = 8,
    this.minute = 0,
  });
  final bool enabled;

  /// Mingguan: 1 (Senin) – 7 (Minggu). Bulanan: tanggal 1–28.
  final int day;
  final int hour, minute;

  ReportPref copyWith({bool? enabled, int? day, int? hour, int? minute}) =>
      ReportPref(
        enabled: enabled ?? this.enabled,
        day: day ?? this.day,
        hour: hour ?? this.hour,
        minute: minute ?? this.minute,
      );
}

/// Waktu lokal berikutnya yang benar-benar setelah [now].
DateTime nextFire(ReportKind kind, ReportPref p, DateTime now) {
  DateTime at(int month, int day) =>
      DateTime(now.year, month, day, p.hour, p.minute);
  if (kind == ReportKind.weekly) {
    final day = now.day + (p.day - now.weekday) % 7;
    final next = at(now.month, day);
    return next.isAfter(now) ? next : at(now.month, day + 7);
  }
  final next = at(now.month, p.day);
  return next.isAfter(now) ? next : at(now.month + 1, p.day);
}

/// Mingguan melaporkan 7 hari sebelum hari kirim plus hari kirim itu sendiri
/// (transaksi hari ini ikut dihitung); bulanan melaporkan bulan kalender
/// sebelumnya. [dates] adalah tanggal kalender transaksi.
bool hasTransactionsFor(
  ReportKind kind,
  DateTime fire,
  Iterable<DateTime> dates,
) {
  final weekly = kind == ReportKind.weekly;
  final start = weekly
      ? DateTime.utc(fire.year, fire.month, fire.day - 7)
      : DateTime.utc(fire.year, fire.month - 1);
  final end = weekly
      ? DateTime.utc(fire.year, fire.month, fire.day + 1)
      : DateTime.utc(fire.year, fire.month);
  return dates.any((d) {
    final day = DateTime.utc(d.year, d.month, d.day);
    return !day.isBefore(start) && day.isBefore(end);
  });
}

/// Dua kejadian berikutnya, hanya yang periodenya berisi transaksi. Dua, agar
/// transaksi yang dicatat tepat sebelum jam kirim tidak kehilangan laporannya.
List<DateTime> plannedFires(
  ReportKind kind,
  ReportPref p,
  DateTime now,
  Iterable<DateTime> dates,
) {
  if (!p.enabled) return const [];
  final first = nextFire(kind, p, now);
  return [
    first,
    nextFire(kind, p, first),
  ].where((fire) => hasTransactionsFor(kind, fire, dates)).toList();
}

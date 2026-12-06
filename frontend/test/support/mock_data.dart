import 'package:simanja/models/transaction_model.dart';
export 'package:simanja/models/transaction_model.dart' show TransactionModel;
import 'package:simanja/core/app_state.dart';

// Fixture khusus tes. Bukan data produksi.

class DemoUser {
  final String name;
  final String email;
  final String phone;
  final String address;
  final String city;
  final String job;
  final double monthlyIncome;

  const DemoUser({
    required this.name,
    required this.email,
    required this.phone,
    required this.address,
    required this.city,
    required this.job,
    required this.monthlyIncome,
  });
}

class MockData {
  MockData._();

  static const DemoUser dummyUser = DemoUser(
    name: 'Budi Santoso',
    email: 'budi@demo.simanja',
    phone: '+62 812-3456-7890',
    address: 'Jl. Merdeka No. 10',
    city: 'Jakarta',
    job: 'Software Engineer',
    monthlyIncome: 10_000_000,
  );

  static final DateTime demoAnchor = DateTime(2026, 11, 1);

  /// Transaksi contoh bertanggal relatif terhadap [demoAnchor].
  ///
  /// Mencakup 6 bulan (Jun–Nov 2026) dengan bulan tanpa transaksi
  /// sengaja dibiarkan kosong untuk menguji seri bulanan nol.
  static List<TransactionModel> get transactions {
    final a = demoAnchor; // Nov 2026
    return [
      // ── Nov 2026 ─────────────────────────────────────────────────
      TransactionModel(
        id: 'TRX001',
        category: 'Gaji',
        description: 'Gaji Bulan November',
        amount: 8_500_000,
        isIncome: true,
        date: DateTime(a.year, a.month, 1),
      ),
      TransactionModel(
        id: 'TRX002',
        category: 'Makan & Minum',
        description: 'Belanja Bulanan',
        amount: 1_200_000,
        isIncome: false,
        date: DateTime(a.year, a.month, 3),
      ),
      TransactionModel(
        id: 'TRX003',
        category: 'Transportasi',
        description: 'Bensin & Parkir',
        amount: 450_000,
        isIncome: false,
        date: DateTime(a.year, a.month, 5),
      ),
      TransactionModel(
        id: 'TRX004',
        category: 'Tagihan',
        description: 'Listrik & Internet',
        amount: 780_000,
        isIncome: false,
        date: DateTime(a.year, a.month, 7),
      ),
      TransactionModel(
        id: 'TRX005',
        category: 'Kesehatan',
        description: 'Apotek & Vitamin',
        amount: 320_000,
        isIncome: false,
        date: DateTime(a.year, a.month, 9),
      ),
      TransactionModel(
        id: 'TRX006',
        category: 'Investasi',
        description: 'Top-up Reksa Dana',
        amount: 2_000_000,
        isIncome: false,
        date: DateTime(a.year, a.month, 10),
      ),
      TransactionModel(
        id: 'TRX007',
        category: 'Hiburan',
        description: 'Streaming & Game',
        amount: 250_000,
        isIncome: false,
        date: DateTime(a.year, a.month, 12),
      ),
      TransactionModel(
        id: 'TRX008',
        category: 'Transfer Masuk',
        description: 'Bayar Hutang Teman',
        amount: 500_000,
        isIncome: true,
        date: DateTime(a.year, a.month, 13),
      ),
      TransactionModel(
        id: 'TRX009',
        category: 'Pendidikan',
        description: 'Kursus Online',
        amount: 650_000,
        isIncome: false,
        date: DateTime(a.year, a.month, 14),
      ),
      TransactionModel(
        id: 'TRX010',
        category: 'Belanja',
        description: 'Pakaian & Aksesori',
        amount: 890_000,
        isIncome: false,
        date: DateTime(a.year, a.month, 14),
      ),
      // ── Okt 2026 ─────────────────────────────────────────────────
      TransactionModel(
        id: 'TRX011',
        category: 'Gaji',
        description: 'Gaji Bulan Oktober',
        amount: 8_500_000,
        isIncome: true,
        date: DateTime(a.year, a.month - 1, 1),
      ),
      TransactionModel(
        id: 'TRX012',
        category: 'Makan & Minum',
        description: 'Makan Siang Kantor',
        amount: 950_000,
        isIncome: false,
        date: DateTime(a.year, a.month - 1, 15),
      ),
      TransactionModel(
        id: 'TRX013',
        category: 'Tagihan',
        description: 'Pulsa & Internet',
        amount: 200_000,
        isIncome: false,
        date: DateTime(a.year, a.month - 1, 20),
      ),
      // ── Sep 2026 ─────────────────────────────────────────────────
      TransactionModel(
        id: 'TRX014',
        category: 'Gaji',
        description: 'Gaji Bulan September',
        amount: 8_500_000,
        isIncome: true,
        date: DateTime(a.year, a.month - 2, 1),
      ),
      TransactionModel(
        id: 'TRX015',
        category: 'Belanja',
        description: 'Elektronik',
        amount: 3_500_000,
        isIncome: false,
        date: DateTime(a.year, a.month - 2, 10),
      ),
      // Agu 2026 sengaja kosong untuk tes seri nol
      // ── Jul 2026 ─────────────────────────────────────────────────
      TransactionModel(
        id: 'TRX016',
        category: 'Gaji',
        description: 'Gaji Bulan Juli',
        amount: 8_500_000,
        isIncome: true,
        date: DateTime(a.year, a.month - 4, 1),
      ),
      TransactionModel(
        id: 'TRX017',
        category: 'Transfer Masuk',
        description: 'Bonus Proyek',
        amount: 2_000_000,
        isIncome: true,
        date: DateTime(a.year, a.month - 4, 15),
      ),
      TransactionModel(
        id: 'TRX018',
        category: 'Hiburan',
        description: 'Liburan',
        amount: 4_000_000,
        isIncome: false,
        date: DateTime(a.year, a.month - 4, 20),
      ),
      // ── Jun 2026 ─────────────────────────────────────────────────
      TransactionModel(
        id: 'TRX019',
        category: 'Gaji',
        description: 'Gaji Bulan Juni',
        amount: 8_500_000,
        isIncome: true,
        date: DateTime(a.year, a.month - 5, 1),
      ),
      TransactionModel(
        id: 'TRX020',
        category: 'Investasi',
        description: 'Beli Saham',
        amount: 5_000_000,
        isIncome: false,
        date: DateTime(a.year, a.month - 5, 5),
      ),
    ];
  }
}

/// Reset AppState (kosong) lalu isi dengan fixture transaksi.
Future<void> resetWithFixture() async {
  AppState.instance.reset();
  for (final t in MockData.transactions) {
    await AppState.instance.addTransaction(t);
  }
}

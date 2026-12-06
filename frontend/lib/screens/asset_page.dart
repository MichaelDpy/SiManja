import 'package:flutter/material.dart';

import '../widgets/app_widgets.dart';
import '../core/mock_data.dart';

/// Utilitas perhitungan dan filter untuk halaman Aset SIMANJA.
///
/// Logika murni agar dapat diuji secara terisolasi tanpa dependensi UI.
class AssetCalculator {
  AssetCalculator._();

  /// Hitung total nilai aset dari daftar [items]. Tangani daftar kosong.
  static double calculateTotal(List<AssetModel> items) {
    if (items.isEmpty) return 0.0;
    return items.fold<double>(0.0, (sum, a) => sum + a.value);
  }

  /// Hitung persentase nilai [value] dari [total].
  ///
  /// Kembalikan 0.0 bila [total] <= 0 atau [value] <= 0 (mencegah NaN / Infinity).
  static double calculatePercentage(double value, double total) {
    if (total <= 0 || value <= 0) return 0.0;
    return (value / total) * 100.0;
  }

  /// Filter daftar aset berdasarkan [category].
  ///
  /// Jika [category] bernilai null, kosong, atau 'Semua', kembalikan seluruh aset.
  static List<AssetModel> filterByCategory(
    List<AssetModel> items,
    String? category,
  ) {
    if (category == null || category.isEmpty || category == 'Semua') {
      return List<AssetModel>.unmodifiable(items);
    }
    return items.where((a) => a.name == category).toList();
  }

  /// Dapatkan label judul cakupan total yang menjelaskan filter aktif.
  static String getScopeLabel(String? category) {
    if (category == null || category.isEmpty || category == 'Semua') {
      return 'Total Nilai Aset (Semua Kategori)';
    }
    return 'Total Nilai Aset ($category)';
  }

  /// Dapatkan teks subjudul cakupan.
  static String getScopeSubtitle(int count, String? category) {
    if (category == null || category.isEmpty || category == 'Semua') {
      return 'Mencakup $count kategori aset';
    }
    return 'Kategori: $category • $count aset';
  }
}


/// Halaman Aset. Belum ada sumber data aset nyata, jadi hanya empty state.
/// Saat fitur aset tersedia, ganti [AppEmptyState] dengan total/chart/daftar
/// yang memakai [AssetCalculator].
class AssetPage extends StatelessWidget {
  const AssetPage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Ringkasan Aset')),
      body: const SafeArea(
        child: AppEmptyState(
          icon: Icons.account_balance_wallet_outlined,
          title: 'Belum ada aset',
          description: 'Fitur pencatatan aset belum tersedia.',
        ),
      ),
    );
  }
}

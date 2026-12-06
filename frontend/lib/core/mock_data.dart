import 'package:flutter/material.dart';

// Re-export agar import lama (import '../core/mock_data.dart') tetap valid.
export '../models/transaction_model.dart' show TransactionModel, CategoryMeta;

// ── Model lokal (tanpa data contoh) ───────────────────────────────────────

class AccountModel {
  final String name;
  final String subtitle;
  final double balance;
  final IconData icon;
  final Color color;

  const AccountModel({
    required this.name,
    required this.subtitle,
    required this.balance,
    required this.icon,
    required this.color,
  });
}

class AssetModel {
  final String name;
  final double value;
  final double percentage;
  final Color color;

  const AssetModel({
    required this.name,
    required this.value,
    required this.percentage,
    required this.color,
  });
}

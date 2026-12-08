import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

/// Pemisah "atau" + tombol Google, dipakai halaman Masuk dan Daftar.
/// Selalu tampil: bila belum dikonfigurasi, nonaktif + alasan.
class GoogleAuthSection extends StatelessWidget {
  const GoogleAuthSection({
    super.key,
    required this.buttonKey,
    required this.label,
    required this.loading,
    required this.available,
    required this.onPressed,
  });

  final Key buttonKey;
  final String label;
  final bool loading;
  final bool available;

  /// Null saat halaman sedang memproses.
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const SizedBox(height: 16),
      Row(
        children: [
          const Expanded(child: Divider()),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Text('atau', style: GoogleFonts.lato(fontSize: 12)),
          ),
          const Expanded(child: Divider()),
        ],
      ),
      const SizedBox(height: 16),
      OutlinedButton.icon(
        key: buttonKey,
        onPressed: available ? onPressed : null,
        style: OutlinedButton.styleFrom(
          padding: const EdgeInsets.symmetric(vertical: 14),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
        ),
        icon: loading
            ? const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : const Icon(Icons.g_mobiledata, size: 28),
        label: Text(loading ? 'Menghubungkan ke Google…' : label),
      ),
      if (!available) ...[
        const SizedBox(height: 8),
        Text(
          'Login Google belum dikonfigurasi di aplikasi ini.',
          textAlign: TextAlign.center,
          style: GoogleFonts.lato(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
            fontSize: 12,
          ),
        ),
      ],
    ],
  );
}

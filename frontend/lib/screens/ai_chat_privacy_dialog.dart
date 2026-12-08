import 'package:flutter/material.dart';

import '../models/ai_chat_privacy.dart';
import '../services/ai_chat_controller.dart';

enum AiChatPrivacyChoice { accept, withdraw }

class AiChatPrivacyDialog extends StatefulWidget {
  const AiChatPrivacyDialog({super.key, required this.chat});
  final AiChatController chat;
  @override
  State<AiChatPrivacyDialog> createState() => _AiChatPrivacyDialogState();
}

class _AiChatPrivacyDialogState extends State<AiChatPrivacyDialog> {
  late final _conversation = widget.chat.conversationId;
  late final AiChatDisclosure? _disclosure = widget.chat.disclosure;
  bool _checked = false;
  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: widget.chat,
    builder: (context, _) {
      final chat = widget.chat;
      final current = chat.authorized && chat.conversationId == _conversation;
      final ready =
          current &&
          chat.configured &&
          _disclosure?.matches(chat.disclosure) == true;
      return AlertDialog(
        backgroundColor: Theme.of(context).colorScheme.surface,
        elevation: 0,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Text('Privasi asisten'),
        scrollable: true,
        content: !current
            ? const Text(
                'Sesi atau percakapan berubah. Tutup jendela ini untuk melanjutkan.',
              )
            : Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Asisten membantu penggunaan SIMANJA. Jawaban AI dapat salah; periksa kembali. '
                    'Asisten tidak melakukan transaksi dan bukan penasihat keuangan.',
                  ),
                  const SizedBox(height: 12),
                  const Text(
                    'Jika kamu setuju, data yang dirinci di bawah dikirim ke Google. '
                    'Profil dan transaksi tidak diambil otomatis. '
                    'Jangan masukkan kata sandi, token, nomor rekening, atau data pribadi yang tidak diperlukan.',
                  ),
                  const SizedBox(height: 12),
                  const Text(
                    'Riwayat di perangkat hanya ada sementara di halaman ini. '
                    'Mencabut persetujuan menghapus percakapan lokal dan menghentikan penantian. '
                    'Data yang sudah terkirim tidak otomatis terhapus dari layanan.',
                  ),
                  const SizedBox(height: 12),
                  if (ready && !chat.hasConsent && !_checked) ...[
                    Text(
                      'Gulir ke bawah dan centang persetujuan untuk melanjutkan.',
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        color: Theme.of(context).colorScheme.primary,
                      ),
                    ),
                    const SizedBox(height: 12),
                  ],
                  if (ready) ...[
                    Text(
                      'Provider: ${_disclosure!.provider}\nModel: ${_disclosure.model}',
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Pemrosesan: ${_disclosure.processing}\nRetensi: ${_disclosure.retention}',
                    ),
                    const SizedBox(height: 8),
                    Text('Pelaporan: ${_disclosure.reportHandling}'),
                    const SizedBox(height: 8),
                    Text('Versi informasi: ${_disclosure.version}'),
                    if (!chat.hasConsent)
                      CheckboxListTile(
                        contentPadding: EdgeInsets.zero,
                        controlAffinity: ListTileControlAffinity.leading,
                        value: _checked,
                        onChanged: (value) =>
                            setState(() => _checked = value ?? false),
                        title: const Text(
                          'Saya memahami dan menyetujui pengiriman tersebut untuk sesi ini.',
                        ),
                      ),
                  ] else
                    const Text(
                      'Provider, model, atau informasi pemrosesan belum lengkap. '
                      'Persetujuan dan pengiriman belum tersedia.',
                    ),
                ],
              ),
        actions: [
          TextButton(
            style: TextButton.styleFrom(
              foregroundColor: Theme.of(context).colorScheme.onSurface,
            ),
            onPressed: () => Navigator.pop(context),
            child: const Text('Tutup'),
          ),
          if (current && chat.hasConsent)
            TextButton(
              style: TextButton.styleFrom(
                foregroundColor: Theme.of(context).colorScheme.onSurface,
              ),
              onPressed: () =>
                  Navigator.pop(context, AiChatPrivacyChoice.withdraw),
              child: const Text('Cabut persetujuan'),
            ),
          if (ready && !chat.hasConsent)
            FilledButton(
              onPressed: _checked
                  ? () => Navigator.pop(context, AiChatPrivacyChoice.accept)
                  : null,
              child: const Text('Setuju untuk sesi ini'),
            ),
        ],
      );
    },
  );
}

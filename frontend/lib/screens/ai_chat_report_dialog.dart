import 'package:flutter/material.dart';

import '../models/ai_chat_privacy.dart';
import '../services/ai_chat_controller.dart';

class AiChatReportDialog extends StatefulWidget {
  const AiChatReportDialog({
    super.key,
    required this.chat,
    required this.responseId,
  });
  final AiChatController chat;
  final String responseId;
  @override
  State<AiChatReportDialog> createState() => _AiChatReportDialogState();
}

class _AiChatReportDialogState extends State<AiChatReportDialog> {
  late final _conversation = widget.chat.conversationId;
  AiChatReportReason? _reason;
  bool _includeAnswer = false;
  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: widget.chat,
    builder: (context, _) {
      final chat = widget.chat;
      final current =
          chat.authorized &&
          chat.hasConsent &&
          chat.conversationId == _conversation;
      final status = current
          ? chat.reportStatus(widget.responseId)
          : AiChatReportStatus.idle;
      final pending = status == AiChatReportStatus.pending;
      final sent = status == AiChatReportStatus.sent;
      return AlertDialog(
        backgroundColor: Theme.of(context).colorScheme.surface,
        elevation: 0,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Text('Laporkan jawaban'),
        scrollable: true,
        content: !current
            ? const Text(
                'Sesi atau percakapan berubah. Laporan tidak dapat dilanjutkan di jendela ini.',
              )
            : Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(chat.disclosure!.reportHandling),
                  const SizedBox(height: 12),
                  const Text(
                    'Laporan menyertakan kategori dan ID permintaan/jawaban. '
                    'Pesan Anda, profil, dan seluruh riwayat tidak disertakan.',
                  ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<AiChatReportReason>(
                    key: const Key('ai-chat-report-reason'),
                    isExpanded: true,
                    initialValue: _reason,
                    decoration: const InputDecoration(
                      labelText: 'Kategori laporan',
                    ),
                    items: [
                      for (final reason in AiChatReportReason.values)
                        DropdownMenuItem(
                          value: reason,
                          child: Text(aiChatReportReasonLabel(reason)),
                        ),
                    ],
                    onChanged: pending || sent
                        ? null
                        : (value) => setState(() => _reason = value),
                  ),
                  CheckboxListTile(
                    key: const Key('ai-chat-report-include-answer'),
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    value: _includeAnswer,
                    onChanged: pending || sent
                        ? null
                        : (value) =>
                              setState(() => _includeAnswer = value ?? false),
                    title: const Text('Sertakan isi jawaban ini'),
                    subtitle: Text(
                      'Opsional. Jawaban dapat mengandung data pribadi; kirim hanya jika Anda setuju.',
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  if (!chat.reportsAvailable)
                    const Text(
                      'Layanan laporan belum tersedia. Laporan belum dikirim.',
                    ),
                  if (pending)
                    Semantics(
                      liveRegion: true,
                      child: const Text('Mengirim laporan…'),
                    ),
                  if (sent)
                    Semantics(
                      liveRegion: true,
                      child: const Text(
                        'Laporan diterima layanan. Tindak lanjut belum dipastikan.',
                      ),
                    ),
                  if (chat.reportError(widget.responseId)
                      case final String error)
                    Semantics(liveRegion: true, child: Text(error)),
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
          if (current && !sent)
            FilledButton(
              onPressed: _reason != null && chat.canReport(widget.responseId)
                  ? () {
                      chat.report(
                        widget.responseId,
                        reason: _reason,
                        includeAnswer: _includeAnswer,
                      );
                    }
                  : null,
              child: Text(
                pending
                    ? 'Mengirim…'
                    : status == AiChatReportStatus.failed
                    ? 'Coba kirim lagi'
                    : 'Kirim laporan',
              ),
            ),
        ],
      );
    },
  );
}

/// Supplied by a reviewed adapter; never inferred from a provider brand.
/// Nonempty fields are a technical prerequisite, not proof of policy approval.
class AiChatDisclosure {
  const AiChatDisclosure({
    required this.version,
    required this.provider,
    required this.model,
    required this.processing,
    required this.retention,
    required this.reportHandling,
  });
  final String version;
  final String provider;
  final String model;
  final String processing;
  final String retention;
  final String reportHandling;

  bool get isComplete => [
    version,
    provider,
    model,
    processing,
    retention,
    reportHandling,
  ].every((value) => value.trim().isNotEmpty && value.length <= 2000);

  bool matches(AiChatDisclosure? other) =>
      other != null &&
      version == other.version &&
      provider == other.provider &&
      model == other.model &&
      processing == other.processing &&
      retention == other.retention &&
      reportHandling == other.reportHandling;
}

enum AiChatReportReason { inaccurate, unsafe, privacy, other }

String aiChatReportReasonLabel(AiChatReportReason reason) => switch (reason) {
  AiChatReportReason.inaccurate => 'Informasi tidak akurat',
  AiChatReportReason.unsafe => 'Konten berbahaya atau tidak pantas',
  AiChatReportReason.privacy => 'Masalah privasi',
  AiChatReportReason.other => 'Masalah lain',
};

/// No prompt, history, profile or UID. Answer text is opt-in for this report.
class AiChatReport {
  const AiChatReport({
    required this.reportId,
    required this.conversationId,
    required this.requestId,
    required this.responseId,
    required this.disclosureVersion,
    required this.reason,
    this.answer,
  });
  final String reportId;
  final String conversationId;
  final String requestId;
  final String responseId;
  final String disclosureVersion;
  final AiChatReportReason reason;
  final String? answer;
}

class AiChatReportReceipt {
  const AiChatReportReceipt({required this.reportId});
  final String reportId;
}

enum AiChatReportStatus { idle, pending, failed, sent }

/// Satu-satunya sumber teks pengungkapan data; dipakai dialog persetujuan
/// (lewat gateway) dan halaman Privasi agar tidak bisa menyimpang.
const aiChatModelLabel = 'model Gemini Flash yang dipakai saat ini';
const aiChatProcessingText =
    'Yang dikirim lewat server SIMANJA ke Google: pesan yang kamu tulis, '
    'maksimal 6 pesan terakhir percakapan ini (termasuk jawaban asisten), dan '
    'satu instruksi sistem tetap dari SIMANJA. Profil dan transaksimu tidak '
    'dikirim. Batas pemakaian: 20 pesan per pengguna per hari, reset tengah '
    'malam WIB. Mencoba lagi setelah gagal bisa memakai jatah harian.';

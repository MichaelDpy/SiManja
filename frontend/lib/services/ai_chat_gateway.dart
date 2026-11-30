import '../models/ai_chat_message.dart';
import '../models/ai_chat_privacy.dart';

enum AiChatFailure {
  unavailable,
  network,
  timeout,
  invalidResponse,
  outputTooLong,
  cancelled,
  unknown,
  consentRequired,
  unauthenticated,
  forbidden,
  rateLimited,
}

class AiChatException implements Exception {
  const AiChatException(this.kind);
  final AiChatFailure kind;
}

abstract interface class AiChatGateway {
  bool get isAvailable;
  AiChatDisclosure? get disclosure;
  bool get reportsAvailable;
  Future<AiChatReply> reply(AiChatRequest request);
  Future<AiChatReportReceipt> report(AiChatReport report);
}

/// Honest production default. Never fabricates an answer or opens a connection.
class UnavailableAiChatGateway implements AiChatGateway {
  const UnavailableAiChatGateway();
  @override
  bool get isAvailable => false;
  @override
  AiChatDisclosure? get disclosure => null;
  @override
  bool get reportsAvailable => false;
  @override
  Future<AiChatReply> reply(AiChatRequest request) async =>
      throw const AiChatException(AiChatFailure.unavailable);
  @override
  Future<AiChatReportReceipt> report(AiChatReport report) async =>
      throw const AiChatException(AiChatFailure.unavailable);
}

String aiChatErrorMessage(AiChatFailure failure) => switch (failure) {
  AiChatFailure.unavailable =>
    'Asisten AI belum terhubung. Pesan belum dapat dikirim.',
  AiChatFailure.network =>
    'Koneksi bermasalah. Draft tetap tersedia; coba lagi saat terhubung.',
  AiChatFailure.timeout =>
    'Jawaban belum diterima. Draft tetap tersedia; Anda dapat mencoba lagi.',
  AiChatFailure.invalidResponse =>
    'Jawaban belum dapat ditampilkan. Coba kirim ulang pesan.',
  AiChatFailure.outputTooLong =>
    'Jawaban terlalu panjang. Coba pertanyaan yang lebih ringkas.',
  AiChatFailure.cancelled =>
    'Permintaan tidak dilanjutkan. Draft tetap tersedia.',
  AiChatFailure.unknown =>
    'Pesan belum dapat diproses. Draft tetap tersedia; coba lagi.',
  AiChatFailure.consentRequired =>
    'Tinjau privasi dan berikan persetujuan sebelum mengirim.',
  AiChatFailure.unauthenticated =>
    'Sesi perlu diperiksa kembali. Silakan masuk ulang.',
  AiChatFailure.forbidden => 'Akses asisten belum diizinkan untuk akun ini.',
  AiChatFailure.rateLimited =>
    'Batas penggunaan tercapai. Tunggu sebelum mencoba lagi.',
};

import '../models/ai_chat_message.dart';

enum AiChatFailure {
  unavailable,
  network,
  timeout,
  invalidResponse,
  outputTooLong,
  cancelled,
  unknown,
}

class AiChatException implements Exception {
  const AiChatException(this.kind);
  final AiChatFailure kind;
}

abstract interface class AiChatGateway {
  bool get isAvailable;
  Future<String> reply(AiChatRequest request);
}

/// Honest production default. Never fabricates an answer or opens a connection.
class UnavailableAiChatGateway implements AiChatGateway {
  const UnavailableAiChatGateway();
  @override
  bool get isAvailable => false;
  @override
  Future<String> reply(AiChatRequest request) async =>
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
};

import 'package:cloud_functions/cloud_functions.dart';

import '../core/firebase_bootstrap.dart';
import '../models/ai_chat_message.dart';
import '../models/ai_chat_privacy.dart';
import 'ai_chat_gateway.dart';

typedef AiChatCall = Future<Map<String, dynamic>> Function(
  Map<String, dynamic> data,
);

/// Memanggil Cloud Function `sendAiChatMessage`. Tanpa kunci AI di klien;
/// hanya prompt + history yang dikirim (bukan profil/transaksi).
class CloudAiChatGateway implements AiChatGateway {
  CloudAiChatGateway({
    required AiChatCall call,
    required this.disclosure,
    this.available = true,
  }) : _call = call; // ignore: prefer_initializing_formals

  /// Produksi: [functions] dari `FirebaseBootstrap.functions`.
  factory CloudAiChatGateway.functions(
    FirebaseFunctions functions, {
    required AiChatDisclosure disclosure,
  }) {
    final callable = functions.httpsCallable(
      'sendAiChatMessage',
      options: HttpsCallableOptions(timeout: const Duration(seconds: 45)),
    );
    return CloudAiChatGateway(
      disclosure: disclosure,
      call: (data) async {
        final r = await callable.call<Object?>(data);
        final d = r.data;
        if (d is! Map) {
          throw const AiChatException(AiChatFailure.invalidResponse);
        }
        return Map<String, dynamic>.from(d);
      },
    );
  }

  static const maxPrompt = 1000;
  static const maxHistory = 6;

  final AiChatCall _call;
  final bool available;
  @override
  final AiChatDisclosure disclosure;
  @override
  bool get isAvailable => available;
  @override
  bool get reportsAvailable => false;

  @override
  Future<AiChatReply> reply(AiChatRequest request) async {
    if (!available) throw const AiChatException(AiChatFailure.unavailable);
    final prompt = request.prompt.trim();
    if (prompt.isEmpty || prompt.length > maxPrompt) {
      throw const AiChatException(AiChatFailure.invalidRequest);
    }
    final history = request.history.length > maxHistory
        ? request.history.sublist(request.history.length - maxHistory)
        : request.history;
    final Map<String, dynamic> out;
    try {
      out = await _call({
        'requestId': request.requestId,
        'conversationId': request.conversationId,
        'prompt': prompt,
        'disclosureVersion': request.disclosureVersion,
        'history': [
          for (final m in history)
            {
              'role': m.role == AiChatRole.user ? 'user' : 'assistant',
              'text': m.text,
            },
        ],
      });
    } on FirebaseFunctionsException catch (e) {
      throw _map(e);
    }
    final text = out['text'], id = out['responseId'];
    if (text is! String ||
        id is! String ||
        out['requestId'] is! String ||
        out['conversationId'] is! String) {
      throw const AiChatException(AiChatFailure.invalidResponse);
    }
    return AiChatReply(
      requestId: out['requestId'] as String,
      conversationId: out['conversationId'] as String,
      responseId: id,
      text: text,
    );
  }

  AiChatException _map(FirebaseFunctionsException e) => switch (e.code) {
    'unauthenticated' => const AiChatException(AiChatFailure.unauthenticated),
    'permission-denied' => const AiChatException(AiChatFailure.forbidden),
    'invalid-argument' => const AiChatException(AiChatFailure.invalidRequest),
    'resource-exhausted' => AiChatException(
      AiChatFailure.rateLimited,
      resetAt: _resetAt(e.details),
    ),
    'unavailable' => const AiChatException(AiChatFailure.unavailable),
    'deadline-exceeded' => const AiChatException(AiChatFailure.timeout),
    _ => const AiChatException(AiChatFailure.unknown),
  };

  DateTime? _resetAt(Object? details) {
    final v = details is Map ? details['resetAt'] : null;
    return v is num ? DateTime.fromMillisecondsSinceEpoch(v.toInt()) : null;
  }

  @override
  Future<AiChatReportReceipt> report(AiChatReport report) async =>
      throw const AiChatException(AiChatFailure.unavailable);
}

/// Gateway produksi; jatuh ke "belum terhubung" bila Firebase belum siap.
/// Naikkan `version` tiap isi disclosure berubah; persetujuan lama jadi tak berlaku.
AiChatGateway productionAiChatGateway() {
  try {
    return CloudAiChatGateway.functions(
      FirebaseBootstrap.functions,
      disclosure: const AiChatDisclosure(
        version: 'v3',
        provider: 'Google (Gemini API)',
        model: aiChatModelLabel,
        processing: aiChatProcessingText,
        retention:
            'Pesan diproses oleh layanan Google dan tunduk pada kebijakan Google; berapa lama Google menyimpannya tidak kami kontrol dan tidak bisa kami jamin. Di perangkat, riwayat chat hanya sementara selama halaman chat terbuka.',
        reportHandling: 'Pelaporan jawaban belum tersedia.',
      ),
    );
  } catch (_) {
    return const UnavailableAiChatGateway();
  }
}

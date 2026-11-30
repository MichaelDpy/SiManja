enum AiChatRole { user, assistant }

class AiChatMessage {
  const AiChatMessage({
    required this.id,
    required this.role,
    required this.text,
  });
  final String id;
  final AiChatRole role;
  final String text;
}

/// Provisional C13 UI contract. Contains no UID, profile or financial records.
/// Auth/provider/consent/transport contracts are finalized in C14/C15.
class AiChatRequest {
  AiChatRequest({
    required this.requestId,
    required this.conversationId,
    required this.prompt,
    required List<AiChatMessage> history,
  }) : history = List.unmodifiable(history);

  final String requestId;
  final String conversationId;
  final String prompt;
  final List<AiChatMessage> history;
}

enum AiChatRole { user, assistant }

class AiChatMessage {
  const AiChatMessage({
    required this.id,
    required this.role,
    required this.text,
    this.requestId,
  });
  final String id;
  final AiChatRole role;
  final String text;
  final String? requestId;
}

/// R-AI client contract. Server authorization/transport belong to C15/C16.
class AiChatRequest {
  AiChatRequest({
    required this.requestId,
    required this.conversationId,
    required this.prompt,
    required this.disclosureVersion,
    required List<AiChatMessage> history,
  }) : history = List.unmodifiable(history);

  final String requestId;
  final String conversationId;
  final String prompt;
  final String disclosureVersion;
  final List<AiChatMessage> history;
}

class AiChatReply {
  const AiChatReply({
    required this.requestId,
    required this.conversationId,
    required this.responseId,
    required this.text,
  });
  final String requestId;
  final String conversationId;
  final String responseId;
  final String text;
}

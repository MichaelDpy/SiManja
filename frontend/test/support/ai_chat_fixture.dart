import 'dart:async';

import 'package:simanja/core/app_state.dart';
import 'package:simanja/core/session_controller.dart';
import 'package:simanja/models/ai_chat_message.dart';
import 'package:simanja/models/ai_chat_privacy.dart';
import 'package:simanja/services/ai_chat_gateway.dart';
import 'package:simanja/services/auth_service.dart';

import 'session_auth.dart';

/// Test-only gateway. Never installed in application routes or production code.
class ControlledAiChatGateway implements AiChatGateway {
  ControlledAiChatGateway({this.isAvailable = true});
  @override
  bool isAvailable;
  static const fixtureDisclosure = AiChatDisclosure(
    version: 'fixture-v1',
    provider: 'Fixture AI (hanya tes)',
    model: 'fixture-model',
    processing:
        'Simulasi lokal tanpa jaringan; bukan informasi provider nyata.',
    retention: 'Hanya RAM fixture selama tes.',
    reportHandling: 'Fixture tes menerima laporan; tidak ada operator nyata.',
  );
  @override
  AiChatDisclosure? disclosure = fixtureDisclosure;
  @override
  bool reportsAvailable = true;
  final requests = <AiChatRequest>[];
  final replies = <Completer<AiChatReply>>[];
  final reports = <AiChatReport>[];
  final reportReplies = <Completer<AiChatReportReceipt>>[];
  @override
  Future<AiChatReply> reply(AiChatRequest request) {
    requests.add(request);
    final reply = Completer<AiChatReply>();
    replies.add(reply);
    return reply.future;
  }

  void answer(int index, String text) => replies[index].complete(
    AiChatReply(
      requestId: requests[index].requestId,
      conversationId: requests[index].conversationId,
      responseId: 'fixture-answer-$index',
      text: text,
    ),
  );
  void fail(int index, Object error) => replies[index].completeError(error);
  @override
  Future<AiChatReportReceipt> report(AiChatReport request) {
    reports.add(request);
    final reply = Completer<AiChatReportReceipt>();
    reportReplies.add(reply);
    return reply.future;
  }

  void acceptReport(int index) => reportReplies[index].complete(
    AiChatReportReceipt(reportId: reports[index].reportId),
  );
  void failReport(int index, Object error) =>
      reportReplies[index].completeError(error);
  void finish() {
    for (final reply in replies) {
      if (!reply.isCompleted) {
        reply.completeError(const AiChatException(AiChatFailure.cancelled));
      }
    }
    for (final reply in reportReplies) {
      if (!reply.isCompleted) {
        reply.completeError(const AiChatException(AiChatFailure.cancelled));
      }
    }
  }
}

class ChatSessionFixture {
  ChatSessionFixture() {
    auth = SessionAuth(currentUser: userA);
    state = AppState.forTesting();
    session = SessionController(auth, state: state);
  }
  static const userA = SessionUser('chat-owner-A', 'a@example.test');
  static const userB = SessionUser('chat-owner-B', 'b@example.test');
  late final SessionAuth auth;
  late final AppState state;
  late final SessionController session;

  Future<void> close() async {
    session.dispose();
    await auth.events.close();
    state.dispose();
  }
}

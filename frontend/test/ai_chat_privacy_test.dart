import 'package:flutter_test/flutter_test.dart';
import 'package:simanja/models/ai_chat_message.dart';
import 'package:simanja/models/ai_chat_privacy.dart';
import 'package:simanja/services/ai_chat_controller.dart';
import 'package:simanja/services/ai_chat_gateway.dart';

import 'support/ai_chat_fixture.dart';

void main() {
  late ChatSessionFixture fixture;
  late ControlledAiChatGateway gateway;
  late AiChatController chat;
  Future<void> tick() => Future<void>.delayed(Duration.zero);
  setUp(() async {
    AiChatController.retryCooldown = Duration.zero;
    fixture = ChatSessionFixture();
    gateway = ControlledAiChatGateway();
    await tick();
    chat = AiChatController(session: fixture.session, gateway: gateway);
  });
  tearDown(() async {
    chat.dispose();
    gateway.finish();
    await fixture.close();
  });
  Future<String> answer() async {
    expect(chat.grantConsent(gateway.disclosure!), isTrue);
    chat.setDraft('Question (not included in a report)');
    final turn = chat.send();
    gateway.answer(
      gateway.requests.length - 1,
      'Answer containing user-selected context',
    );
    await turn;
    return chat.messages.last.id;
  }

  test(
    'no consent or incomplete disclosure means no gateway invocation',
    () async {
      chat.setDraft('Draft remains local');
      await chat.send();
      expect(gateway.requests, isEmpty);
      expect(chat.hasConsent, isFalse);
      expect(chat.canSend, isFalse);
      expect(chat.error, contains('persetujuan'));
      gateway.disclosure = null;
      expect(
        chat.grantConsent(ControlledAiChatGateway.fixtureDisclosure),
        isFalse,
      );
      await chat.send();
      expect(gateway.requests, isEmpty);
      gateway.disclosure = ControlledAiChatGateway.fixtureDisclosure;
      expect(chat.grantConsent(gateway.disclosure!), isTrue);
      expect(chat.canSend, isTrue);
    },
  );

  test(
    'consent belongs to owner/disclosure; terms change clears old pending text',
    () async {
      await answer();
      chat.newConversation();
      expect(chat.hasConsent, isTrue);
      chat.setDraft('Pending old terms');
      final pending = chat.send();
      gateway.disclosure = const AiChatDisclosure(
        version: 'v2',
        provider: 'Fixture AI',
        model: 'different-fixture',
        processing: 'No network',
        retention: 'RAM only',
        reportHandling: 'Fixture only',
      );
      gateway.answer(1, 'Old terms response');
      await pending;
      expect(chat.hasConsent, isFalse);
      expect(chat.messages, isEmpty);
      expect(chat.pending, isFalse);
      expect(
        chat.grantConsent(ControlledAiChatGateway.fixtureDisclosure),
        isFalse,
      );
      chat.grantConsent(gateway.disclosure!);
      fixture.auth.emit(ChatSessionFixture.userB);
      await tick();
      expect(chat.hasConsent, isFalse);
      fixture.auth.emit(ChatSessionFixture.userA);
      await tick();
      expect(chat.hasConsent, isFalse);
    },
  );

  test('reply identity mismatch fails without displaying output', () async {
    chat.grantConsent(gateway.disclosure!);
    chat.setDraft('Question');
    final pending = chat.send();
    gateway.replies[0].complete(
      AiChatReply(
        requestId: 'wrong',
        conversationId: chat.conversationId,
        responseId: 'valid-response',
        text: 'Do not show',
      ),
    );
    await pending;
    expect(chat.messages, hasLength(1));
    expect(chat.draft, 'Question');
    expect(chat.error, isNotNull);
  });

  test(
    'cancel stops local waiting; retry retains ID and ignores late reply',
    () async {
      chat.grantConsent(gateway.disclosure!);
      chat.setDraft('Pending');
      final old = chat.send();
      chat.cancelReply();
      await old;
      expect(chat.pending, isFalse);
      expect(chat.canRetry, isTrue);
      final retry = chat.retry();
      gateway.answer(0, 'Late cancelled answer');
      await tick();
      expect(chat.pending, isTrue);
      expect(chat.messages, hasLength(1));
      expect(gateway.requests[0].requestId, gateway.requests[1].requestId);
      gateway.answer(1, 'Current');
      await retry;
      expect(chat.messages.last.text, 'Current');
    },
  );

  test('report validates identity/reason and cannot double send pending or accepted', () async {
    final id = await answer();
    await chat.report('invented', reason: AiChatReportReason.other);
    await chat.report(chat.messages.first.id, reason: AiChatReportReason.other);
    await chat.report(id, reason: null);
    expect(gateway.reports, isEmpty);
    expect(chat.reportError(id), contains('kategori'));
    final pending = chat.report(id, reason: AiChatReportReason.inaccurate);
    await chat.report(
      id,
      reason: AiChatReportReason.privacy,
      includeAnswer: true,
    );
    expect(gateway.reports, hasLength(1));
    expect(gateway.reports.single.answer, isNull);
    expect(gateway.reports.single.requestId, gateway.requests.single.requestId);
    expect(chat.reportStatus(id), AiChatReportStatus.pending);
    gateway.acceptReport(0);
    await pending;
    expect(chat.reportStatus(id), AiChatReportStatus.sent);
    await chat.report(id, reason: AiChatReportReason.other);
    expect(gateway.reports, hasLength(1));
  });

  test(
    'failed report retry reuses exact payload; changed sharing gets a new ID',
    () async {
      final id = await answer();
      final first = chat.report(id, reason: AiChatReportReason.privacy);
      gateway.failReport(0, StateError('private token=secret'));
      await first;
      expect(chat.reportStatus(id), AiChatReportStatus.failed);
      expect(chat.reportError(id), isNot(contains('secret')));
      final retry = chat.report(id, reason: AiChatReportReason.privacy);
      expect(gateway.reports[1].reportId, gateway.reports[0].reportId);
      gateway.failReport(1, const AiChatException(AiChatFailure.network));
      await retry;
      final edited = chat.report(
        id,
        reason: AiChatReportReason.privacy,
        includeAnswer: true,
      );
      expect(gateway.reports[2].reportId, isNot(gateway.reports[1].reportId));
      expect(gateway.reports[2].answer, chat.messages.last.text);
      gateway.acceptReport(2);
      await edited;
    },
  );

  test(
    'withdrawal clears consent/messages and releases chat/report timers',
    () async {
      final id = await answer();
      final report = chat.report(id, reason: AiChatReportReason.unsafe);
      chat.setDraft('Another question');
      final reply = chat.send();
      chat.withdrawConsent();
      await Future.wait([report, reply]);
      expect(chat.hasConsent, isFalse);
      expect(chat.messages, isEmpty);
      expect(chat.draft, isEmpty);
      expect(chat.reportStatus(id), AiChatReportStatus.idle);
      gateway.acceptReport(0);
      gateway.answer(1, 'Late');
      await tick();
      expect(chat.messages, isEmpty);
      expect(chat.pending, isFalse);
    },
  );

  test(
    'new chat and account switch cannot accept stale report receipts/errors',
    () async {
      final id = await answer();
      final old = chat.report(id, reason: AiChatReportReason.other);
      chat.newConversation();
      final currentId = await answer();
      final current = chat.report(currentId, reason: AiChatReportReason.other);
      gateway.failReport(0, StateError('Old private report'));
      await old;
      expect(chat.reportStatus(currentId), AiChatReportStatus.pending);
      fixture.auth.emit(ChatSessionFixture.userB);
      await tick();
      gateway.acceptReport(1);
      await current;
      expect(chat.hasConsent, isFalse);
      expect(chat.reportStatus(currentId), AiChatReportStatus.idle);
      expect(chat.messages, isEmpty);
    },
  );

  test('unavailable report endpoint never claims receipt', () async {
    final id = await answer();
    gateway.reportsAvailable = false;
    await chat.report(id, reason: AiChatReportReason.other);
    expect(gateway.reports, isEmpty);
    expect(chat.reportStatus(id), AiChatReportStatus.idle);
  });
}

import 'package:flutter_test/flutter_test.dart';
import 'package:simanja/models/ai_chat_message.dart';
import 'package:simanja/services/ai_chat_controller.dart';
import 'package:simanja/services/ai_chat_gateway.dart';
import 'package:simanja/services/cloud_ai_chat_gateway.dart';

import 'support/ai_chat_fixture.dart';

Future<void> tick() => Future<void>.delayed(Duration.zero);

void main() {
  late ChatSessionFixture fixture;
  late ControlledAiChatGateway gateway;
  late AiChatController chat;
  setUp(() async {
    AiChatController.retryCooldown = Duration.zero;
    fixture = ChatSessionFixture();
    gateway = ControlledAiChatGateway();
    await tick();
    chat = AiChatController(session: fixture.session, gateway: gateway);
    expect(chat.authorized, isTrue);
    expect(chat.grantConsent(gateway.disclosure!), isTrue);
  });
  tearDown(() async {
    chat.dispose();
    gateway.finish();
    await fixture.close();
  });

  test(
    'unconfigured, whitespace and oversized drafts cannot reach a gateway',
    () async {
      for (final text in [
        '',
        '  \n\t ',
        'x' * (AiChatController.maxPromptLength + 1),
      ]) {
        chat.setDraft(text);
        await chat.send();
      }
      expect(gateway.requests, isEmpty);
      expect(chat.draft, hasLength(AiChatController.maxPromptLength + 1));
      gateway.isAvailable = false;
      chat.setDraft('Pertanyaan');
      await chat.send();
      expect(chat.error, contains('belum terhubung'));
      expect(gateway.requests, isEmpty);
    },
  );

  test('one in-flight turn; retry reuses a failed request without duplicate bubbles', () async {
    chat.setDraft('  Pertanyaan\nbaris kedua  ');
    final first = chat.send();
    final duplicate = chat.send();
    await duplicate;
    expect(gateway.requests, hasLength(1));
    expect(gateway.requests.single.prompt, 'Pertanyaan\nbaris kedua');
    expect(chat.messages, hasLength(1));
    chat.setDraft('Cannot edit while pending');
    expect(chat.draft, '', reason: 'kotak kosong segera setelah kirim');
    gateway.fail(0, StateError('private@example.test token=secret'));
    await first;
    expect(chat.error, isNot(contains('secret')));
    expect(chat.error, isNot(contains('private')));
    expect(chat.draft, '  Pertanyaan\nbaris kedua  ');
    expect(chat.canRetry, isTrue);
    final retry = chat.retry();
    expect(gateway.requests[1].requestId, gateway.requests[0].requestId);
    expect(chat.messages, hasLength(1));
    gateway.answer(1, 'Jawaban');
    await retry;
    expect(chat.messages.map((m) => m.role), [
      AiChatRole.user,
      AiChatRole.assistant,
    ]);
    expect(chat.draft, isEmpty);
    expect(chat.error, isNull);
    expect(() => chat.messages.clear(), throwsUnsupportedError);
    expect(() => gateway.requests[1].history.clear(), throwsUnsupportedError);
  });

  test('UI prompt limit equals gateway limit (1000)', () {
    expect(AiChatController.maxPromptLength, CloudAiChatGateway.maxPrompt);
    expect(AiChatController.promptTooLongMessage, contains('1.000'));
  });

  test('retry is capped and warns that it spends daily quota', () async {
    chat.setDraft('Q');
    final first = chat.send();
    gateway.fail(0, const AiChatException(AiChatFailure.unavailable));
    await first;
    expect(chat.error, contains('jatah'));
    for (var i = 1; i <= AiChatController.maxRetries; i++) {
      expect(chat.canRetry, isTrue);
      final r = chat.retry();
      gateway.fail(i, const AiChatException(AiChatFailure.unavailable));
      await r;
    }
    expect(chat.canRetry, isFalse);
    await chat.send();
    expect(gateway.requests, hasLength(1 + AiChatController.maxRetries));
  });

  test('cooldown blocks immediate retry', () async {
    AiChatController.retryCooldown = const Duration(seconds: 30);
    chat.setDraft('Q');
    final first = chat.send();
    gateway.fail(0, const AiChatException(AiChatFailure.network));
    await first;
    expect(chat.canRetry, isFalse);
    await chat.send();
    expect(gateway.requests, hasLength(1));
  });

  test('resource-exhausted never calls the server again', () async {
    chat.setDraft('Q');
    final first = chat.send();
    gateway.fail(0, const AiChatException(AiChatFailure.rateLimited));
    await first;
    expect(chat.canRetry, isFalse);
    await chat.send();
    chat.setDraft('Lain');
    await chat.send();
    expect(gateway.requests, hasLength(1));
    expect(chat.error, contains('Kuota'));
  });

  test('editing a failed prompt replaces only the failed turn and gets a new local request ID', () async {
    chat.setDraft('Original');
    final failed = chat.send();
    gateway.fail(0, const AiChatException(AiChatFailure.network));
    await failed;
    chat.setDraft('Edited');
    expect(chat.canRetry, isFalse);
    final edited = chat.send();
    expect(gateway.requests[1].requestId, isNot(gateway.requests[0].requestId));
    expect(chat.messages.single.text, 'Edited');
    gateway.answer(1, 'OK');
    await edited;
  });

  test('new conversation ignores old success/error/finally while the new request remains pending', () async {
    chat.setDraft('Old');
    final old = chat.send();
    final oldConversation = gateway.requests.single.conversationId;
    chat.newConversation();
    chat.setDraft('New');
    final current = chat.send();
    gateway.fail(0, StateError('late secret'));
    await old;
    expect(chat.pending, isTrue);
    expect(chat.error, isNull);
    expect(chat.messages.single.text, 'New');
    expect(gateway.requests[1].conversationId, isNot(oldConversation));
    gateway.answer(1, 'Current response');
    await current;
    expect(chat.messages.last.text, 'Current response');
  });

  test(
    'A to B to A does not accept an A1 result into the A2 conversation',
    () async {
      chat.setDraft('A1');
      final old = chat.send();
      fixture.auth.emit(ChatSessionFixture.userB);
      await tick();
      expect(chat.messages, isEmpty);
      fixture.auth.emit(ChatSessionFixture.userA);
      await tick();
      chat.setDraft('A2 draft');
      gateway.answer(0, 'Old private reply');
      await old;
      expect(chat.messages, isEmpty);
      expect(chat.draft, 'A2 draft');
      expect(chat.pending, isFalse);
    },
  );

  test('logout and data suspension clear text and reject late outcomes without resuming access', () async {
    chat.setDraft('Sensitive draft');
    final pending = chat.send();
    fixture.state.suspendSessionData();
    expect(chat.authorized, isFalse);
    expect(chat.messages, isEmpty);
    expect(chat.draft, isEmpty);
    fixture.auth.emit(ChatSessionFixture.userA);
    await tick();
    expect(chat.authorized, isFalse);
    gateway.answer(0, 'Late');
    await pending;
    expect(chat.messages, isEmpty);
    await fixture.state.resumeSessionData(
      ChatSessionFixture.userA.uid,
      ChatSessionFixture.userA.email,
    );
    await tick();
    expect(chat.authorized, isTrue);
    chat.grantConsent(gateway.disclosure!);
    chat.setDraft('After resume');
    final logoutPending = chat.send();
    await fixture.session.signOut();
    gateway.fail(1, StateError('private'));
    await logoutPending;
    expect(chat.authorized, isFalse);
    expect(chat.messages, isEmpty);
    expect(chat.error, isNull);
  });

  test('ordinary same-owner notifications preserve history; disposal detaches pending work', () async {
    chat.setDraft('Keep');
    final first = chat.send();
    gateway.answer(0, 'Kept');
    await first;
    fixture.auth.emit(ChatSessionFixture.userA);
    await tick();
    expect(chat.messages, hasLength(2));
    chat.setDraft('Pending disposal');
    final pending = chat.send();
    var notifications = 0;
    chat.addListener(() => notifications++);
    chat.dispose();
    gateway.fail(1, StateError('late error'));
    await pending;
    fixture.auth.emit(ChatSessionFixture.userB);
    await tick();
    expect(notifications, 0);
    expect(chat.messages, isEmpty);
    expect(chat.draft, isEmpty);
  });

  test('history and conversation are bounded; unavailable/invalid output stays a failure', () async {
    for (final answer in [
      '',
      ' ' * 8,
      'x' * (AiChatController.maxReplyLength + 1),
    ]) {
      chat.setDraft('Question');
      final turn = chat.send();
      gateway.answer(gateway.requests.length - 1, answer);
      await turn;
      expect(chat.error, isNotNull);
      expect(chat.messages, hasLength(1));
    }
    chat.newConversation();
    for (var i = 0; i < AiChatController.maxTurns; i++) {
      chat.setDraft('Question $i');
      final turn = chat.send();
      final request = gateway.requests.last;
      expect(
        request.history.length,
        lessThanOrEqualTo(AiChatController.maxHistoryMessages),
      );
      expect(
        request.history.fold<int>(0, (n, m) => n + m.text.length),
        lessThanOrEqualTo(AiChatController.maxHistoryLength),
      );
      if (request.history.isNotEmpty) {
        expect(request.history.first.role, AiChatRole.user);
      }
      expect(request.history.length.isEven, isTrue);
      gateway.answer(gateway.requests.length - 1, 'Reply $i ${'x' * 7000}');
      await turn;
    }
    final calls = gateway.requests.length;
    chat.setDraft('Over limit');
    await chat.send();
    expect(chat.conversationFull, isTrue);
    expect(gateway.requests, hasLength(calls));
    expect(chat.messages, hasLength(AiChatController.maxTurns * 2));
  });
}

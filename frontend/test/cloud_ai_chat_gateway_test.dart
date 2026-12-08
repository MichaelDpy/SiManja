import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:simanja/models/ai_chat_message.dart';
import 'package:simanja/models/ai_chat_privacy.dart';
import 'package:simanja/services/ai_chat_gateway.dart';
import 'package:simanja/services/cloud_ai_chat_gateway.dart';

const _d = AiChatDisclosure(
  version: 'v1',
  provider: 'p',
  model: 'm',
  processing: 'x',
  retention: 'r',
  reportHandling: 'h',
);

AiChatRequest _req({String prompt = 'halo', int history = 0}) => AiChatRequest(
  requestId: 'r1',
  conversationId: 'c1',
  prompt: prompt,
  disclosureVersion: 'v1',
  history: [
    for (var i = 0; i < history; i++)
      AiChatMessage(
        id: 'm$i',
        role: i.isEven ? AiChatRole.user : AiChatRole.assistant,
        text: 't$i',
      ),
  ],
);

void main() {
  final calls = <Map<String, dynamic>>[];
  CloudAiChatGateway gw(Future<Map<String, dynamic>> Function() f) =>
      CloudAiChatGateway(
        disclosure: _d,
        call: (d) {
          calls.add(d);
          return f();
        },
      );
  setUp(calls.clear);

  Future<AiChatFailure> fail(CloudAiChatGateway g) async {
    try {
      await g.reply(_req());
    } on AiChatException catch (e) {
      return e.kind;
    }
    throw StateError('x');
  }

  test('sukses', () async {
    final g = gw(
      () async => {
        'requestId': 'r1',
        'conversationId': 'c1',
        'responseId': 'a1',
        'text': 'hai',
        'quota': {'remaining': 3, 'resetAt': 1},
      },
    );
    final r = await g.reply(_req(history: 2));
    expect(r.text, 'hai');
    expect(r.responseId, 'a1');
    expect(calls.single.keys.toSet(), {
      'requestId',
      'conversationId',
      'prompt',
      'disclosureVersion',
      'history',
    });
    expect(g.reportsAvailable, isFalse);
  });

  test('history dipotong 6 terakhir', () async {
    final g = gw(
      () async => {
        'requestId': 'r1',
        'conversationId': 'c1',
        'responseId': 'a1',
        'text': 'x',
      },
    );
    await g.reply(_req(history: 9));
    final h = calls.single['history'] as List;
    expect(h.length, 6);
    expect((h.first as Map)['text'], 't3');
    expect((h.last as Map)['text'], 't8');
  });

  test('prompt >1000 ditolak tanpa panggilan', () async {
    final g = gw(() async => {});
    await expectLater(
      g.reply(_req(prompt: 'a' * 1001)),
      throwsA(
        isA<AiChatException>().having(
          (e) => e.kind,
          'kind',
          AiChatFailure.invalidRequest,
        ),
      ),
    );
    expect(calls, isEmpty);
  });

  test('tidak tersedia -> unavailable', () async {
    final g = CloudAiChatGateway(
      disclosure: _d,
      available: false,
      call: (_) async => {},
    );
    expect(g.isAvailable, isFalse);
    expect(await fail(g), AiChatFailure.unavailable);
  });

  final codes = {
    'unauthenticated': AiChatFailure.unauthenticated,
    'permission-denied': AiChatFailure.forbidden,
    'invalid-argument': AiChatFailure.invalidRequest,
    'unavailable': AiChatFailure.unavailable,
    'internal': AiChatFailure.unknown,
  };
  codes.forEach((code, kind) {
    test('error $code', () async {
      expect(
        await fail(
          gw(
            () async =>
                throw FirebaseFunctionsException(message: 'RAW', code: code),
          ),
        ),
        kind,
      );
    });
  });

  test('resource-exhausted membawa resetAt dan pesan jelas', () async {
    final at = DateTime(2026, 12, 8, 7, 5);
    final g = gw(
      () async => throw FirebaseFunctionsException(
        message: 'RAW',
        code: 'resource-exhausted',
        details: {'remaining': 0, 'resetAt': at.millisecondsSinceEpoch},
      ),
    );
    try {
      await g.reply(_req());
      throw StateError('harus gagal');
    } on AiChatException catch (e) {
      expect(e.kind, AiChatFailure.rateLimited);
      expect(e.resetAt, at);
      final m = aiChatErrorMessage(e.kind, resetAt: e.resetAt);
      expect(m, contains('07.05'));
      expect(m, contains('08/12/2026'));
      expect(m, isNot(contains('RAW')));
    }
  });

  test('respons tidak valid', () async {
    expect(
      await fail(gw(() async => {'text': 1})),
      AiChatFailure.invalidResponse,
    );
  });
}

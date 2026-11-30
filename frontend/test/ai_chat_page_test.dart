import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:simanja/core/theme.dart';
import 'package:simanja/screens/ai_chat_page.dart';
import 'package:simanja/services/ai_chat_gateway.dart';
import 'package:simanja/widgets/session_scope.dart';

import 'support/ai_chat_fixture.dart';

void main() {
  late ChatSessionFixture fixture;
  late ControlledAiChatGateway gateway;
  final input = find.byKey(const Key('ai-chat-input'));
  final send = find.byKey(const Key('ai-chat-send'));

  setUpAll(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    final loader = FontLoader('Lato')
      ..addFont(rootBundle.load('assets/fonts/Lato-Regular.ttf'));
    await loader.load();
    final icons = FontLoader('MaterialIcons')
      ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
    await icons.load();
  });

  Future<void> mount(
    WidgetTester tester, {
    AiChatGateway? service,
    bool missingScope = false,
    bool inherited = false,
    ThemeData? theme,
    double textScale = 1,
    double keyboard = 0,
    GlobalKey? previewKey,
  }) async {
    fixture = ChatSessionFixture();
    gateway = ControlledAiChatGateway();
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      gateway.finish();
      await fixture.close();
    });
    final page = AiChatPage(
      session: missingScope || inherited ? null : fixture.session,
      gateway: service ?? gateway,
    );
    Widget content = inherited
        ? SessionScope(controller: fixture.session, child: page)
        : page;
    content = MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: theme ?? AppTheme.dark,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: TextScaler.linear(textScale),
          viewInsets: EdgeInsets.only(bottom: keyboard),
        ),
        child: child!,
      ),
      home: content,
    );
    await tester.pumpWidget(
      previewKey == null
          ? content
          : RepaintBoundary(key: previewKey, child: content),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
    'default unavailable service is honest; examples fill draft without sending',
    (tester) async {
      await mount(
        tester,
        service: const UnavailableAiChatGateway(),
        inherited: true,
      );
      expect(find.text('Asisten AI belum terhubung'), findsOneWidget);
      await tester.tap(find.text('Bagaimana cara mencatat pengeluaran?'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(input).controller!.text,
        'Bagaimana cara mencatat pengeluaran?',
      );
      expect(tester.widget<IconButton>(send).onPressed, isNull);
      expect(gateway.requests, isEmpty);
    },
  );

  testWidgets('missing session scope fails closed without opening Firebase', (
    tester,
  ) async {
    await mount(tester, missingScope: true);
    expect(
      find.text('Masuk terlebih dahulu untuk menggunakan asisten.'),
      findsOneWidget,
    );
    expect(input, findsNothing);
    expect(gateway.requests, isEmpty);
  });

  testWidgets(
    'multiline draft and Done/tap double submit create only one pending turn',
    (tester) async {
      await mount(tester);
      await tester.enterText(input, 'Pertanyaan\nbaris kedua');
      await tester.pump();
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.tap(send);
      await tester.pump();
      expect(gateway.requests, hasLength(1));
      expect(gateway.requests.single.prompt, 'Pertanyaan\nbaris kedua');
      expect(find.text('Menunggu jawaban…'), findsOneWidget);
      expect(tester.widget<TextField>(input).readOnly, isTrue);
      gateway.answer(0, 'Jawaban pertama');
      await tester.pumpAndSettle();
      expect(find.text('Jawaban pertama'), findsOneWidget);
      expect(tester.widget<TextField>(input).controller!.text, isEmpty);
    },
  );

  testWidgets(
    'failed send preserves draft and retry has no duplicate message',
    (tester) async {
      await mount(tester);
      await tester.enterText(input, 'Pertanyaan tetap');
      await tester.pump();
      await tester.tap(send);
      gateway.fail(0, StateError('private@example.test token=secret'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(input).controller!.text,
        'Pertanyaan tetap',
      );
      expect(find.textContaining('token=secret'), findsNothing);
      await tester.ensureVisible(find.text('Coba lagi'));
      await tester.tap(find.text('Coba lagi'));
      await tester.pump();
      expect(gateway.requests, hasLength(2));
      expect(gateway.requests[0].requestId, gateway.requests[1].requestId);
      gateway.answer(1, 'Berhasil');
      await tester.pumpAndSettle();
      expect(
        find.byWidgetPredicate(
          (w) => w is SelectableText && w.data == 'Pertanyaan tetap',
        ),
        findsOneWidget,
      );
    },
  );

  testWidgets('blank and oversized pasted input cannot be submitted', (
    tester,
  ) async {
    await mount(tester);
    for (final text in [' \n  ', 'x' * 2001]) {
      await tester.enterText(input, text);
      await tester.pump();
      expect(tester.widget<IconButton>(send).onPressed, isNull);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(gateway.requests, isEmpty);
      expect(tester.widget<TextField>(input).controller!.text, text);
    }
  });

  testWidgets('cancelling new chat keeps the draft and completed history', (
    tester,
  ) async {
    await mount(tester);
    await tester.enterText(input, 'Keep question');
    await tester.pump();
    await tester.tap(send);
    gateway.answer(0, 'Keep answer');
    await tester.pumpAndSettle();
    await tester.enterText(input, 'Keep draft');
    await tester.pump();
    await tester.tap(find.byTooltip('Percakapan baru'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Batal'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(input).controller!.text, 'Keep draft');
    expect(find.text('Keep answer'), findsOneWidget);
  });

  testWidgets(
    'new conversation confirmation clears draft and ignores an old response',
    (tester) async {
      await mount(tester);
      await tester.enterText(input, 'Old question');
      await tester.pump();
      await tester.tap(send);
      await tester.pump();
      await tester.tap(find.byTooltip('Percakapan baru'));
      await tester.pump();
      await tester.tap(find.text('Mulai baru'));
      await tester.pumpAndSettle();
      await tester.enterText(input, 'New draft');
      await tester.pump();
      gateway.answer(0, 'Old response');
      await tester.pumpAndSettle();
      expect(find.text('Old response'), findsNothing);
      expect(
        find.byWidgetPredicate(
          (w) => w is SelectableText && w.data == 'Old question',
        ),
        findsNothing,
      );
      expect(tester.widget<TextField>(input).controller!.text, 'New draft');
    },
  );

  testWidgets(
    'old confirmation cannot clear a different account conversation',
    (tester) async {
      await mount(tester);
      await tester.enterText(input, 'Account A draft');
      await tester.pump();
      await tester.tap(find.byTooltip('Percakapan baru'));
      await tester.pumpAndSettle();
      fixture.auth.emit(ChatSessionFixture.userB);
      await tester.pump();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Mulai baru'));
      await tester.pumpAndSettle();
      expect(input, findsOneWidget);
      expect(tester.widget<TextField>(input).controller!.text, isEmpty);
      expect(gateway.requests, isEmpty);
    },
  );

  testWidgets('logout clears content and late gateway error cannot return it', (
    tester,
  ) async {
    await mount(tester);
    await tester.enterText(input, 'A private question');
    await tester.pump();
    await tester.tap(send);
    fixture.auth.emit(null);
    await tester.pump();
    await tester.pumpAndSettle();
    gateway.fail(0, StateError('late secret'));
    await tester.pumpAndSettle();
    expect(input, findsNothing);
    expect(find.textContaining('private'), findsNothing);
    fixture.auth.emit(ChatSessionFixture.userB);
    await tester.pump();
    await tester.pumpAndSettle();
    expect(input, findsOneWidget);
    expect(tester.widget<TextField>(input).controller!.text, isEmpty);
    expect(find.byType(SelectableText), findsNothing);
  });

  testWidgets(
    'timeout releases pending; old completion cannot disturb a new retry',
    (tester) async {
      await mount(tester);
      await tester.enterText(input, 'Slow question');
      await tester.pump();
      await tester.tap(send);
      await tester.pump(const Duration(seconds: 31));
      await tester.pumpAndSettle();
      expect(find.textContaining('Jawaban belum diterima'), findsOneWidget);
      expect(tester.widget<TextField>(input).controller!.text, 'Slow question');
      await tester.ensureVisible(find.text('Coba lagi'));
      await tester.tap(find.text('Coba lagi'));
      await tester.pump();
      gateway.fail(0, StateError('Late timeout error'));
      await tester.pump();
      expect(find.text('Menunggu jawaban…'), findsOneWidget);
      gateway.answer(1, 'New answer');
      await tester.pumpAndSettle();
      expect(find.text('New answer'), findsOneWidget);
      expect(find.textContaining('Late timeout error'), findsNothing);
    },
  );

  testWidgets(
    'reply text is rendered literally; no HTML/image or link execution',
    (tester) async {
      await mount(tester);
      await tester.enterText(input, 'Plain output');
      await tester.pump();
      await tester.tap(send);
      const text =
          '<script>alert("x")</script> ![img](https://example.test/image) javascript:alert(1)';
      gateway.answer(0, text);
      await tester.pumpAndSettle();
      expect(
        find.byWidgetPredicate((w) => w is SelectableText && w.data == text),
        findsOneWidget,
      );
      expect(find.byType(Image), findsNothing);
    },
  );

  testWidgets(
    'narrow keyboard layout and large text keep long messages scrollable',
    (tester) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await mount(tester, theme: AppTheme.light, textScale: 2, keyboard: 200);
      await tester.enterText(input, 'Pertanyaan\nlebih dari satu baris');
      await tester.pump();
      await tester.ensureVisible(send);
      await tester.tap(send);
      gateway.answer(0, 'Jawaban panjang yang tetap bisa dibaca. ' * 100);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('ai-chat-history')), findsOneWidget);
      expect(find.byType(SelectableText), findsWidgets);
      expect(tester.widget<TextField>(input).controller!.text, isEmpty);
    },
  );

  testWidgets(
    'disposing a pending page leaves no timer or late widget mutation',
    (tester) async {
      await mount(tester);
      await tester.enterText(input, 'Pending');
      await tester.pump();
      await tester.tap(send);
      await tester.pumpWidget(const SizedBox());
      gateway.answer(0, 'Ignored');
      await tester.pump();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('test-rendered previews in both themes', (tester) async {
    final previewDir = Platform.environment['SIMANJA_CHAT_PREVIEW_DIR']!;
    final output = Directory(previewDir).resolveSymbolicLinksSync();
    final repo = Directory.current.parent.resolveSymbolicLinksSync();
    expect(output.startsWith('$repo${Platform.pathSeparator}'), isFalse);
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final boundaryKey = GlobalKey();
    await mount(
      tester,
      previewKey: boundaryKey,
      service: const UnavailableAiChatGateway(),
    );
    Future<void> capture(String name) async {
      final boundary =
          boundaryKey.currentContext!.findRenderObject()!
              as RenderRepaintBoundary;
      await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 1);
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        await File('$output${Platform.pathSeparator}$name.png')
            .writeAsBytes(bytes!.buffer.asUint8List());
        image.dispose();
      });
    }

    await capture('chat-unavailable-dark');
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundaryKey,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: AppTheme.light,
          home: AiChatPage(session: fixture.session, gateway: gateway),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(input, 'Bagaimana membaca laporan bulanan?');
    await tester.pump();
    await tester.tap(send);
    gateway.answer(
      0,
      'Buka Analitik untuk melihat ringkasan. Anda dapat meninjau rincian pada halaman Data.',
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await capture('chat-reply-light');
  }, skip: Platform.environment['SIMANJA_CHAT_PREVIEW_DIR'] == null);
}

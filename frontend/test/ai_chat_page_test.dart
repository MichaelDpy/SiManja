import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:simanja/core/theme.dart';
import 'package:simanja/models/ai_chat_privacy.dart';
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

  Future<void> acceptConsent(WidgetTester tester) async {
    await tester.tap(find.byTooltip('Privasi asisten'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byType(CheckboxListTile));
    await tester.tap(find.byType(CheckboxListTile));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Setuju untuk sesi ini'));
    await tester.pumpAndSettle();
  }

  Future<void> mount(
    WidgetTester tester, {
    AiChatGateway? service,
    bool missingScope = false,
    bool inherited = false,
    ThemeData? theme,
    double textScale = 1,
    double keyboard = 0,
    GlobalKey? previewKey,
    bool consent = true,
    ValueNotifier<AiChatGateway>? gatewaySource,
  }) async {
    fixture = ChatSessionFixture();
    gateway = ControlledAiChatGateway();
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      gateway.finish();
      await fixture.close();
    });
    Widget page(AiChatGateway adapter) => AiChatPage(
      session: missingScope || inherited ? null : fixture.session,
      gateway: adapter,
    );
    if (gatewaySource != null) gatewaySource.value = service ?? gateway;
    final boundPage = gatewaySource == null
        ? page(service ?? gateway)
        : ValueListenableBuilder<AiChatGateway>(
            valueListenable: gatewaySource,
            builder: (_, adapter, _) => page(adapter),
          );
    Widget content = inherited
        ? SessionScope(controller: fixture.session, child: boundPage)
        : boundPage;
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
    if (consent && !missingScope && service == null) {
      await acceptConsent(tester);
    }
  }

  testWidgets(
    'consent is unchecked and refusing never sends; withdrawal clears local chat',
    (tester) async {
      await mount(tester, consent: false);
      await tester.enterText(input, 'Draft before consent');
      await tester.pump();
      expect(tester.widget<IconButton>(send).onPressed, isNull);
      await tester.tap(find.byTooltip('Privasi asisten'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value,
        isFalse,
      );
      expect(
        tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Setuju untuk sesi ini'),
            )
            .onPressed,
        isNull,
      );
      await tester.tap(find.text('Tutup'));
      await tester.pumpAndSettle();
      expect(gateway.requests, isEmpty);
      expect(
        tester.widget<TextField>(input).controller!.text,
        'Draft before consent',
      );
      await acceptConsent(tester);
      await tester.tap(send);
      gateway.answer(0, 'A temporary answer');
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Privasi asisten'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cabut persetujuan'));
      await tester.pumpAndSettle();
      expect(find.text('A temporary answer'), findsNothing);
      expect(find.text('Persetujuan diperlukan'), findsOneWidget);
      expect(tester.widget<TextField>(input).controller!.text, isEmpty);
    },
  );

  testWidgets('old privacy dialog cannot grant permission to a new account', (
    tester,
  ) async {
    await mount(tester, consent: false);
    await tester.tap(find.byTooltip('Privasi asisten'));
    await tester.pumpAndSettle();
    fixture.auth.emit(ChatSessionFixture.userB);
    await tester.pump();
    await tester.pumpAndSettle();
    expect(find.text('Setuju untuk sesi ini'), findsNothing);
    await tester.tap(find.text('Tutup'));
    await tester.pumpAndSettle();
    await tester.enterText(input, 'Account B');
    await tester.pump();
    expect(tester.widget<IconButton>(send).onPressed, isNull);
    expect(gateway.requests, isEmpty);
  });

  testWidgets(
    'gateway replacement invalidates open privacy and report dialogs',
    (tester) async {
      final source = ValueNotifier<AiChatGateway>(
        const UnavailableAiChatGateway(),
      );
      final replacement = ControlledAiChatGateway();
      addTearDown(source.dispose);
      addTearDown(replacement.finish);
      await mount(tester, consent: false, gatewaySource: source);
      await tester.tap(find.byTooltip('Privasi asisten'));
      await tester.pumpAndSettle();
      source.value = replacement;
      await tester.pumpAndSettle();
      expect(find.text('Layanan asisten berubah'), findsOneWidget);
      expect(find.text('Setuju untuk sesi ini'), findsNothing);
      await tester.tap(find.text('Tutup'));
      await tester.pumpAndSettle();
      await acceptConsent(tester);
      await tester.enterText(input, 'Replacement question');
      await tester.pump();
      await tester.tap(send);
      replacement.answer(0, 'Replacement answer');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Laporkan jawaban'));
      await tester.pumpAndSettle();
      source.value = gateway;
      await tester.pumpAndSettle();
      expect(find.text('Layanan asisten berubah'), findsOneWidget);
      expect(find.text('Kirim laporan'), findsNothing);
      expect(replacement.reports, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'report opt-in, pending, safe error, retry and receipt are honest',
    (tester) async {
      await mount(tester);
      await tester.enterText(input, 'A question');
      await tester.pump();
      await tester.tap(send);
      gateway.answer(0, 'A reportable answer');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Laporkan jawaban'));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<CheckboxListTile>(
              find.byKey(const Key('ai-chat-report-include-answer')),
            )
            .value,
        isFalse,
      );
      expect(
        tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Kirim laporan'),
            )
            .onPressed,
        isNull,
      );
      await tester.tap(find.byKey(const Key('ai-chat-report-reason')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.text(aiChatReportReasonLabel(AiChatReportReason.privacy)).last,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Kirim laporan'));
      await tester.pump();
      expect(find.text('Mengirim laporan…'), findsOneWidget);
      expect(gateway.reports.single.answer, isNull);
      gateway.failReport(0, StateError('token=private'));
      await tester.pumpAndSettle();
      expect(find.textContaining('token=private'), findsNothing);
      await tester.tap(find.text('Coba kirim lagi'));
      await tester.pump();
      expect(gateway.reports[0].reportId, gateway.reports[1].reportId);
      gateway.acceptReport(1);
      await tester.pumpAndSettle();
      expect(
        find.text('Laporan diterima layanan. Tindak lanjut belum dipastikan.'),
        findsOneWidget,
      );
      expect(find.text('Kirim laporan'), findsNothing);
      await tester.tap(find.text('Tutup'));
      await tester.pumpAndSettle();
      expect(find.text('Laporan diterima'), findsOneWidget);
    },
  );

  testWidgets(
    'unavailable reporting has no fake success; report dialog clears on logout',
    (tester) async {
      await mount(tester);
      gateway.reportsAvailable = false;
      await tester.enterText(input, 'Question');
      await tester.pump();
      await tester.tap(send);
      gateway.answer(0, 'Answer');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Laporkan jawaban'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Layanan laporan belum tersedia'),
        findsOneWidget,
      );
      expect(find.textContaining('Laporan diterima layanan'), findsNothing);
      fixture.auth.emit(null);
      await tester.pump();
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Layanan laporan belum tersedia'),
        findsNothing,
      );
      expect(
        find.textContaining('Sesi atau percakapan berubah.'),
        findsOneWidget,
      );
      expect(gateway.reports, isEmpty);
    },
  );

  testWidgets(
    'report timeout releases pending and ignores a late acknowledgment',
    (tester) async {
      await mount(tester);
      await tester.enterText(input, 'Question');
      await tester.pump();
      await tester.tap(send);
      gateway.answer(0, 'Answer');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Laporkan jawaban'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('ai-chat-report-reason')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.text(aiChatReportReasonLabel(AiChatReportReason.other)).last,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Kirim laporan'));
      await tester.pump(const Duration(seconds: 31));
      await tester.pumpAndSettle();
      expect(find.text('Coba kirim lagi'), findsOneWidget);
      gateway.acceptReport(0);
      await tester.pumpAndSettle();
      expect(find.textContaining('Laporan diterima layanan'), findsNothing);
    },
  );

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
    await tester.tap(find.byTooltip('Privasi asisten'));
    await tester.pumpAndSettle();
    await capture('chat-privacy-light');
    await tester.tap(find.text('Tutup'));
    await tester.pumpAndSettle();
    await acceptConsent(tester);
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
    await tester.tap(find.text('Laporkan jawaban'));
    await tester.pumpAndSettle();
    await capture('chat-report-light');
  }, skip: Platform.environment['SIMANJA_CHAT_PREVIEW_DIR'] == null);
}

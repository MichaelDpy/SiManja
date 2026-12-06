import 'package:flutter/rendering.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:simanja/core/app_diagnostics.dart';
import 'package:simanja/core/app_state.dart';
import 'package:simanja/core/firebase_bootstrap.dart';
import 'package:simanja/core/theme.dart';
import 'package:simanja/models/transaction_model.dart';
import 'package:simanja/screens/analytics_page.dart';
import 'package:simanja/screens/bootstrap_page.dart';
import 'package:simanja/screens/data_table_page.dart';

import 'support/memory_history.dart';
import 'support/memory_profiles.dart';

void main() {
  setUpAll(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    await initializeDateFormatting('id_ID', null);
  });

  test('niceAxisInterval tidak membeku untuk NaN/infinity/<=0', () {
    expect(niceAxisInterval(double.infinity), 1);
    expect(niceAxisInterval(double.nan), 1);
    expect(niceAxisInterval(0), 1);
    expect(niceAxisInterval(-5), 1);
  });

  test('ensureDemoDefaultApp: duplicate-app ditelan, error lain rethrow', () async {
    await FirebaseBootstrap.ensureDemoDefaultApp(
      () async => throw FirebaseException(plugin: 'core', code: 'duplicate-app'),
    );
    await expectLater(
      FirebaseBootstrap.ensureDemoDefaultApp(
        () async => throw FirebaseException(plugin: 'core', code: 'no-app'),
      ),
      throwsA(isA<FirebaseException>()),
    );
    await expectLater(
      FirebaseBootstrap.ensureDemoDefaultApp(() async => throw StateError('x')),
      throwsStateError,
    );
  });

  testWidgets('layar error bootstrap menampilkan kode & ID, bukan pesan mentah', (
    tester,
  ) async {
    AppDiagnostics.instance.clear();
    await tester.pumpWidget(
      MaterialApp(
        home: BootstrapPage(
          initialize: () async {
            AppDiagnostics.instance.recordError(
              StateError('RAHASIA-pesan-mentah'),
              operation: DiagnosticOperation.bootstrap,
            );
            throw StateError('RAHASIA-pesan-mentah');
          },
          onReady: (_) => const Text('SIAP'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final diag = AppDiagnostics.instance.events.single;
    final text = tester.widget<SelectableText>(
      find.byKey(const Key('bootstrap-diag')),
    );
    expect(text.data, contains(diag.correlationId));
    expect(text.data, contains(diag.code));
    expect(find.textContaining('RAHASIA'), findsNothing);
  });

  for (final scale in [1.0, 1.5]) {
    testWidgets('nominal 1 miliar tidak terpotong di 360dp, textScale $scale', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final state = AppState.instance..clearSession();
      final repo = MemoryHistory()
        ..rows['A'] = [
          TransactionModel(
            id: 'big',
            category: 'Belanja',
            description: 'Besar',
            amount: 1000000000,
            isIncome: false,
            date: DateTime.utc(2026, 12, 6),
          ),
        ];
      state.useProfileRepository(MemoryProfiles());
      state.useTransactionRepository(repo);
      await state.beginSession('A', 'a@example.test');
      await tester.pumpAndSettle();
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          builder: (c, w) => MediaQuery(
            data: MediaQuery.of(c).copyWith(textScaler: TextScaler.linear(scale)),
            child: w!,
          ),
          home: const DataTablePage(),
        ),
      );
      await tester.pumpAndSettle();
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox());
        state.clearSession();
      });
      final amounts = find.textContaining('1.000.000.000');
      expect(amounts, findsWidgets);
      expect(
        find.ancestor(of: amounts, matching: find.byType(FittedBox)),
        findsWidgets,
      );
      for (final e in amounts.evaluate()) {
        final para = e.renderObject as RenderParagraph;
        expect(para.didExceedMaxLines, isFalse);
        expect(para.text.toPlainText(), contains('1.000.000.000'));
      }
      expect(tester.takeException(), isNull);
    });
  }
}

// A1-20 — Journey frontend utuh lewat SimanjaApp asli (fake Auth + repository
// memori): A login → CRUD transaksi → filter Data → Analitik → Profil →
// logout/Back → B → A. Bukti fake; native/emulator/cloud dipisah di receipt.

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:simanja/core/app_state.dart';
import 'package:simanja/main.dart';
import 'package:simanja/models/transaction_model.dart';
import 'package:simanja/screens/login_page.dart';
import 'package:simanja/screens/main_shell.dart';

import 'support/memory_profiles.dart';
import 'support/memory_transactions.dart';
import 'support/session_auth.dart';

Finder _input(String label) => find.byWidgetPredicate(
  (widget) => widget is TextField && widget.decoration?.labelText == label,
);

Finder _tab(String label) => find.descendant(
  of: find.byType(BottomNavigationBar),
  matching: find.text(label),
);

Future<void> _click(WidgetTester tester, Finder finder) async {
  FocusManager.instance.primaryFocus?.unfocus();
  await tester.pumpAndSettle();
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Future<void> _login(WidgetTester tester, String email) async {
  expect(find.byType(LoginPage), findsOneWidget);
  await tester.enterText(find.byKey(const Key('login-email')), email);
  await tester.enterText(
    find.byKey(const Key('login-password')),
    'Password-uji123!',
  );
  await _click(tester, find.byKey(const Key('login-submit')));
  expect(find.byType(MainShell), findsOneWidget);
}

Future<void> _logoutFromProfile(WidgetTester tester) async {
  await _click(tester, _tab('Profil'));
  final logout = find.byKey(const Key('profile-logout'));
  await tester.scrollUntilVisible(
    logout,
    200,
    scrollable: find.byType(Scrollable).last,
  );
  await _click(tester, logout);
  await _click(tester, find.byKey(const Key('confirm-logout')));
  expect(find.byType(LoginPage), findsOneWidget);
}

void main() {
  setUpAll(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    await initializeDateFormatting('id_ID', null);
  });

  testWidgets('A → CRUD → Data → Analitik → Profil → logout/Back → B → A', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final auth = SessionAuth();
    final transactions = MemoryTransactions();
    final state = AppState.instance..clearSession();
    state.useProfileRepository(MemoryProfiles());
    state.useTransactionRepository(transactions);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      AppState.instance.clearSession();
      await auth.events.close();
    });

    await tester.pumpWidget(SimanjaApp(initialRoute: '/login', auth: auth));
    await tester.pumpAndSettle();

    // ── A: tambah transaksi ───────────────────────────────────────────────
    await _login(tester, 'a@example.com');
    await _click(tester, _tab('Transaksi'));
    await _click(tester, find.byTooltip('Tambah Transaksi'));
    await _click(tester, find.byType(DropdownButton<CategoryMeta>));
    await _click(tester, find.text('Gaji').last);
    await tester.enterText(_input('Keterangan'), 'Journey A');
    await tester.enterText(_input('Jumlah (Rp)'), '250.000');
    await _click(
      tester,
      find.widgetWithText(ElevatedButton, 'Tambah Transaksi'),
    );
    expect(
      state.transactions.where((t) => t.description == 'Journey A'),
      hasLength(1),
    );
    expect(state.transactions.single.amount, 250000);
    expect(find.text('Journey A'), findsWidgets);

    // ── A: edit transaksi ────────────────────────────────────────────────
    await _click(
      tester,
      find.byTooltip('Opsi transaksi').first,
    );
    await _click(tester, find.text('Edit'));
    await tester.enterText(_input('Keterangan'), 'Journey A edit');
    await _click(
      tester,
      find.widgetWithText(ElevatedButton, 'Simpan Perubahan'),
    );
    expect(state.transactions.single.description, 'Journey A edit');
    expect(state.transactions.single.amount, 250000);
    expect(state.transactions.single.isIncome, isTrue);

    // ── A: Data (filter pencarian) ───────────────────────────────────────
    await _click(tester, _tab('Analitik'));
    await _click(tester, find.text('Tabel'));
    await tester.enterText(find.byKey(const ValueKey('report-search')), 'edit');
    await tester.pumpAndSettle();
    expect(find.textContaining('Journey A edit'), findsWidgets);
    await tester.enterText(
      find.byKey(const ValueKey('report-search')),
      'tidak-ada',
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('Journey A edit'), findsNothing);
    await tester.enterText(find.byKey(const ValueKey('report-search')), '');
    await tester.pumpAndSettle();

    // ── A: Analitik memuat data akun ─────────────────────────────────────
    await _click(tester, find.text('Grafik'));
    final chart = tester.widget<BarChart>(find.byType(BarChart).first);
    final income = chart.data.barGroups
        .map((g) => g.barRods.first.toY)
        .fold<double>(0, (a, b) => a + b);
    expect(income, 250000);

    // ── A: logout, Back tidak membuka beranda ────────────────────────────
    await _logoutFromProfile(tester);
    expect(state.transactions, isEmpty);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(MainShell), findsNothing);
    expect(find.text('Journey A edit'), findsNothing);

    // ── B: tidak melihat data A ──────────────────────────────────────────
    await _login(tester, 'b@example.com');
    expect(state.sessionUid, 'b@example.com');
    await _click(tester, _tab('Transaksi'));
    expect(find.text('Journey A edit'), findsNothing);
    expect(state.transactions, isEmpty);
    await _logoutFromProfile(tester);

    // ── A lagi: data A kembali, lalu hapus ───────────────────────────────
    await _login(tester, 'a@example.com');
    await _click(tester, _tab('Transaksi'));
    expect(find.text('Journey A edit'), findsWidgets);
    // Spinner di tombol hapus berputar selama dialog konfirmasi terbuka,
    // jadi pakai pump berdurasi, bukan pumpAndSettle.
    await _click(
      tester,
      find.byTooltip('Opsi transaksi').first,
    );
    await tester.tap(find.text('Hapus'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Hapus Transaksi?'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, 'Hapus'));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(state.transactions, isEmpty);
    expect(transactions.rows['a@example.com'] ?? const [], isEmpty);
    expect(tester.takeException(), isNull);
  });
}

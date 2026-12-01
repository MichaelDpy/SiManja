// A1-20 (menutup gap A1-14/A09): form transaksi dan profil yang terisi tetap
// memberi akses ke field, error dan CTA saat keyboard terbuka pada 320/360/
// 412/landscape dan teks 1,0/1,5. Bukti widget (inset keyboard disimulasikan);
// IME Android native tidak diklaim.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:simanja/core/app_state.dart';
import 'package:simanja/main.dart';
import 'package:simanja/models/transaction_model.dart';
import 'package:simanja/services/auth_service.dart';

import 'support/memory_profiles.dart';
import 'support/memory_transactions.dart';
import 'support/session_auth.dart';

Finder _input(String label) => find.byWidgetPredicate(
  (widget) => widget is TextField && widget.decoration?.labelText == label,
);

/// Tab portrait (BottomNavigationBar) atau landscape/lebar (NavigationRail).
Finder _tab(String label) {
  final bottom = find.descendant(
    of: find.byType(BottomNavigationBar),
    matching: find.text(label),
  );
  if (bottom.evaluate().isNotEmpty) return bottom;
  return find.descendant(
    of: find.byType(NavigationRail),
    matching: find.text(label),
  );
}

Future<void> _tapTab(WidgetTester tester, String label) async {
  final tab = _tab(label);
  await tester.ensureVisible(tab);
  await tester.pumpAndSettle();
  await tester.tap(tab);
  await tester.pumpAndSettle();
}

const _user = SessionUser(
  'A',
  'a@example.com',
  emailVerified: true,
  providerIds: [passwordProviderId],
);

/// Lebar × tinggi (logical px) dan tinggi keyboard.
const _sizes = <String, (Size, double)>{
  '320x640': (Size(320, 640), 260),
  '360x740': (Size(360, 740), 280),
  '412x915': (Size(412, 915), 300),
  'landscape 740x360': (Size(740, 360), 160),
};

void main() {
  setUpAll(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    await initializeDateFormatting('id_ID', null);
  });

  Future<SessionAuth> boot(
    WidgetTester tester,
    Size size,
    double textScale,
  ) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final auth = SessionAuth(currentUser: _user);
    AppState.instance
      ..clearSession()
      ..useProfileRepository(MemoryProfiles())
      ..useTransactionRepository(MemoryTransactions());
    addTearDown(() async {
      tester.view.resetViewInsets();
      await tester.pumpWidget(const SizedBox());
      AppState.instance.clearSession();
      await auth.events.close();
    });
    await tester.pumpWidget(SimanjaApp(initialRoute: '/home', auth: auth));
    await tester.pumpAndSettle();
    return auth;
  }

  Future<void> keyboard(WidgetTester tester, double height) async {
    tester.view.viewInsets = FakeViewPadding(bottom: height);
    await tester.pumpAndSettle();
  }

  /// CTA dapat digulir ke area terlihat di atas keyboard dan bisa diketuk.
  Future<void> expectReachable(WidgetTester tester, Finder target) async {
    await tester.ensureVisible(target);
    await tester.pumpAndSettle();
    final rect = tester.getRect(target);
    final visibleBottom =
        tester.view.physicalSize.height - tester.view.viewInsets.bottom;
    expect(
      rect.bottom,
      lessThanOrEqualTo(visibleBottom + 0.5),
      reason: 'CTA tertutup keyboard',
    );
    expect(target.hitTestable(), findsOneWidget);
  }

  for (final scale in [1.0, 1.5]) {
    for (final entry in _sizes.entries) {
      final (size, inset) = entry.value;
      final label = '${entry.key}, teks $scale';

      testWidgets('form transaksi terisi + keyboard: $label', (tester) async {
        await boot(tester, size, scale);
        await _tapTab(tester, 'Transaksi');
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Tambah Transaksi'));
        await tester.pumpAndSettle();
        await tester.tap(find.byType(DropdownButton<CategoryMeta>));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Gaji').last);
        await tester.pumpAndSettle();
        await tester.enterText(
          _input('Keterangan'),
          'Keterangan sangat panjang untuk menguji pembungkusan di layar sempit',
        );
        await tester.enterText(_input('Jumlah (Rp)'), '9.007.199.254.740.991');
        await tester.showKeyboard(_input('Jumlah (Rp)'));
        await keyboard(tester, inset);

        expect(tester.takeException(), isNull);
        await expectReachable(
          tester,
          find.widgetWithText(ElevatedButton, 'Tambah Transaksi'),
        );
        expect(tester.takeException(), isNull);
      });

      testWidgets('form transaksi kosong: error terlihat + keyboard: $label', (
        tester,
      ) async {
        await boot(tester, size, scale);
        await _tapTab(tester, 'Transaksi');
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Tambah Transaksi'));
        await tester.pumpAndSettle();
        await tester.showKeyboard(_input('Keterangan'));
        await keyboard(tester, inset);
        final cta = find.widgetWithText(ElevatedButton, 'Tambah Transaksi');
        await expectReachable(tester, cta);
        await tester.tap(cta);
        await tester.pumpAndSettle();
        // Validasi berhenti di form (tidak submit) dan pesan error terlihat.
        expect(AppState.instance.transactions, isEmpty);
        final errors = find.byWidgetPredicate(
          (w) => w is TextField && w.decoration?.errorText != null,
        );
        expect(errors, findsWidgets);
        expect(tester.takeException(), isNull);
      });

      testWidgets('form profil terisi + keyboard: $label', (tester) async {
        await boot(tester, size, scale);
        await _tapTab(tester, 'Profil');
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('profile-address')),
          'Jalan yang namanya sangat panjang sekali nomor 123, Kecamatan Contoh',
        );
        await tester.showKeyboard(find.byKey(const Key('profile-income')));
        await keyboard(tester, inset);

        expect(tester.takeException(), isNull);
        await expectReachable(tester, find.byKey(const Key('profile-save')));
        expect(tester.takeException(), isNull);
      });
    }
  }
}

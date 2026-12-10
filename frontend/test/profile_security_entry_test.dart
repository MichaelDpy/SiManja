import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:simanja/core/app_state.dart';
import 'package:simanja/core/theme.dart';
import 'package:simanja/main.dart';
import 'package:simanja/screens/account_deletion_page.dart';
import 'package:simanja/screens/account_security_page.dart';
import 'package:simanja/screens/privacy_page.dart';
import 'package:simanja/screens/ai_chat_page.dart';
import 'package:simanja/services/auth_service.dart';

import 'support/memory_profiles.dart';
import 'support/memory_transactions.dart';
import 'support/session_auth.dart';

/// A1-18: pintu Profil ke Keamanan Akun dan Lisensi melalui SimanjaApp asli,
/// serta isi halaman Privasi yang sesuai kode.
void main() {
  setUpAll(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    await initializeDateFormatting('id_ID', null);
  });
  setUp(() {
    AppState.instance.clearSession();
    AppState.instance.useProfileRepository(MemoryProfiles());
    AppState.instance.useTransactionRepository(MemoryTransactions());
  });

  const userA = SessionUser(
    'A',
    'a@example.com',
    emailVerified: true,
    providerIds: [passwordProviderId],
  );

  Future<SessionAuth> openProfile(WidgetTester tester) async {
    tester.view.physicalSize = const Size(412, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final auth = SessionAuth(currentUser: userA);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await auth.events.close();
      AppState.instance.clearSession();
    });
    await tester.pumpWidget(SimanjaApp(initialRoute: '/home', auth: auth));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.person_outline));
    await tester.pumpAndSettle();
    return auth;
  }

  Future<void> tapEntry(WidgetTester tester, String key) async {
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    final entry = find.byKey(Key(key));
    await tester.scrollUntilVisible(
      entry,
      200,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.pumpAndSettle();
    await tester.tap(entry);
    await tester.pumpAndSettle();
  }

  testWidgets('Profil membuka Keamanan Akun dan Back kembali ke Profil', (
    tester,
  ) async {
    await openProfile(tester);
    await tapEntry(tester, 'profile-security');

    expect(find.byType(AccountSecurityPage), findsOneWidget);
    expect(find.text('a@example.com'), findsOneWidget);
    expect(find.text('Email terverifikasi'), findsOneWidget);

    // AppBar menampilkan tombol kembali di layar.
    expect(
      find.descendant(
        of: find.byType(AppBar),
        matching: find.byWidgetPredicate((w) => w is BackButton),
      ),
      findsOneWidget,
    );
    // Tombol Back sistem Android.
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(AccountSecurityPage), findsNothing);
    expect(find.byKey(const Key('profile-security')), findsOneWidget);
  });

  Future<void> openAssistantTab(WidgetTester tester) async {
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.tap(find.byIcon(Icons.smart_toy_outlined));
    await tester.pumpAndSettle();
  }

  testWidgets(
    'Asisten pindah dari Profil ke tab Asisten AI; draft profil tetap ada',
    (tester) async {
      await openProfile(tester);
      expect(find.byKey(const Key('profile-chat')), findsNothing);
      final nameField = find.byKey(const Key('profile-name'));
      await tester.enterText(nameField, 'Draft profil tetap ada');
      await openAssistantTab(tester);
      expect(find.byType(AiChatPage), findsOneWidget);
      expect(find.text('Asisten AI belum terhubung'), findsOneWidget);
      await tester.tap(find.text('Bagaimana cara mencatat pengeluaran?'));
      await tester.pumpAndSettle();
      final send = find.byKey(const Key('ai-chat-send'));
      expect(tester.widget<IconButton>(send).onPressed, isNull);
      await tester.tap(find.byIcon(Icons.person_outline));
      await tester.pumpAndSettle();
      expect(find.byType(AiChatPage), findsNothing);
      expect(find.text('Draft profil tetap ada'), findsOneWidget);
    },
  );

  testWidgets(
    'pergantian akun mengosongkan chat dan menutup dialog privasi akun lama',
    (tester) async {
      final auth = await openProfile(tester);
      await openAssistantTab(tester);
      await tester.enterText(
        find.byKey(const Key('ai-chat-input')),
        'Draft privat A',
      );
      await tester.tap(find.byTooltip('Privasi asisten'));
      await tester.pumpAndSettle();
      auth.emit(const SessionUser('B', 'b@example.test', emailVerified: true));
      await tester.pumpAndSettle();
      expect(find.text('Draft privat A', skipOffstage: false), findsNothing);
      expect(find.text('Privasi asisten'), findsNothing);
    },
  );

  testWidgets(
    'logout dari sesi menutup chat; Back tidak menghidupkan halaman lama',
    (tester) async {
      final auth = await openProfile(tester);
      await openAssistantTab(tester);
      auth.emit(null);
      await tester.pumpAndSettle();
      expect(find.byType(AiChatPage), findsNothing);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(AiChatPage), findsNothing);
    },
  );

  testWidgets('Profil membuka halaman lisensi yang memuat lisensi font', (
    tester,
  ) async {
    await openProfile(tester);
    await tapEntry(tester, 'profile-licenses');
    expect(find.byType(LicensePage), findsOneWidget);
    expect(find.text('SIMANJA'), findsWidgets);
  });

  // A1-19: pintu Profil → Hapus Akun memakai route B2-14 yang sama.
  testWidgets('Profil membuka Hapus Akun dan Back kembali ke Profil', (
    tester,
  ) async {
    await openProfile(tester);
    final nameField = find.byKey(const Key('profile-name'));
    await tester.enterText(nameField, 'Draft sebelum hapus akun');
    await tapEntry(tester, 'profile-delete-account');

    expect(find.byType(AccountDeletionPage), findsOneWidget);
    expect(
      ModalRoute.of(tester.element(find.byType(AccountDeletionPage)))
          ?.settings
          .name,
      '/account-deletion',
    );
    // Aksi kirim tetap terkunci sampai pengguna mencentang pernyataan.
    expect(find.text('Hapus Akun'), findsWidgets);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(AccountDeletionPage), findsNothing);
    expect(find.byKey(const Key('profile-delete-account')), findsOneWidget);
    expect(find.text('Draft sebelum hapus akun'), findsOneWidget);
  });

  testWidgets('ganti akun saat Hapus Akun terbuka menutup halaman lama', (
    tester,
  ) async {
    final auth = await openProfile(tester);
    await tapEntry(tester, 'profile-delete-account');
    expect(find.byType(AccountDeletionPage), findsOneWidget);

    auth.emit(
      const SessionUser(
        'B',
        'b@example.com',
        emailVerified: true,
        providerIds: [passwordProviderId],
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(AccountDeletionPage), findsNothing);
    expect(find.text('a@example.com'), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(AccountDeletionPage), findsNothing);
  });

  testWidgets('logout saat Hapus Akun terbuka tidak menyisakan halaman', (
    tester,
  ) async {
    final auth = await openProfile(tester);
    await tapEntry(tester, 'profile-delete-account');
    await auth.signOut();
    await tester.pumpAndSettle();
    expect(find.byType(AccountDeletionPage), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(AccountDeletionPage), findsNothing);
  });

  testWidgets('ganti akun saat Keamanan Akun terbuka menutup halaman lama', (
    tester,
  ) async {
    final auth = await openProfile(tester);
    await tapEntry(tester, 'profile-security');
    expect(find.text('a@example.com'), findsOneWidget);

    auth.emit(
      const SessionUser(
        'B',
        'b@example.com',
        emailVerified: true,
        providerIds: [passwordProviderId],
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(AccountSecurityPage), findsNothing);
    expect(find.text('a@example.com'), findsNothing);
  });

  testWidgets(
    'logout dari Keamanan Akun tidak menyisakan halaman terlindungi',
    (tester) async {
      final auth = await openProfile(tester);
      await tapEntry(tester, 'profile-security');
      await auth.signOut();
      await tester.pumpAndSettle();
      expect(find.byType(AccountSecurityPage), findsNothing);
      expect(find.text('a@example.com'), findsNothing);
    },
  );

  for (final dark in [false, true]) {
    testWidgets(
      'Privasi sesuai kode, tanpa klaim palsu (${dark ? 'gelap' : 'terang'})',
      (tester) async {
        tester.view.physicalSize = const Size(360, 2400);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          MaterialApp(
            theme: dark ? AppTheme.dark : AppTheme.light,
            home: const PrivacyPage(),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.textContaining('dibundel di dalam aplikasi'),
          findsOneWidget,
        );
        expect(find.text('Google Sign-In'), findsOneWidget);
        expect(
          find.textContaining('tidak dapat ditarik kembali'),
          findsOneWidget,
        );
        expect(find.textContaining('bukan penghapusan aman'), findsOneWidget);
        // A1-19: hapus akun tersedia lewat Profil, dengan batas cakupan jujur.
        expect(find.textContaining('Profil → Hapus Akun'), findsOneWidget);
        expect(
          find.textContaining('file CSV yang sudah dibagikan'),
          findsOneWidget,
        );
        expect(find.textContaining('belum ditetapkan'), findsOneWidget);
        expect(
          find.byKey(const Key('privacy-contact-pending')),
          findsOneWidget,
        );
        // Klaim yang tidak didukung kode tidak boleh muncul.
        for (final claim in [
          'diunduh dari Google Fonts',
          'Hubungi dukungan',
          'Hubungi tim',
          'end-to-end',
          'E2EE',
          'belum dapat dilakukan',
          '(B14)',
        ]) {
          expect(find.textContaining(claim), findsNothing, reason: claim);
        }
        expect(tester.takeException(), isNull);
      },
    );
  }
}

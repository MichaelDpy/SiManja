import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_native_splash/flutter_native_splash.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/date_symbol_data_local.dart';

import 'core/theme.dart';
import 'core/app_state.dart';
import 'core/diagnostic_hooks.dart';
import 'screens/account_deletion_page.dart';
import 'screens/account_security_page.dart';
import 'screens/bootstrap_page.dart';
import 'screens/auth_form_page.dart';
import 'services/auth_service.dart';
import 'services/report_notifications.dart';
import 'screens/intro_page.dart';
import 'screens/login_page.dart';
import 'screens/session_gate.dart';
import 'screens/privacy_page.dart';

/// Bootstrap Firebase -> splash -> pemeriksaan sesi.
/// Sesi aktif menuju Home; pengguna tanpa sesi melewati Intro dan Login.
void main() async {
  final binding = WidgetsFlutterBinding.ensureInitialized();
  DiagnosticHooks.install();
  FlutterNativeSplash.preserve(widgetsBinding: binding);

  await initializeDateFormatting('id_ID', null);

  // Lato dibundel agar startup dan tampilan tidak bergantung pada unduhan font.
  GoogleFonts.config.allowRuntimeFetching = false;
  LicenseRegistry.addLicense(() async* {
    yield LicenseEntryWithLineBreaks([
      'Lato',
    ], await rootBundle.loadString('assets/fonts/OFL.txt'));
  });

  // Tanpa edge-to-edge, UI Flutter berhenti di bawah status bar dan area itu
  // memperlihatkan `windowBackground` native. Saat mode gelap sistem aktif,
  // `values-night` memakai Theme.Black sehingga muncul strip hitam di atas
  // layar meski tema aplikasi terang, dan ikon gelap jadi tak terlihat.
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);

  // Status bar awal: ikon gelap untuk splash yang berlatar putih.
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.dark,
    ),
  );

  final reports = ReportNotifications.instance = ReportNotifications(
    LocalNotificationGateway(),
    AppState.instance,
  );
  // Izin bisa dicabut dari Pengaturan HP; periksa lagi saat kembali.
  AppLifecycleListener(onResume: reports.sync);
  reports.sync();

  runApp(const SimanjaApp());
}

class SimanjaApp extends StatefulWidget {
  final String initialRoute;
  final AuthGateway? auth;

  const SimanjaApp({super.key, this.initialRoute = '/', this.auth});

  @override
  State<SimanjaApp> createState() => _SimanjaAppState();
}

class _SimanjaAppState extends State<SimanjaApp> {
  @override
  void initState() {
    super.initState();
    AppState.instance.addListener(_onThemeChanged);
  }

  @override
  void dispose() {
    AppState.instance.removeListener(_onThemeChanged);
    super.dispose();
  }

  void _onThemeChanged() {
    _applyStatusBarStyle(AppState.instance.darkMode);
    if (mounted) setState(() {});
  }

  /// Perbarui status bar sesuai brightness tema aktif.
  ///
  /// Mode gelap → ikon status bar terang (terlihat di latar gelap).
  /// Mode terang → ikon status bar gelap (terlihat di latar putih).
  void _applyStatusBarStyle(bool isDark) {
    SystemChrome.setSystemUIOverlayStyle(
      SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: isDark ? Brightness.light : Brightness.dark,
        statusBarBrightness: isDark ? Brightness.dark : Brightness.light,
      ),
    );
  }

  Route<void> _route(RouteSettings settings) {
    final page = switch (settings.name) {
      '/intro' => const IntroPage(),
      '/login' => LoginPage(
        auth: widget.auth,
        sessionEnd: settings.arguments is SessionEndReason
            ? settings.arguments as SessionEndReason
            : null,
      ),
      '/home' => SessionGate(auth: widget.auth),
      '/session' => SessionGate(
        auth: widget.auth,
        showIntroWhenSignedOut: true,
      ),
      '/register' => AuthFormPage(register: true, auth: widget.auth),
      '/reset-password' => AuthFormPage(register: false, auth: widget.auth),
      '/privacy' => const PrivacyPage(),
      // Data dari Auth; tanpa sesi halaman menampilkan ajakan masuk.
      '/account-security' => AccountSecurityPage(auth: widget.auth),
      // B2-14: konfirmasi hapus akun; pintu Profil dipasang A1-19.
      '/account-deletion' => AccountDeletionPage(auth: widget.auth),
      _ => const BootstrapPage(),
    };
    return MaterialPageRoute<void>(settings: settings, builder: (_) => page);
  }

  @override
  Widget build(BuildContext context) {
    final isDark = AppState.instance.darkMode;
    _applyStatusBarStyle(isDark);

    return MaterialApp(
      title: 'SIMANJA',
      debugShowCheckedModeBanner: false,
      locale: const Locale('id', 'ID'),
      supportedLocales: const [Locale('id', 'ID')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      theme: AppTheme.light,
      darkTheme: AppTheme.dark,
      themeMode: isDark ? ThemeMode.dark : ThemeMode.light,
      initialRoute: widget.initialRoute,
      onGenerateInitialRoutes: (route) => [_route(RouteSettings(name: route))],
      onGenerateRoute: _route,
      builder: (context, child) {
        final isDarkMode = Theme.of(context).brightness == Brightness.dark;
        return AnnotatedRegion<SystemUiOverlayStyle>(
          value: SystemUiOverlayStyle(
            statusBarColor: Colors.transparent,
            statusBarIconBrightness: isDarkMode
                ? Brightness.light
                : Brightness.dark,
            statusBarBrightness: isDarkMode
                ? Brightness.dark
                : Brightness.light,
          ),
          child: MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: MediaQuery.of(context).textScaler.clamp(
                minScaleFactor: 1.0,
                maxScaleFactor: 1.6,
              ),
            ),
            child: child ?? const SizedBox.shrink(),
          ),
        );
      },
    );
  }
}

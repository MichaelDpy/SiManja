import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import 'dashboard_page.dart';
import 'ai_chat_page.dart';
import 'data_table_page.dart';
import 'transaction_page.dart';
import 'analytics_page.dart';
import 'profile_page.dart';
import '../services/cloud_ai_chat_gateway.dart';
import '../services/report_notifications.dart';

/// Shell utama dengan lima tab navigasi.
///
/// - State tiap halaman dipertahankan via [IndexedStack] — tidak di-rebuild
///   saat berpindah tab.
/// - Portrait/narrow: [BottomNavigationBar].
/// - Landscape / lebar lebih besar: [NavigationRail] di sisi kiri.
/// - Tombol Back Android dikonsumsi saat di tab selain Dasbor;
///   dari Dasbor, Back diteruskan ke sistem (keluar aplikasi).
class MainShell extends StatefulWidget {
  const MainShell({super.key});

  @override
  State<MainShell> createState() => _MainShellState();
}

class _MainShellState extends State<MainShell> {
  int _selectedIndex = 0;

  // Pages dibuat sekali dan disimpan sebagai field — IndexedStack menjaga
  // subtree tetap hidup sehingga state tiap halaman tidak hilang saat ganti tab.
  late final List<Widget> _pages;

  // GlobalKey memindahkan IndexedStack (beserta state keenam halaman) saat
  // layout berganti antara bottom bar dan NavigationRail ketika rotasi.
  final GlobalKey _stackKey = GlobalKey(debugLabel: 'main-shell-pages');

  @override
  void initState() {
    super.initState();
    _pages = [
      DashboardPage(onNavigateToTab: _goToTab),
      // Tab Asisten AI. Sesi diambil dari SessionScope; SessionGate membangun
      // ulang shell per UID sehingga riwayat chat tidak terbawa antar akun.
      AiChatPage(gateway: productionAiChatGateway()),
      const TransactionPage(),
      const _AnalyticsDataPage(),
      const ProfilePage(),
    ];
    openAnalyticsRequest.addListener(_openAnalytics);
    WidgetsBinding.instance.addPostFrameCallback((_) => _openAnalytics());
  }

  void _openAnalytics() {
    final request = openAnalyticsRequest.value;
    if (!mounted || request == null) return;
    openAnalyticsRequest.value = null;
    final shell = ModalRoute.of(context);
    Navigator.of(context).popUntil((r) => r == shell || r.isFirst);
    _goToTab(3);
    if (request.month != null) {
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => AnalyticsPage(reportMonth: request.month),
        ),
      );
    }
  }

  @override
  void dispose() {
    openAnalyticsRequest.removeListener(_openAnalytics);
    super.dispose();
  }

  void _goToTab(int index) {
    if (index >= 0 && index < _pages.length) {
      setState(() => _selectedIndex = index);
    }
  }

  static const List<_NavItem> _navItems = [
    _NavItem(
      icon: Icons.dashboard_outlined,
      activeIcon: Icons.dashboard,
      label: 'Dasbor',
      tooltip: 'Dasbor',
    ),
    _NavItem(
      icon: Icons.smart_toy_outlined,
      activeIcon: Icons.smart_toy,
      label: 'Asisten AI',
      tooltip: 'Asisten SIMANJA (AI)',
    ),
    _NavItem(
      icon: Icons.swap_horiz_outlined,
      activeIcon: Icons.swap_horiz,
      label: 'Transaksi',
      tooltip: 'Tambah & Kelola Transaksi',
    ),
    _NavItem(
      icon: Icons.bar_chart_outlined,
      activeIcon: Icons.bar_chart,
      label: 'Analitik',
      tooltip: 'Analitik & Data',
    ),
    _NavItem(
      icon: Icons.person_outline,
      activeIcon: Icons.person,
      label: 'Profil',
      tooltip: 'Profil & Pengaturan',
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.of(context).size;
    final isWide =
        size.width >= 600 ||
        MediaQuery.of(context).orientation == Orientation.landscape;

    // PopScope: konsumsi Back saat bukan di tab Dasbor → kembali ke Dasbor.
    // Saat di Dasbor, Back diteruskan ke sistem.
    return PopScope(
      canPop: _selectedIndex == 0,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _selectedIndex != 0) {
          setState(() => _selectedIndex = 0);
        }
      },
      child: isWide
          ? _WideLayout(
              pages: _pages,
              stackKey: _stackKey,
              selectedIndex: _selectedIndex,
              navItems: _navItems,
              onSelect: _goToTab,
            )
          : _NarrowLayout(
              pages: _pages,
              stackKey: _stackKey,
              selectedIndex: _selectedIndex,
              navItems: _navItems,
              onSelect: _goToTab,
            ),
    );
  }
}

// ── Layout portrait/narrow ────────────────────────────────────────────────

class _NarrowLayout extends StatelessWidget {
  final List<Widget> pages;
  final GlobalKey stackKey;
  final int selectedIndex;
  final List<_NavItem> navItems;
  final ValueChanged<int> onSelect;

  const _NarrowLayout({
    required this.pages,
    required this.stackKey,
    required this.selectedIndex,
    required this.navItems,
    required this.onSelect,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    return Scaffold(
      body: IndexedStack(key: stackKey, index: selectedIndex, children: pages),
      bottomNavigationBar: Container(
        decoration: BoxDecoration(
          border: Border(
            top: BorderSide(color: theme.dividerColor, width: 0.5),
          ),
        ),
        child: SafeArea(
          top: false,
          child: BottomNavigationBar(
            type: BottomNavigationBarType.fixed,
            currentIndex: selectedIndex,
            onTap: onSelect,
            backgroundColor:
                theme.bottomNavigationBarTheme.backgroundColor ?? cs.surface,
            selectedItemColor:
                theme.bottomNavigationBarTheme.selectedItemColor ?? cs.primary,
            unselectedItemColor:
                theme.bottomNavigationBarTheme.unselectedItemColor ??
                cs.onSurfaceVariant,
            showSelectedLabels: true,
            showUnselectedLabels: true,
            items: navItems
                .map(
                  (n) => BottomNavigationBarItem(
                    icon: Icon(n.icon),
                    activeIcon: Icon(n.activeIcon),
                    label: n.label,
                    tooltip: n.tooltip,
                  ),
                )
                .toList(),
            selectedLabelStyle: GoogleFonts.lato(
              fontSize: 11,
              fontWeight: FontWeight.w700,
            ),
            unselectedLabelStyle: GoogleFonts.lato(
              fontSize: 11,
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }
}

// ── Layout landscape/wide ─────────────────────────────────────────────────

class _WideLayout extends StatelessWidget {
  final List<Widget> pages;
  final GlobalKey stackKey;
  final int selectedIndex;
  final List<_NavItem> navItems;
  final ValueChanged<int> onSelect;

  const _WideLayout({
    required this.pages,
    required this.stackKey,
    required this.selectedIndex,
    required this.navItems,
    required this.onSelect,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    return Scaffold(
      body: SafeArea(
        child: Row(
          children: [
            // NavigationRail di sisi kiri untuk landscape/tablet
            LayoutBuilder(
              builder: (context, constraints) {
                return SingleChildScrollView(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      minHeight: constraints.maxHeight,
                    ),
                    child: IntrinsicHeight(
                      child: NavigationRail(
                        selectedIndex: selectedIndex,
                        onDestinationSelected: onSelect,
                        labelType: NavigationRailLabelType.all,
                        backgroundColor: cs.surface,
                        selectedIconTheme: IconThemeData(color: cs.primary),
                        unselectedIconTheme: IconThemeData(
                          color: cs.onSurfaceVariant,
                        ),
                        selectedLabelTextStyle: GoogleFonts.lato(
                          color: cs.primary,
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                        ),
                        unselectedLabelTextStyle: GoogleFonts.lato(
                          color: cs.onSurfaceVariant,
                          fontSize: 11,
                          fontWeight: FontWeight.w500,
                        ),
                        leading: const SizedBox(height: 8),
                        destinations: navItems
                            .map(
                              (n) => NavigationRailDestination(
                                icon: Tooltip(
                                  message: n.tooltip,
                                  child: Icon(n.icon),
                                ),
                                selectedIcon: Tooltip(
                                  message: n.tooltip,
                                  child: Icon(n.activeIcon),
                                ),
                                label: Text(n.label),
                              ),
                            )
                            .toList(),
                      ),
                    ),
                  ),
                );
              },
            ),
            // Divider vertikal
            VerticalDivider(width: 1, thickness: 1, color: theme.dividerColor),
            // Konten halaman
            Expanded(
              child: IndexedStack(
                key: stackKey,
                index: selectedIndex,
                children: pages,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ── Gabungan Analitik + Tabel Data ────────────────────────────────────────

/// B5: Gabung Analitik (grafik) dan Data (tabel) dalam satu halaman
/// dengan TabBar dua tab: "Grafik" / "Tabel".
class _AnalyticsDataPage extends StatelessWidget {
  const _AnalyticsDataPage();

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 2,
      child: Column(
        children: [
          Material(
            color:
                Theme.of(context).appBarTheme.backgroundColor ??
                Theme.of(context).colorScheme.surface,
            child: SafeArea(
              bottom: false,
              child: TabBar(
                labelColor: Theme.of(context).colorScheme.primary,
                unselectedLabelColor: Theme.of(context)
                    .colorScheme
                    .onSurfaceVariant,
                labelStyle: GoogleFonts.lato(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                ),
                tabs: const [
                  Tab(text: 'Grafik'),
                  Tab(text: 'Tabel'),
                ],
              ),
            ),
          ),
          const Expanded(
            child: TabBarView(children: [AnalyticsPage(), DataTablePage()]),
          ),
        ],
      ),
    );
  }
}

// ── Data model navigasi ───────────────────────────────────────────────────

class _NavItem {
  final IconData icon;
  final IconData activeIcon;
  final String label;
  final String tooltip;

  const _NavItem({
    required this.icon,
    required this.activeIcon,
    required this.label,
    required this.tooltip,
  });
}

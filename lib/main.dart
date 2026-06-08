import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'services/storage_service.dart';
import 'services/notification_service.dart';
import 'screens/dashboard_screen.dart';
import 'screens/accounts_screen.dart';
import 'screens/bulk_apply_screen.dart';
import 'screens/bulk_result_screen.dart';
import 'screens/settings_screen.dart';
import 'theme/app_theme.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
    statusBarIconBrightness: Brightness.dark,
  ));
  final storage = await StorageService.getInstance();
  await NotificationService.instance.initialize();
  final themeNotifier = ThemeNotifier(storage.isDarkMode);

  runApp(
    ChangeNotifierProvider.value(
      value: themeNotifier,
      child: NepseIpoApp(storage: storage),
    ),
  );
}

class NepseIpoApp extends StatelessWidget {
  final StorageService storage;
  const NepseIpoApp({super.key, required this.storage});

  @override
  Widget build(BuildContext context) {
    final themeMode = context.watch<ThemeNotifier>().mode;
    // Update status bar icons based on theme
    SystemChrome.setSystemUIOverlayStyle(SystemUiOverlayStyle(
      statusBarIconBrightness: themeMode == ThemeMode.dark ? Brightness.light : Brightness.dark,
      systemNavigationBarColor: themeMode == ThemeMode.dark ? AppTheme.darkSurface : AppTheme.surface,
      systemNavigationBarIconBrightness: themeMode == ThemeMode.dark ? Brightness.light : Brightness.dark,
    ));
    return MaterialApp(
      title: 'NEPSE IPO',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light,
      darkTheme: AppTheme.dark,
      themeMode: themeMode,
      home: MainShell(storage: storage),
    );
  }
}

class MainShell extends StatefulWidget {
  final StorageService storage;
  const MainShell({super.key, required this.storage});
  @override State<MainShell> createState() => _MainShellState();
}

class _MainShellState extends State<MainShell> {
  int _index = 0;

  late final List<Widget> _screens = [
    DashboardScreen(storage: widget.storage),
    BulkApplyScreen(storage: widget.storage),
    BulkResultScreen(storage: widget.storage),
    AccountsScreen(storage: widget.storage),
    SettingsScreen(storage: widget.storage),
  ];

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: IndexedStack(index: _index, children: _screens),
      bottomNavigationBar: _BottomNav(
        current: _index,
        onTap: (i) { HapticFeedback.selectionClick(); setState(() => _index = i); },
      ),
    );
  }
}

// ── Bottom Nav ────────────────────────────────────────────────────────────────
class _BottomNav extends StatelessWidget {
  final int current;
  final ValueChanged<int> onTap;
  const _BottomNav({required this.current, required this.onTap});

  static const _items = [
    (Icons.grid_view_rounded,        Icons.grid_view_rounded,        'Overview'),
    (Icons.send_outlined,             Icons.send_rounded,             'Apply'),
    (Icons.checklist_rounded,         Icons.checklist_rounded,        'Results'),
    (Icons.person_outline_rounded,    Icons.person_rounded,           'Accounts'),
    (Icons.settings_outlined,         Icons.settings_rounded,         'Settings'),
  ];

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: context.appSurface,
        border: Border(top: BorderSide(color: context.appBorder, width: 0.5)),
      ),
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: 56,
          child: Row(
            children: _items.asMap().entries.map((e) {
              final active = current == e.key;
              final (inactiveIcon, activeIcon, label) = e.value;
              return Expanded(
                child: GestureDetector(
                  onTap: () => onTap(e.key),
                  behavior: HitTestBehavior.opaque,
                  child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                    AnimatedSwitcher(
                      duration: const Duration(milliseconds: 180),
                      transitionBuilder: (child, anim) => ScaleTransition(scale: anim, child: child),
                      child: Icon(active ? activeIcon : inactiveIcon,
                        key: ValueKey(active), size: 21,
                        color: active ? context.appAccent : context.appInkLight),
                    ),
                    const SizedBox(height: 3),
                    AnimatedDefaultTextStyle(
                      duration: const Duration(milliseconds: 180),
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: active ? FontWeight.w700 : FontWeight.w400,
                        color: active ? context.appAccent : context.appInkLight,
                      ),
                      child: Text(label),
                    ),
                  ]),
                ),
              );
            }).toList(),
          ),
        ),
      ),
    );
  }
}

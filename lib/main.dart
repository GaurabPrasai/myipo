import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:local_auth/local_auth.dart';
import 'package:provider/provider.dart';
import 'services/storage_service.dart';
import 'services/notification_service.dart';
import 'services/ipo_api_service.dart';
import 'screens/dashboard_screen.dart';
import 'screens/accounts_screen.dart';
import 'screens/bulk_apply_screen.dart';
import 'screens/bulk_result_screen.dart';
import 'screens/settings_screen.dart';
import 'theme/app_theme.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.dark,
    ),
  );
  final storage = await StorageService.getInstance();
  await NotificationService.instance.initialize();

  // NEW: Initialize the IPO API service with authentication
  try {
    await dotenv.load(fileName: ".env");
    await IpoApiService.initialize();
    // final webService = WebService();
    // await webService.initializeHeadlessWebView();

    print('IPO API Service initialized successfully');
  } catch (e) {
    print('IPO API Service initialization failed: $e');
  }

  // Detect system theme if user hasn't set a preference
  bool isDarkMode = storage.isDarkMode;
  if (!storage.hasDarkModePreference()) {
    // Use system brightness as default
    final brightness = MediaQueryData.fromView(
      WidgetsBinding.instance.window.platformDispatcher.views.first,
    ).platformBrightness;
    isDarkMode = brightness == Brightness.dark;
  }

  final themeNotifier = ThemeNotifier(isDarkMode);

  runApp(
    ChangeNotifierProvider.value(
      value: themeNotifier,
      child: NepseIpoApp(storage: storage),
    ),
  );
}

// OPTIMIZED: Use Selector to watch only themeMode, not entire tree
class NepseIpoApp extends StatelessWidget {
  final StorageService storage;
  const NepseIpoApp({super.key, required this.storage});

  @override
  Widget build(BuildContext context) {
    // Only rebuild when themeMode changes, NOT when other theme properties change
    return Selector<ThemeNotifier, ThemeMode>(
      selector: (_, notifier) => notifier.mode,
      builder: (context, themeMode, _) {
        return MaterialApp(
          title: 'NEPSE IPO',
          debugShowCheckedModeBanner: false,
          theme: AppTheme.light,
          darkTheme: AppTheme.dark,
          themeMode: themeMode,
          home: AppLockGate(storage: storage),
        );
      },
    );
  }
}

class AppLockGate extends StatefulWidget {
  final StorageService storage;
  const AppLockGate({super.key, required this.storage});

  @override
  State<AppLockGate> createState() => _AppLockGateState();
}

class _AppLockGateState extends State<AppLockGate> with WidgetsBindingObserver {
  final _auth = LocalAuthentication();
  bool _unlocked = false;
  bool _authenticating = false;
  String? _error;
  ThemeMode _lastAppliedTheme = ThemeMode.light; // ✅ Track last applied theme

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // Don't call Theme.of(context) here - not safe in initState!
    // Let didChangeDependencies handle it
    if (widget.storage.biometricEnabled) {
      _unlock();
    } else {
      _unlocked = true;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused && widget.storage.biometricEnabled) {
      setState(() => _unlocked = false);
    } else if (state == AppLifecycleState.resumed &&
        widget.storage.biometricEnabled &&
        !_unlocked) {
      _unlock();
    }
  }

  // Only update SystemChrome when theme actually changes
  void _updateSystemUIStyle() {
    final brightness = Theme.of(context).brightness;
    SystemChrome.setSystemUIOverlayStyle(
      SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: brightness == Brightness.dark
            ? Brightness.light
            : Brightness.dark,
        systemNavigationBarColor: brightness == Brightness.dark
            ? AppTheme.darkSurface
            : AppTheme.surface,
        systemNavigationBarIconBrightness: brightness == Brightness.dark
            ? Brightness.light
            : Brightness.dark,
      ),
    );
  }

  // Called when theme changes to update system UI
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final currentTheme = Theme.of(context).brightness == Brightness.dark
        ? ThemeMode.dark
        : ThemeMode.light;

    // Only update if theme actually changed
    if (currentTheme != _lastAppliedTheme) {
      _lastAppliedTheme = currentTheme;
      _updateSystemUIStyle();
    }
  }

  Future<void> _unlock() async {
    if (!widget.storage.biometricEnabled) {
      setState(() => _unlocked = true);
      return;
    }
    if (_authenticating) return;
    setState(() {
      _authenticating = true;
      _error = null;
    });
    try {
      final ok = await _auth.authenticate(
        localizedReason: 'Unlock NEPSE IPO',
        options: const AuthenticationOptions(
          biometricOnly: false,
          stickyAuth: true,
        ),
      );
      if (mounted) {
        setState(() {
          _unlocked = ok;
          _authenticating = false;
          _error = ok ? null : 'Authentication cancelled';
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _authenticating = false;
          _error = 'Biometric lock is not available right now';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_unlocked) return MainShell(storage: widget.storage);
    return Scaffold(
      backgroundColor: context.appBg,
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 72,
                height: 72,
                decoration: BoxDecoration(
                  color: context.appSurfaceAlt,
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  Icons.fingerprint_rounded,
                  size: 38,
                  color: context.appAccent,
                ),
              ),
              const SizedBox(height: 18),
              Text(
                'App locked',
                style: TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w700,
                  color: context.appInk,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                _error ?? 'Confirm your device lock to continue',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 14, color: context.appInkMuted),
              ),
              const SizedBox(height: 22),
              ElevatedButton.icon(
                onPressed: _authenticating ? null : _unlock,
                icon: _authenticating
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.lock_open_rounded, size: 18),
                label: Text(_authenticating ? 'Unlocking...' : 'Unlock'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class MainShell extends StatefulWidget {
  final StorageService storage;
  const MainShell({super.key, required this.storage});
  @override
  State<MainShell> createState() => _MainShellState();
}

class _MainShellState extends State<MainShell> {
  int _index = 0;

  late final List<Widget> _screens = [
    DashboardScreen(storage: widget.storage, onNavigate: _setIndex),
    BulkApplyScreen(storage: widget.storage),
    BulkResultScreen(storage: widget.storage),
    AccountsScreen(storage: widget.storage),
    SettingsScreen(storage: widget.storage),
  ];

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: IndexedStack(index: _index, children: _screens),
      bottomNavigationBar: _BottomNav(current: _index, onTap: _setIndex),
    );
  }

  void _setIndex(int i) {
    HapticFeedback.selectionClick();
    setState(() => _index = i);
  }
}

// ── Bottom Nav ────────────────────────────────────────────────────────────────
class _BottomNav extends StatelessWidget {
  final int current;
  final ValueChanged<int> onTap;
  const _BottomNav({required this.current, required this.onTap});

  static const _items = [
    (Icons.grid_view_rounded, Icons.grid_view_rounded, 'Overview'),
    (Icons.send_outlined, Icons.send_rounded, 'Apply'),
    (Icons.checklist_rounded, Icons.checklist_rounded, 'Results'),
    (Icons.person_outline_rounded, Icons.person_rounded, 'Accounts'),
    (Icons.settings_outlined, Icons.settings_rounded, 'Settings'),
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
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      AnimatedSwitcher(
                        duration: const Duration(milliseconds: 180),
                        transitionBuilder: (child, anim) =>
                            ScaleTransition(scale: anim, child: child),
                        child: Icon(
                          active ? activeIcon : inactiveIcon,
                          key: ValueKey(active),
                          size: 21,
                          color: active
                              ? context.appAccent
                              : context.appInkLight,
                        ),
                      ),
                      const SizedBox(height: 3),
                      AnimatedDefaultTextStyle(
                        duration: const Duration(milliseconds: 180),
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: active
                              ? FontWeight.w700
                              : FontWeight.w400,
                          color: active
                              ? context.appAccent
                              : context.appInkLight,
                        ),
                        child: Text(label),
                      ),
                    ],
                  ),
                ),
              );
            }).toList(),
          ),
        ),
      ),
    );
  }
}

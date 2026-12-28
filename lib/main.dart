import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:local_auth/local_auth.dart';
import 'package:provider/provider.dart';
import 'models/ipo.dart';
import 'services/ipo_api_service.dart';
import 'services/push_service.dart';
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
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.dark,
    ),
  );
  final storage = await StorageService.getInstance();
  IpoApiService.instance.attachStorage(storage);
  await Firebase.initializeApp();
  FirebaseMessaging.onBackgroundMessage(firebaseMessagingBackgroundHandler);
  await NotificationService.instance.initialize();

  // Never block launch on network calls; MeroShare auth happens lazily.
  final themeNotifier = ThemeNotifier(storage.themeMode);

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
          title: 'myIpo',
          debugShowCheckedModeBanner: false,
          theme: AppTheme.light,
          darkTheme: AppTheme.dark,
          themeMode: themeMode,
          builder: (context, child) => MediaQuery.withClampedTextScaling(
            maxScaleFactor: 1.4,
            child: child ?? const SizedBox.shrink(),
          ),
          home: AppLockGate(storage: storage),
        );
      },
    );
  }
}

class AppLockGate extends StatefulWidget {
  final StorageService storage;
  final Duration gracePeriod;
  final Widget? child;
  final Future<bool> Function()? authenticate;
  final DateTime Function()? now;

  const AppLockGate({
    super.key,
    required this.storage,
    this.gracePeriod = const Duration(seconds: 30),
    this.child,
    this.authenticate,
    this.now,
  });

  @override
  State<AppLockGate> createState() => _AppLockGateState();
}

class _AppLockGateState extends State<AppLockGate> with WidgetsBindingObserver {
  final _auth = LocalAuthentication();
  bool _unlocked = false;
  bool _hasUnlockedOnce = false;
  bool _authenticating = false;
  DateTime? _pausedAt;
  String? _error;
  ThemeMode? _lastAppliedTheme;
  late final Widget _child = widget.child ?? MainShell(storage: widget.storage);

  DateTime _currentTime() => (widget.now ?? DateTime.now)();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (widget.storage.biometricEnabled) {
      _unlock();
    } else {
      _unlocked = true;
      _hasUnlockedOnce = true;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      if (widget.storage.biometricEnabled && _unlocked) {
        _pausedAt ??= _currentTime();
      }
    } else if (state == AppLifecycleState.resumed) {
      if (!widget.storage.biometricEnabled) {
        _pausedAt = null;
        if (!_unlocked && mounted) {
          setState(() {
            _unlocked = true;
            _hasUnlockedOnce = true;
          });
        }
        return;
      }
      final pausedAt = _pausedAt;
      _pausedAt = null;
      if (_unlocked) {
        if (pausedAt != null &&
            _currentTime().difference(pausedAt) >= widget.gracePeriod) {
          if (mounted) setState(() => _unlocked = false);
          _unlock();
        }
      } else {
        _unlock();
      }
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
      setState(() {
        _unlocked = true;
        _hasUnlockedOnce = true;
      });
      return;
    }
    if (_authenticating) return;
    setState(() {
      _authenticating = true;
      _error = null;
    });
    try {
      final authenticator = widget.authenticate;
      final ok = authenticator != null
          ? await authenticator()
          : await _auth.authenticate(
              localizedReason: 'Unlock myIpo',
              options: const AuthenticationOptions(
                biometricOnly: false,
                stickyAuth: true,
              ),
            );
      if (mounted) {
        setState(() {
          _unlocked = ok;
          if (ok) _hasUnlockedOnce = true;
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
    return Stack(
      fit: StackFit.expand,
      children: [
        if (_hasUnlockedOnce)
          Offstage(
            offstage: !_unlocked,
            child: TickerMode(
              enabled: _unlocked,
              child: AbsorbPointer(
                absorbing: !_unlocked,
                child: _child,
              ),
            ),
          ),
        if (!_unlocked) _buildLockScreen(context),
      ],
    );
  }

  Widget _buildLockScreen(BuildContext context) {
    final hasError = _error != null;
    return Scaffold(
      backgroundColor: context.appBg,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(28),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 340),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 76,
                    height: 76,
                    decoration: BoxDecoration(
                      color: context.appAccentLight,
                      borderRadius: BorderRadius.circular(24),
                      border: Border.all(
                        color: context.appAccent.withValues(alpha: 0.16),
                      ),
                    ),
                    child: Icon(
                      Icons.fingerprint_rounded,
                      size: 38,
                      color: context.appAccent,
                    ),
                  ),
                  const SizedBox(height: 22),
                  Text(
                    'App locked',
                    style: TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.3,
                      color: context.appInk,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    _error ?? 'Confirm your device lock to continue',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 14,
                      height: 1.4,
                      fontWeight: hasError ? FontWeight.w600 : FontWeight.w400,
                      color: hasError ? context.appError : context.appInkMuted,
                    ),
                  ),
                  const SizedBox(height: 28),
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton.icon(
                      onPressed: _authenticating ? null : _unlock,
                      style: ElevatedButton.styleFrom(
                        minimumSize: const Size.fromHeight(52),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(16),
                        ),
                      ),
                      icon: _authenticating
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Icon(Icons.lock_open_rounded, size: 18),
                      label: Text(_authenticating ? 'Unlocking...' : 'Unlock'),
                    ),
                  ),
                ],
              ),
            ),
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
  final ValueNotifier<Ipo?> _applyIpoRequest = ValueNotifier<Ipo?>(null);
  final ValueNotifier<ResultTabRequest?> _resultTabRequest =
      ValueNotifier<ResultTabRequest?>(null);

  // Lazy-mount non-active tabs on first visit so cold start builds Overview only.
  final List<Widget?> _tabs = List<Widget?>.filled(5, null);

  Widget _buildTab(int i) => switch (i) {
    0 => DashboardScreen(
      storage: widget.storage,
      onNavigate: _setIndex,
      onOpenIpo: _openIpoForApply,
      onOpenResult: _openResultFromDashboard,
    ),
    1 => BulkApplyScreen(
      storage: widget.storage,
      prefillIpo: _applyIpoRequest,
      onAddAccount: () => _setIndex(3),
    ),
    2 => BulkResultScreen(
      storage: widget.storage,
      tabRequest: _resultTabRequest,
    ),
    3 => AccountsScreen(storage: widget.storage),
    _ => SettingsScreen(storage: widget.storage),
  };

  Widget _ensureTab(int i) => _tabs[i] ??= _buildTab(i);

  void _openIpoForApply(Ipo ipo) {
    _applyIpoRequest.value = ipo;
    _setIndex(1);
  }

  void _openResultFromDashboard([Ipo? ipo]) {
    final hasVerified = widget.storage.getAccounts().any(
          (a) => a.isVerified && a.hasCredentials && a.isActive,
        );
    _resultTabRequest.value = ResultTabRequest(
      tabIndex: hasVerified ? 0 : 1,
      guestIssueId: ipo?.id,
      issueSymbol: ipo?.symbol,
      companyName: ipo?.companyName,
    );
    _setIndex(2);
  }

  void _handlePushDeepLink(PushDeepLink link) {
    if (!mounted) return;
    if (link.type == 'ipo_result') {
      final hasVerified = widget.storage.getAccounts().any(
            (a) => a.isVerified && a.hasCredentials && a.isActive,
          );
      _resultTabRequest.value = ResultTabRequest(
        tabIndex: hasVerified ? 0 : 1,
        guestIssueId: link.issueId.isNotEmpty ? link.issueId : null,
        issueSymbol: link.symbol.isNotEmpty ? link.symbol : null,
      );
      _setIndex(2);
      return;
    }

    final open = widget.storage.getCachedOpenIpos() ?? const <Ipo>[];
    Ipo? match;
    for (final ipo in open) {
      if ((link.issueId.isNotEmpty && ipo.id == link.issueId) ||
          (link.symbol.isNotEmpty &&
              ipo.symbol.toLowerCase() == link.symbol.toLowerCase())) {
        match = ipo;
        break;
      }
    }
    if (match != null) {
      _openIpoForApply(match);
    } else {
      _setIndex(1);
    }
  }

  @override
  void initState() {
    super.initState();
    _ensureTab(0);
    PushService.instance.initialize(onDeepLink: _handlePushDeepLink);
  }

  @override
  void dispose() {
    PushService.instance.dispose();
    _applyIpoRequest.dispose();
    _resultTabRequest.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: _index == 0,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _setIndex(0);
      },
      child: Scaffold(
        body: IndexedStack(
          index: _index,
          children: List<Widget>.generate(
            5,
            (i) => _tabs[i] ?? const SizedBox.shrink(),
          ),
        ),
        bottomNavigationBar: _BottomNav(current: _index, onTap: _setIndex),
      ),
    );
  }

  void _setIndex(int i) {
    if (i == _index) return;
    HapticFeedback.selectionClick();
    setState(() {
      _ensureTab(i);
      _index = i;
    });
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
        border: Border(
          top: BorderSide(color: context.appBorder, width: 0.7),
        ),
        boxShadow: context.isDark
            ? null
            : const [
                BoxShadow(
                  color: Color(0x0A1A1917),
                  blurRadius: 18,
                  offset: Offset(0, -6),
                ),
              ],
      ),
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: 64,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            child: Row(
              children: _items.asMap().entries.map((e) {
                final index = e.key;
                final active = current == index;
                final (inactiveIcon, activeIcon, label) = e.value;
                return Expanded(
                  child: Semantics(
                    button: true,
                    selected: active,
                    label: label,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 3),
                      child: Material(
                        color: Colors.transparent,
                        child: InkWell(
                          onTap: () => onTap(index),
                          borderRadius: BorderRadius.circular(16),
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 220),
                            curve: Curves.easeOutCubic,
                            decoration: BoxDecoration(
                              color: active
                                  ? context.appAccentLight
                                  : Colors.transparent,
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(
                                color: active
                                    ? context.appAccent.withValues(alpha: 0.14)
                                    : Colors.transparent,
                              ),
                            ),
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                AnimatedSwitcher(
                                  duration: const Duration(milliseconds: 180),
                                  switchInCurve: Curves.easeOut,
                                  switchOutCurve: Curves.easeIn,
                                  transitionBuilder: (child, anim) =>
                                      ScaleTransition(
                                        scale: anim,
                                        child: FadeTransition(
                                          opacity: anim,
                                          child: child,
                                        ),
                                      ),
                                  child: Icon(
                                    active ? activeIcon : inactiveIcon,
                                    key: ValueKey('$index-$active'),
                                    size: 21,
                                    color: active
                                        ? context.appAccent
                                        : context.appInkMuted,
                                  ),
                                ),
                                const SizedBox(height: 3),
                                AnimatedDefaultTextStyle(
                                  duration: const Duration(milliseconds: 180),
                                  style: AppTheme.sans(
                                    fontSize: 10.5,
                                    height: 1.1,
                                    fontWeight: active
                                        ? FontWeight.w700
                                        : FontWeight.w500,
                                    color: active
                                        ? context.appAccent
                                        : context.appInkMuted,
                                  ),
                                  child: Text(
                                    label,
                                    maxLines: 1,
                                    softWrap: false,
                                    overflow: TextOverflow.fade,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              }).toList(),
            ),
          ),
        ),
      ),
    );
  }
}

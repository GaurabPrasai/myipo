import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:local_auth/local_auth.dart';
import 'package:provider/provider.dart';
import '../services/ipo_api_service.dart';
import '../services/push_service.dart';
import '../services/storage_service.dart';
import '../services/notification_service.dart';
import '../theme/app_theme.dart';
import '../widgets/backup_settings.dart';
import '../widgets/shared_widgets.dart';

// Tracks pubspec.yaml `version`; override at build time with --dart-define=APP_VERSION=...
const String _appVersion = String.fromEnvironment(
  'APP_VERSION',
  defaultValue: '0.1.0',
);

class SettingsScreen extends StatefulWidget {
  final StorageService storage;
  const SettingsScreen({super.key, required this.storage});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final _auth = LocalAuthentication();
  bool _biometricAvailable = false;

  static const _themeModes = [
    ThemeMode.system,
    ThemeMode.light,
    ThemeMode.dark,
  ];

  @override
  void initState() {
    super.initState();
    widget.storage.addListener(_onStorageChanged);
    _checkBiometric();
  }

  @override
  void dispose() {
    widget.storage.removeListener(_onStorageChanged);
    super.dispose();
  }

  void _onStorageChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _checkBiometric() async {
    try {
      final available = await _auth.canCheckBiometrics;
      final supported = await _auth.isDeviceSupported();
      if (mounted) {
        setState(() => _biometricAvailable = available || supported);
      }
    } catch (_) {}
  }

  Future<void> _toggleBiometric(bool v) async {
    try {
      final ok = await _auth.authenticate(
        localizedReason: v
            ? 'Confirm device lock to enable app lock'
            : 'Authenticate to disable app lock',
        options: const AuthenticationOptions(
          biometricOnly: false,
          stickyAuth: true,
        ),
      );
      if (!ok) {
        return;
      }
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Device authentication not available'),
        ),
      );
      return;
    }
    await widget.storage.setBiometric(v);
    if (!mounted) return;
    setState(() {});
    HapticFeedback.lightImpact();
  }

  Future<void> _toggleNotifications(bool v) async {
    if (v) {
      final granted = await NotificationService.instance.requestPermission();
      if (!granted) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Enable notifications in device settings'),
          ),
        );
        return;
      }
    }
    try {
      await PushService.instance.setAlertsEnabled(v);
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Could not update alert subscriptions right now'),
        ),
      );
      return;
    }
    await widget.storage.setNotificationsEnabled(v);
    if (!mounted) return;
    setState(() {});
    HapticFeedback.lightImpact();
  }

  Future<void> _selectThemeMode(ThemeMode mode) async {
    final notifier = context.read<ThemeNotifier>();
    await widget.storage.setThemeMode(mode);
    notifier.setMode(mode);
    HapticFeedback.lightImpact();
  }

  Future<void> _clearData() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Clear all data'),
        content: const Text(
          'This removes all accounts, trades, and settings from this device. This cannot be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(
              'Cancel',
              style: TextStyle(color: ctx.appInkMuted),
            ),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(
              'Clear all data',
              style: TextStyle(color: ctx.appError),
            ),
          ),
        ],
      ),
    );
    if (ok != true) return;
    if (widget.storage.biometricEnabled) {
      try {
        final authed = await _auth.authenticate(
          localizedReason: 'Authenticate to clear all local data',
          options: const AuthenticationOptions(
            biometricOnly: false,
            stickyAuth: true,
          ),
        );
        if (!authed) return;
      } catch (_) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Authentication required to clear data'),
          ),
        );
        return;
      }
    }
    if (!mounted) return;
    final themeNotifier = context.read<ThemeNotifier>();
    IpoApiService.instance.clearAllTokens();
    try {
      await PushService.instance.setAlertsEnabled(false);
    } catch (_) {}
    await widget.storage.clearAll();
    themeNotifier.setMode(ThemeMode.system);
    if (!mounted) return;
    setState(() {});
    HapticFeedback.heavyImpact();
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('All data cleared')),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.storage;
    final themeMode = context.watch<ThemeNotifier>().mode;
    final notif = s.notificationsEnabled;
    final biometric = s.biometricEnabled;
    final accountCount = s.getAccounts().length;
    final accountSummary = accountCount == 0
        ? 'No accounts added yet'
        : '$accountCount ${accountCount == 1 ? 'account' : 'accounts'} saved';
    final selectedThemeIndex = switch (themeMode) {
      ThemeMode.system => 0,
      ThemeMode.light => 1,
      ThemeMode.dark => 2,
    };
    final canPop = Navigator.of(context).canPop();

    return Scaffold(
      backgroundColor: context.appBg,
      appBar: AppBar(
        titleSpacing: canPop ? 4 : 20,
        title: const Text('Settings'),
      ),
      body: ListView(
        padding: EdgeInsets.fromLTRB(
          20,
          12,
          20,
          28 + MediaQuery.paddingOf(context).bottom,
        ),
        children: [
          // ── Security summary header ─────────────────────────────────
          _SecuritySummaryCard(accountSummary: accountSummary),
          const SizedBox(height: 22),

          // ── Appearance ──────────────────────────────────────────────
          _Section(
            title: 'Appearance',
            children: [
              SettingsRow(
                icon: context.isDark
                    ? Icons.dark_mode_rounded
                    : Icons.light_mode_rounded,
                title: 'Theme',
                subtitle: switch (themeMode) {
                  ThemeMode.system => 'Following your phone',
                  ThemeMode.light => 'Always light',
                  ThemeMode.dark => 'Always dark',
                },
                iconColor: context.isDark
                    ? context.appAccent
                    : context.appWarning,
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
                child: SegmentedTabs(
                  labels: const ['System', 'Light', 'Dark'],
                  selectedIndex: selectedThemeIndex,
                  onChanged: (i) => _selectThemeMode(_themeModes[i]),
                ),
              ),
            ],
          ),
          const SizedBox(height: 20),

          // ── Security ────────────────────────────────────────────────
          _Section(
            title: 'Security',
            children: [
              SettingsRow(
                icon: Icons.fingerprint_rounded,
                title: 'Biometric lock',
                subtitle: _biometricAvailable
                    ? (biometric
                          ? 'Locks when you leave the app'
                          : 'Require your fingerprint or screen lock')
                    : 'Not available on this device',
                iconColor: context.appSuccess,
                onTap: _biometricAvailable
                    ? () => _toggleBiometric(!biometric)
                    : null,
                trailing: _biometricAvailable
                    ? Switch(value: biometric, onChanged: _toggleBiometric)
                    : Icon(
                        Icons.block_rounded,
                        size: 18,
                        color: context.appInkLight,
                      ),
              ),
            ],
          ),
          const SizedBox(height: 20),

          // ── Notifications ────────────────────────────────────────────
          _Section(
            title: 'Notifications',
            children: [
              SettingsRow(
                icon: Icons.notifications_outlined,
                title: 'IPO alerts',
                subtitle: 'Openings, closings and results',
                iconColor: context.appWarning,
                onTap: () => _toggleNotifications(!notif),
                trailing: Switch(
                  value: notif,
                  onChanged: _toggleNotifications,
                ),
              ),
              if (notif) ...[
                const FlatDivider(indent: 66, endIndent: 16),
                SettingsRow(
                  icon: Icons.notifications_active_outlined,
                  title: 'Reset seen IPOs',
                  subtitle: 'Re-notify for all current open IPOs',
                  iconColor: context.appAccent,
                  onTap: () async {
                    await widget.storage.clearSeenIpos();
                    HapticFeedback.lightImpact();
                    if (!context.mounted) return;
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        content: Text('Reset — you will be re-notified'),
                      ),
                    );
                  },
                ),
              ],
            ],
          ),
          const SizedBox(height: 20),

          // ── Backup ──────────────────────────────────────────────────
          _Section(
            title: 'Backup and import',
            children: [BackupSettings(storage: s)],
          ),
          const SizedBox(height: 20),

          // ── Data ────────────────────────────────────────────────────
          _Section(
            title: 'Data',
            children: [
              SettingsRow(
                icon: Icons.delete_outline_rounded,
                title: 'Clear all data',
                subtitle: 'Remove all accounts, trades, and settings',
                iconColor: context.appError,
                onTap: _clearData,
              ),
            ],
          ),
          const SizedBox(height: 20),

          // ── About ───────────────────────────────────────────────────
          _Section(
            title: 'About',
            children: [
              SettingsRow(
                icon: Icons.info_outline_rounded,
                title: 'Version',
                subtitle: _appVersion,
                iconColor: context.appInkMuted,
              ),
              const FlatDivider(indent: 66, endIndent: 16),
              const _PrivacyNote(),
            ],
          ),
        ],
      ),
    );
  }
}

// ── Security summary header ─────────────────────────────────────────────────
class _SecuritySummaryCard extends StatelessWidget {
  final String accountSummary;
  const _SecuritySummaryCard({required this.accountSummary});

  @override
  Widget build(BuildContext context) {
    return HeroCard(
      radius: 18,
      padding: const EdgeInsets.all(16),
      child: Row(
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: context.appHeroInk.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(
              Icons.shield_rounded,
              size: 22,
              color: context.appLime,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Saved on this phone, sent only to MeroShare',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: context.appHeroInk,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  accountSummary,
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.35,
                    color: context.appHeroMuted,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// ── Privacy note ────────────────────────────────────────────────────────────
class _PrivacyNote extends StatelessWidget {
  const _PrivacyNote();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: context.appSurfaceAlt,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(
              Icons.shield_outlined,
              size: 19,
              color: context.appInkMuted,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Privacy',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: context.appInk,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'MeroShare credentials are encrypted and stored on this device only, unless you save an encrypted backup file yourself. Public IPO data and MeroShare endpoints are fetched directly from your device.',
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.45,
                    color: context.appInkMuted,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// ── Section wrapper ───────────────────────────────────────────────────────────
class _Section extends StatelessWidget {
  final String title;
  final List<Widget> children;
  const _Section({required this.title, required this.children});

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionHeader(title: title),
        const SizedBox(height: 10),
        SurfaceCard(
          radius: 18,
          padding: EdgeInsets.zero,
          child: Column(children: children),
        ),
      ],
    );
  }
}

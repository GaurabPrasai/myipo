import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:local_auth/local_auth.dart';
import 'package:provider/provider.dart';
import '../services/ipo_api_service.dart';
import '../services/push_service.dart';
import '../services/storage_service.dart';
import '../services/notification_service.dart';
import '../theme/app_theme.dart';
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
        backgroundColor: ctx.appSurface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
        ),
        title: Text(
          'Clear All Data',
          style: TextStyle(
            fontSize: 17,
            fontWeight: FontWeight.w700,
            color: ctx.appInk,
          ),
        ),
        content: Text(
          'This removes all accounts, trades, and settings from this device. This cannot be undone.',
          style: TextStyle(
            fontSize: 14,
            height: 1.45,
            color: ctx.appInkMuted,
          ),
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
              'Clear',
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

    return Scaffold(
      backgroundColor: context.appBg,
      appBar: AppBar(title: const Text('Settings')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 100),
        children: [
          // ── Security summary header ─────────────────────────────────
          _SecuritySummaryCard(
            isDark: context.isDark,
            accountSummary: accountSummary,
          ),
          const SizedBox(height: 18),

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
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 13),
                child: SizedBox(
                  width: double.infinity,
                  child: SegmentedButton<ThemeMode>(
                    showSelectedIcon: false,
                    segments: const [
                      ButtonSegment<ThemeMode>(
                        value: ThemeMode.system,
                        label: Text('System', maxLines: 1, softWrap: false),
                      ),
                      ButtonSegment<ThemeMode>(
                        value: ThemeMode.light,
                        label: Text('Light', maxLines: 1, softWrap: false),
                      ),
                      ButtonSegment<ThemeMode>(
                        value: ThemeMode.dark,
                        label: Text('Dark', maxLines: 1, softWrap: false),
                      ),
                    ],
                    selected: {themeMode},
                    onSelectionChanged: (selected) {
                      if (selected.isEmpty) return;
                      _selectThemeMode(selected.first);
                    },
                    style: SegmentedButton.styleFrom(
                      backgroundColor: context.appSurfaceAlt,
                      foregroundColor: context.appInkMuted,
                      selectedBackgroundColor: context.appAccentLight,
                      selectedForegroundColor: context.appAccent,
                      side: BorderSide(color: context.appBorder),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      minimumSize: const Size(0, 40),
                      textStyle: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),

          // ── Security ────────────────────────────────────────────────
          _Section(
            title: 'Security',
            children: [
              SettingsRow(
                icon: Icons.fingerprint_rounded,
                title: 'Biometric Lock',
                subtitle: _biometricAvailable
                    ? (biometric
                          ? 'App locked on background'
                          : 'Tap to enable')
                    : 'Not available on this device',
                iconColor: context.appSuccess,
                trailing: _biometricAvailable
                    ? Switch(value: biometric, onChanged: _toggleBiometric)
                    : Icon(
                        Icons.block_rounded,
                        size: 18,
                        color: context.appInkLight,
                      ),
              ),
              const FlatDivider(indent: 64),
              SettingsRow(
                icon: Icons.lock_outline_rounded,
                title: 'Data Storage',
                subtitle: 'Credentials are encrypted on-device only',
                iconColor: context.appAccent,
              ),
            ],
          ),
          const SizedBox(height: 16),

          // ── Notifications ────────────────────────────────────────────
          _Section(
            title: 'Notifications',
            children: [
              SettingsRow(
                icon: Icons.notifications_outlined,
                title: 'IPO Alerts',
                subtitle: notif
                    ? 'New IPOs, closing reminders, results'
                    : 'Off',
                iconColor: context.appWarning,
                trailing: Switch(
                  value: notif,
                  onChanged: _toggleNotifications,
                ),
              ),
              if (notif) ...[
                const FlatDivider(indent: 64),
                SettingsRow(
                  icon: Icons.notifications_active_outlined,
                  title: 'Reset Seen IPOs',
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
          const SizedBox(height: 16),

          // ── Data ────────────────────────────────────────────────────
          _Section(
            title: 'Data',
            children: [
              SettingsRow(
                icon: Icons.delete_outline_rounded,
                title: 'Clear All Data',
                subtitle: 'Remove all accounts, trades, and settings',
                iconColor: context.appError,
                onTap: _clearData,
              ),
            ],
          ),
          const SizedBox(height: 16),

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
              const FlatDivider(indent: 64),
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
  final bool isDark;
  final String accountSummary;
  const _SecuritySummaryCard({
    required this.isDark,
    required this.accountSummary,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            context.appAccent.withValues(alpha: isDark ? 0.22 : 0.10),
            context.appSurface,
          ],
        ),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: context.appBorder),
        boxShadow: context.appCardShadow,
      ),
      child: Row(
        children: [
          Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              color: context.appAccentLight,
              borderRadius: BorderRadius.circular(15),
              border: Border.all(
                color: context.appAccent.withValues(alpha: 0.14),
              ),
            ),
            child: Icon(
              Icons.shield_rounded,
              size: 24,
              color: context.appAccent,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Local-first security',
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: context.appInk,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  '$accountSummary · encrypted on this device',
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.35,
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
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: context.appInkMuted.withValues(alpha: 0.11),
              borderRadius: BorderRadius.circular(11),
            ),
            child: Icon(
              Icons.shield_outlined,
              size: 18,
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
                  'MeroShare credentials are encrypted and stored on this device only. Public IPO data and MeroShare endpoints are fetched directly from your device.',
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
        Padding(
          padding: const EdgeInsets.only(left: 4, bottom: 8),
          child: Text(
            title.toUpperCase(),
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w800,
              letterSpacing: 1.15,
              color: context.appInkMuted,
            ),
          ),
        ),
        SurfaceCard(
          radius: 16,
          padding: EdgeInsets.zero,
          child: Column(children: children),
        ),
      ],
    );
  }
}

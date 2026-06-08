import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:local_auth/local_auth.dart';
import 'package:provider/provider.dart';
import '../services/storage_service.dart';
import '../services/notification_service.dart';
import '../theme/app_theme.dart';
import '../widgets/shared_widgets.dart';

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
    _checkBiometric();
  }

  Future<void> _checkBiometric() async {
    try {
      final available = await _auth.canCheckBiometrics;
      final enrolled  = await _auth.isDeviceSupported();
      if (mounted) setState(() => _biometricAvailable = available && enrolled);
    } catch (_) {}
  }

  Future<void> _toggleBiometric(bool v) async {
    if (v) {
      try {
        final ok = await _auth.authenticate(
          localizedReason: 'Confirm biometric to enable lock',
          options: const AuthenticationOptions(biometricOnly: true),
        );
        if (!ok) return;
      } catch (_) {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Biometric authentication not available')));
        return;
      }
    }
    await widget.storage.setBiometric(v);
    setState(() {});
    HapticFeedback.lightImpact();
  }

  Future<void> _toggleNotifications(bool v) async {
    if (v) {
      final granted = await NotificationService.instance.requestPermission();
      if (!granted && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Enable notifications in device settings')));
        return;
      }
    }
    await widget.storage.setNotificationsEnabled(v);
    setState(() {});
    HapticFeedback.lightImpact();
  }

  Future<void> _toggleDark(bool v) async {
    await widget.storage.setDarkMode(v);
    context.read<ThemeNotifier>().setDark(v);
    HapticFeedback.lightImpact();
  }

  Future<void> _clearData() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: context.appSurface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Text('Clear All Data', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: context.appInk)),
        content: Text('This removes all accounts, trades, and settings from this device. This cannot be undone.',
          style: TextStyle(fontSize: 14, color: context.appInkMuted)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false),
            child: Text('Cancel', style: TextStyle(color: context.appInkMuted))),
          TextButton(onPressed: () => Navigator.pop(ctx, true),
            child: Text('Clear', style: TextStyle(color: context.appError))),
        ],
      ),
    );
    if (ok == true) {
      await widget.storage.clearAll();
      if (mounted) {
        HapticFeedback.heavyImpact();
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('All data cleared')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final s        = widget.storage;
    final isDark   = context.watch<ThemeNotifier>().isDark;
    final notif    = s.notificationsEnabled;
    final biometric= s.biometricEnabled;
    final payment  = s.preferredPayment;

    return Scaffold(
      backgroundColor: context.appBg,
      appBar: AppBar(title: const Text('Settings')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 80),
        children: [

          // ── Appearance ──────────────────────────────────────────────
          _Section(title: 'Appearance', children: [
            SettingsRow(
              icon: isDark ? Icons.dark_mode_rounded : Icons.light_mode_rounded,
              title: 'Dark Mode',
              subtitle: isDark ? 'Dark theme active' : 'Light theme active',
              iconColor: isDark ? const Color(0xFF8B5CF6) : const Color(0xFFF59E0B),
              trailing: Switch(value: isDark, onChanged: _toggleDark),
            ),
          ]),
          const SizedBox(height: 16),

          // ── Security ────────────────────────────────────────────────
          _Section(title: 'Security', children: [
            SettingsRow(
              icon: Icons.fingerprint_rounded,
              title: 'Biometric Lock',
              subtitle: _biometricAvailable
                  ? (biometric ? 'App locked on background' : 'Tap to enable')
                  : 'Not available on this device',
              iconColor: const Color(0xFF10B981),
              trailing: _biometricAvailable
                  ? Switch(value: biometric, onChanged: _toggleBiometric)
                  : Icon(Icons.block_rounded, size: 18, color: context.appInkLight),
            ),
            FlatDivider(indent: 16),
            SettingsRow(
              icon: Icons.lock_outline_rounded,
              title: 'Data Storage',
              subtitle: 'All data is stored on-device only. Nothing is sent to any server.',
              iconColor: context.appAccent,
            ),
          ]),
          const SizedBox(height: 16),

          // ── Notifications ────────────────────────────────────────────
          _Section(title: 'Notifications', children: [
            SettingsRow(
              icon: Icons.notifications_outlined,
              title: 'IPO Alerts',
              subtitle: notif ? 'New IPOs, closing reminders, results' : 'Off',
              iconColor: const Color(0xFFF59E0B),
              trailing: Switch(value: notif, onChanged: _toggleNotifications),
            ),
            if (notif) ...[
              FlatDivider(indent: 16),
              SettingsRow(
                icon: Icons.notifications_active_outlined,
                title: 'Reset Seen IPOs',
                subtitle: 'Re-notify for all current open IPOs',
                iconColor: context.appAccent,
                onTap: () async {
                  await widget.storage.clearSeenIpos();
                  HapticFeedback.lightImpact();
                  if (mounted) ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('Reset — you will be re-notified')));
                },
              ),
            ],
          ]),
          const SizedBox(height: 16),

          // ── Data ────────────────────────────────────────────────────
          _Section(title: 'Data', children: [
            SettingsRow(
              icon: Icons.delete_outline_rounded,
              title: 'Clear All Data',
              subtitle: 'Remove all accounts, trades, and settings',
              iconColor: context.appError,
              onTap: _clearData,
            ),
          ]),
          const SizedBox(height: 16),

          // ── About ────────────────────────────────────────────────────
          _Section(title: 'About', children: [
            SettingsRow(
              icon: Icons.info_outline_rounded,
              title: 'Version',
              subtitle: '1.0.0',
              iconColor: context.appInkMuted,
            ),
            FlatDivider(indent: 16),
            SettingsRow(
              icon: Icons.shield_outlined,
              title: 'Privacy',
              subtitle: 'This app stores all data locally on your device only',
              iconColor: context.appInkMuted,
            ),
          ]),
        ],
      ),
    );
  }
}

// ── Payment methods list ──────────────────────────────────────────────────────
class _PaymentMethod {
  final String id, name, subtitle, emoji;
  const _PaymentMethod(this.id, this.name, this.subtitle, this.emoji);
}

const _paymentMethods = [
  _PaymentMethod('esewa',       'eSewa',         'Digital wallet',          '🟢'),
  _PaymentMethod('khalti',      'Khalti',         'Digital wallet',          '🟣'),
  _PaymentMethod('connectips',  'ConnectIPS',     'NCHL payment gateway',    '🔵'),
  _PaymentMethod('mobile_bank', 'Mobile Banking', 'Any Nepali bank app',     '🏦'),
];

class _PaymentRow extends StatelessWidget {
  final _PaymentMethod method;
  final bool selected;
  final VoidCallback onTap;
  const _PaymentRow({required this.method, required this.selected, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
        child: Row(children: [
          Text(method.emoji, style: const TextStyle(fontSize: 22)),
          const SizedBox(width: 12),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(method.name, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500, color: context.appInk)),
            Text(method.subtitle, style: TextStyle(fontSize: 12, color: context.appInkMuted)),
          ])),
          AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            width: 20, height: 20,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(color: selected ? context.appAccent : context.appBorder, width: 1.5),
              color: selected ? context.appAccent : Colors.transparent,
            ),
            child: selected ? const Icon(Icons.check, size: 12, color: Colors.white) : null,
          ),
        ]),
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
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(
        padding: const EdgeInsets.only(left: 4, bottom: 8),
        child: Text(title.toUpperCase(), style: TextStyle(
          fontSize: 11, fontWeight: FontWeight.w700, letterSpacing: 1.0, color: context.appInkMuted)),
      ),
      Container(
        decoration: BoxDecoration(
          color: context.appSurface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: context.appBorder),
        ),
        child: Column(children: children),
      ),
    ]);
  }
}

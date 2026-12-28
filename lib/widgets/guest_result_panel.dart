import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:uuid/uuid.dart';

import '../models/guest_boid.dart';
import '../services/captcha_ocr_service.dart';
import '../services/cdsc_bulk_result_service.dart';
import '../services/storage_service.dart';
import '../theme/app_theme.dart';
import 'bulk_captcha_check_sheet.dart';
import 'cdsc_result_webview.dart';
import 'shared_widgets.dart';

/// Tier 2 BOID Guest panel: encrypted local Saved BOIDs quick-copy strip
/// above CDSC's official embedded `iporesult.cdsc.com.np` portal.
class GuestResultPanel extends StatefulWidget {
  final StorageService storage;
  final bool hasVerifiedAccounts;
  final VoidCallback onSwitchToSavedAccounts;
  final String? preferredIssueLabel;
  final VoidCallback? onDismissPreferredIssue;
  final Widget Function(BuildContext)? webViewBuilder;
  final CaptchaOcrEngine? captchaOcrEngine;
  final CdscPortalClient? cdscPortalClient;

  const GuestResultPanel({
    super.key,
    required this.storage,
    required this.hasVerifiedAccounts,
    required this.onSwitchToSavedAccounts,
    this.preferredIssueLabel,
    this.onDismissPreferredIssue,
    this.webViewBuilder,
    this.captchaOcrEngine,
    this.cdscPortalClient,
  });

  @override
  State<GuestResultPanel> createState() => GuestResultPanelState();
}

class _BoidChipEntry {
  final String? guestId; // Non-null only for deletable GuestBoid entries.
  final String label;
  final String boid;

  const _BoidChipEntry({
    this.guestId,
    required this.label,
    required this.boid,
  });

  String get maskedBoid {
    if (boid.length >= 8) {
      return '${boid.substring(0, 4)}••••${boid.substring(boid.length - 4)}';
    }
    return '••••';
  }
}

class GuestResultPanelState extends State<GuestResultPanel> {
  final GlobalKey<CdscResultWebViewState> _webViewKey =
      GlobalKey<CdscResultWebViewState>();
  late int _lastAccountsRevision;
  late int _lastGuestBoidsRevision;
  late int _lastResetEpoch;

  @override
  void initState() {
    super.initState();
    _lastAccountsRevision = widget.storage.accountsRevision;
    _lastGuestBoidsRevision = widget.storage.guestBoidsRevision;
    _lastResetEpoch = widget.storage.dataResetEpoch;
    widget.storage.addListener(_onStorageChanged);
  }

  @override
  void dispose() {
    widget.storage.removeListener(_onStorageChanged);
    super.dispose();
  }

  void _onStorageChanged() {
    if (!mounted) return;
    final accRev = widget.storage.accountsRevision;
    final boidRev = widget.storage.guestBoidsRevision;
    final resetEpoch = widget.storage.dataResetEpoch;
    if (accRev != _lastAccountsRevision ||
        boidRev != _lastGuestBoidsRevision ||
        resetEpoch != _lastResetEpoch) {
      _lastAccountsRevision = accRev;
      _lastGuestBoidsRevision = boidRev;
      _lastResetEpoch = resetEpoch;
      setState(() {});
    }
  }

  Future<void> refresh() async {
    await _webViewKey.currentState?.reload();
  }

  String? _extract16DigitBoid(String raw) {
    final digits = raw.replaceAll(RegExp(r'\D'), '');
    return digits.length == 16 ? digits : null;
  }

  List<_BoidChipEntry> _buildEntries() {
    final entries = <_BoidChipEntry>[];
    final seen = <String>{};

    for (final account in widget.storage.getAccounts()) {
      final boid =
          _extract16DigitBoid(account.demat) ??
          _extract16DigitBoid(account.boid);
      if (boid == null || !seen.add(boid)) continue;
      entries.add(
        _BoidChipEntry(
          label: account.name.trim().isNotEmpty ? account.name.trim() : 'Account',
          boid: boid,
        ),
      );
    }

    for (final guest in widget.storage.getGuestBoids()) {
      final boid = _extract16DigitBoid(guest.boid);
      if (boid == null || !seen.add(boid)) continue;
      entries.add(
        _BoidChipEntry(
          guestId: guest.id,
          label: guest.label.trim().isNotEmpty ? guest.label.trim() : 'Saved BOID',
          boid: boid,
        ),
      );
    }

    return entries;
  }

  Future<void> _copyBoid(_BoidChipEntry entry) async {
    await Clipboard.setData(ClipboardData(text: entry.boid));
    HapticFeedback.selectionClick();
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            'Copied BOID for ${entry.label} — paste it into the BOID box below.',
          ),
        ),
      );
  }

  Future<void> _deleteGuestBoid(String id) async {
    HapticFeedback.selectionClick();
    try {
      await widget.storage.deleteGuestBoid(id);
    } on SecureStorageException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(e.message)));
    }
  }

  Future<void> _openAddBoidSheet() async {
    HapticFeedback.selectionClick();
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _AddGuestBoidSheet(storage: widget.storage),
    );
  }

  Future<void> _openAutoCheckSheet() async {
    HapticFeedback.selectionClick();
    final entries = _buildEntries();
    final targets = [
      for (final entry in entries)
        BulkBoidTarget(
          id: entry.guestId ?? entry.label,
          label: entry.label,
          boid: entry.boid,
        ),
    ];
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => BulkCaptchaCheckSheet(
        targets: targets,
        preferredIssueLabel: widget.preferredIssueLabel,
        ocrEngine: widget.captchaOcrEngine,
        portalClient: widget.cdscPortalClient,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final entries = _buildEntries();
    final issueLabel = widget.preferredIssueLabel?.trim();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // ── Saved BOIDs quick-copy strip ───────────────────────────────────
        SizedBox(
          height: 44,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 20),
            children: [
              for (final entry in entries) ...[
                _SavedBoidChip(
                  entry: entry,
                  onTap: () => _copyBoid(entry),
                  onDelete: entry.guestId != null
                      ? () => _deleteGuestBoid(entry.guestId!)
                      : null,
                ),
                const SizedBox(width: 8),
              ],
              ActionChip(
                onPressed: _openAddBoidSheet,
                avatar: Icon(
                  Icons.add_rounded,
                  size: 16,
                  color: context.appAccent,
                ),
                label: Text(
                  'Save BOID',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: context.appAccent,
                  ),
                ),
                backgroundColor: context.appAccentLight,
                side: BorderSide(
                  color: context.appBorder,
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 4),
              ),
              const SizedBox(width: 8),
              ActionChip(
                onPressed: entries.isEmpty ? null : _openAutoCheckSheet,
                avatar: Icon(
                  Icons.auto_awesome_rounded,
                  size: 15,
                  color: entries.isEmpty
                      ? context.appInkLight
                      : context.appAccent,
                ),
                label: Text(
                  'Auto Check',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: entries.isEmpty
                        ? context.appInkLight
                        : context.appAccent,
                  ),
                ),
                backgroundColor: context.appAccentLight,
                side: BorderSide(
                  color: context.appAccent.withValues(alpha: 0.3),
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 4),
              ),
            ],
          ),
        ),
        // ── Optional preferred issue hint from Dashboard ───────────────────
        if (issueLabel != null && issueLabel.isNotEmpty) ...[
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: context.appAccentLight,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: context.appAccent.withValues(alpha: 0.25),
                ),
              ),
              child: Row(
                children: [
                  Icon(
                    Icons.search_rounded,
                    size: 15,
                    color: context.appAccent,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      'Check: $issueLabel',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: context.appAccent,
                      ),
                    ),
                  ),
                  if (widget.onDismissPreferredIssue != null)
                    GestureDetector(
                      onTap: widget.onDismissPreferredIssue,
                      child: Padding(
                        padding: const EdgeInsets.only(left: 6),
                        child: Icon(
                          Icons.close_rounded,
                          size: 15,
                          color: context.appAccent,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
        // ── Slim Tier 1 guidance banner ────────────────────────────────────
        if (!widget.hasVerifiedAccounts) ...[
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: context.appSurfaceAlt,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: context.appBorder),
              ),
              child: Row(
                children: [
                  Icon(
                    Icons.bolt_rounded,
                    size: 16,
                    color: context.appAccent,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      'Want instant results for all applied IPOs with no CAPTCHA?',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.5,
                        height: 1.25,
                        color: context.appInkMuted,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  GestureDetector(
                    onTap: widget.onSwitchToSavedAccounts,
                    child: Text(
                      'Saved Accounts',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: context.appAccent,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
        const SizedBox(height: 8),
        // ── Embedded Official CDSC Portal ──────────────────────────────────
        Expanded(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
            child: Container(
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: context.appBorder),
              ),
              clipBehavior: Clip.antiAlias,
              child: CdscResultWebView(
                key: _webViewKey,
                webViewBuilder: widget.webViewBuilder,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _SavedBoidChip extends StatelessWidget {
  final _BoidChipEntry entry;
  final VoidCallback onTap;
  final VoidCallback? onDelete;

  const _SavedBoidChip({
    required this.entry,
    required this.onTap,
    this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: context.appSurface,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          padding: EdgeInsets.fromLTRB(10, 0, onDelete != null ? 4 : 10, 0),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: context.appBorder),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.copy_rounded,
                size: 13,
                color: context.appInkMuted,
              ),
              const SizedBox(width: 5),
              Text(
                entry.label,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: context.appInk,
                ),
              ),
              const SizedBox(width: 5),
              Text(
                entry.maskedBoid,
                style: TextStyle(
                  fontSize: 11,
                  fontFamily: 'monospace',
                  color: context.appInkMuted,
                ),
              ),
              if (onDelete != null) ...[
                const SizedBox(width: 2),
                InkWell(
                  onTap: onDelete,
                  borderRadius: BorderRadius.circular(12),
                  child: Padding(
                    padding: const EdgeInsets.all(4),
                    child: Icon(
                      Icons.close_rounded,
                      size: 14,
                      color: context.appInkMuted,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _AddGuestBoidSheet extends StatefulWidget {
  final StorageService storage;
  const _AddGuestBoidSheet({required this.storage});

  @override
  State<_AddGuestBoidSheet> createState() => _AddGuestBoidSheetState();
}

class _AddGuestBoidSheetState extends State<_AddGuestBoidSheet> {
  final TextEditingController _labelController = TextEditingController();
  final TextEditingController _boidController = TextEditingController();
  String? _error;
  bool _saving = false;

  @override
  void dispose() {
    _labelController.dispose();
    _boidController.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving) return;
    final boid = _boidController.text.replaceAll(RegExp(r'\D'), '');
    if (boid.length != 16) {
      setState(() => _error = 'Enter a valid 16-digit BOID.');
      return;
    }
    final rawLabel = _labelController.text.trim();
    final label = rawLabel.isNotEmpty ? rawLabel : 'My BOID';

    setState(() {
      _saving = true;
      _error = null;
    });

    try {
      await widget.storage.saveGuestBoid(
        GuestBoid(
          id: const Uuid().v4(),
          label: label,
          boid: boid,
        ),
      );
      if (!mounted) return;
      Navigator.of(context).pop();
    } on SecureStorageException catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = e.message;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: Container(
        decoration: BoxDecoration(
          color: context.appSurface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
        ),
        child: SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const BottomSheetHandle(),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Save Guest BOID',
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w800,
                          color: context.appInk,
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: 'Close',
                      onPressed: _saving ? null : () => Navigator.of(context).pop(),
                      icon: Icon(
                        Icons.close_rounded,
                        size: 20,
                        color: context.appInkMuted,
                      ),
                    ),
                  ],
                ),
                Text(
                  'Stored encrypted on this device only for quick 1-tap copy.',
                  style: TextStyle(fontSize: 12, color: context.appInkMuted),
                ),
                const SizedBox(height: 14),
                TextField(
                  controller: _labelController,
                  enabled: !_saving,
                  textInputAction: TextInputAction.next,
                  maxLength: 24,
                  decoration: const InputDecoration(
                    labelText: 'Label',
                    hintText: 'e.g. My BOID, Mom',
                    counterText: '',
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: _boidController,
                  enabled: !_saving,
                  keyboardType: TextInputType.number,
                  textInputAction: TextInputAction.done,
                  maxLength: 16,
                  onSubmitted: (_) => _save(),
                  inputFormatters: [
                    FilteringTextInputFormatter.digitsOnly,
                    LengthLimitingTextInputFormatter(16),
                  ],
                  decoration: const InputDecoration(
                    labelText: '16-digit BOID',
                    hintText: '1301000000000000',
                    counterText: '',
                  ),
                ),
                if (_error != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    _error!,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: context.appError,
                    ),
                  ),
                ],
                const SizedBox(height: 16),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton(
                    onPressed: _saving ? null : _save,
                    style: ElevatedButton.styleFrom(
                      minimumSize: const Size.fromHeight(48),
                    ),
                    child: _saving
                        ? AppSpinner(size: 16, color: context.appOnButton)
                        : const Text('Save BOID'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

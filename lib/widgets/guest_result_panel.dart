import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:uuid/uuid.dart';

import '../models/guest_boid.dart';
import '../services/captcha_ocr_service.dart';
import '../services/cdsc_bulk_result_service.dart';
import '../services/storage_service.dart';
import '../theme/app_theme.dart';
import 'auto_result_check_panel.dart';
import 'manual_result_page.dart';
import 'shared_widgets.dart';

/// Tier 2 BOID Guest panel: defaults to inline automatic bulk checking and opens
/// [ManualResultPage] only when automatic checking fails and the user chooses
/// manual fallback.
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

class _BoidEntry {
  final String? guestId; // Non-null only for deletable GuestBoid entries.
  final String label;
  final String boid;

  const _BoidEntry({
    this.guestId,
    required this.label,
    required this.boid,
  });
}

class GuestResultPanelState extends State<GuestResultPanel> {
  final GlobalKey<AutoResultCheckPanelState> _autoPanelKey =
      GlobalKey<AutoResultCheckPanelState>();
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
    await _autoPanelKey.currentState?.refresh();
  }

  String? _extract16DigitBoid(String raw) {
    final digits = raw.replaceAll(RegExp(r'\D'), '');
    return digits.length == 16 ? digits : null;
  }

  List<_BoidEntry> _buildEntries() {
    final entries = <_BoidEntry>[];
    final seen = <String>{};

    for (final account in widget.storage.getAccounts()) {
      final boid =
          _extract16DigitBoid(account.demat) ??
          _extract16DigitBoid(account.boid);
      if (boid == null || !seen.add(boid)) continue;
      entries.add(
        _BoidEntry(
          label: account.name.trim().isNotEmpty ? account.name.trim() : 'Account',
          boid: boid,
        ),
      );
    }

    for (final guest in widget.storage.getGuestBoids()) {
      final boid = _extract16DigitBoid(guest.boid);
      if (boid == null || !seen.add(boid)) continue;
      entries.add(
        _BoidEntry(
          guestId: guest.id,
          label: guest.label.trim().isNotEmpty ? guest.label.trim() : 'Saved BOID',
          boid: boid,
        ),
      );
    }

    return entries;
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

  Future<void> _openManualCheck() async {
    HapticFeedback.selectionClick();
    final entries = _buildEntries();
    final targets = [
      for (final entry in entries)
        BulkBoidTarget(
          id: entry.guestId ?? '',
          label: entry.label,
          boid: entry.boid,
        ),
    ];
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => ManualResultPage(
          targets: targets,
          webViewBuilder: widget.webViewBuilder,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final entries = _buildEntries();
    final guestIdByBoid = <String, String>{
      for (final entry in entries)
        if (entry.guestId != null) entry.boid: entry.guestId!,
    };
    final targets = [
      for (final entry in entries)
        BulkBoidTarget(
          id: entry.guestId ?? '',
          label: entry.label,
          boid: entry.boid,
        ),
    ];
    final issueLabel = widget.preferredIssueLabel?.trim();
    final isCompact =
        MediaQuery.sizeOf(context).width < 360 ||
        MediaQuery.textScalerOf(context).scale(1.0) > 1.15;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (entries.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    '${entries.length} saved '
                    '${entries.length == 1 ? 'BOID' : 'BOIDs'}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: context.appInkMuted,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                TextButton.icon(
                  onPressed: _openAddBoidSheet,
                  style: TextButton.styleFrom(
                    foregroundColor: context.appAccent,
                    backgroundColor: context.appSurfaceAlt,
                    minimumSize: const Size(44, 44),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  icon: const Icon(Icons.add_rounded, size: 18),
                  label: const Text('Add BOID'),
                ),
              ],
            ),
          ),
        // ── Optional preferred issue hint from Dashboard ───────────────────
        if (issueLabel != null && issueLabel.isNotEmpty) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: Container(
              constraints: const BoxConstraints(minHeight: 44),
              padding: EdgeInsets.fromLTRB(
                12,
                4,
                widget.onDismissPreferredIssue != null ? 4 : 12,
                4,
              ),
              decoration: BoxDecoration(
                color: context.appAccentLight,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: context.appAccent.withValues(alpha: 0.22),
                ),
              ),
              child: Row(
                children: [
                  Icon(
                    Icons.search_rounded,
                    size: 16,
                    color: context.appAccent,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Check: $issueLabel',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: context.appAccent,
                      ),
                    ),
                  ),
                  if (widget.onDismissPreferredIssue != null)
                    IconButton(
                      tooltip: 'Clear',
                      onPressed: widget.onDismissPreferredIssue,
                      constraints: const BoxConstraints(
                        minWidth: 44,
                        minHeight: 44,
                      ),
                      padding: EdgeInsets.zero,
                      icon: Icon(
                        Icons.close_rounded,
                        size: 18,
                        color: context.appAccent,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
        // ── Tier 1 MeroShare guidance banner ───────────────────────────────
        if (!widget.hasVerifiedAccounts) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: SurfaceCard(
              radius: 16,
              color: context.appSurfaceAlt,
              padding: isCompact
                  ? const EdgeInsets.fromLTRB(12, 8, 8, 4)
                  : const EdgeInsets.fromLTRB(14, 8, 8, 8),
              child: isCompact
                  ? Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(
                              Icons.bolt_rounded,
                              size: 17,
                              color: context.appAccent,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                'Want instant results for applied IPOs?',
                                style: TextStyle(
                                  fontSize: 12,
                                  height: 1.3,
                                  color: context.appInkMuted,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 2),
                        TextButton(
                          onPressed: widget.onSwitchToSavedAccounts,
                          style: TextButton.styleFrom(
                            minimumSize: const Size(44, 44),
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                          child: const Text('Saved Accounts'),
                        ),
                      ],
                    )
                  : Row(
                      children: [
                        Icon(
                          Icons.bolt_rounded,
                          size: 17,
                          color: context.appAccent,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Want instant results for applied IPOs?',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12,
                              height: 1.3,
                              color: context.appInkMuted,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        TextButton(
                          onPressed: widget.onSwitchToSavedAccounts,
                          style: TextButton.styleFrom(
                            minimumSize: const Size(44, 44),
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                          child: const Text('Saved Accounts'),
                        ),
                      ],
                    ),
            ),
          ),
        ],
        // ── Default inline bulk automatic result check ─────────────────────
        Expanded(
          child: AutoResultCheckPanel(
            key: _autoPanelKey,
            targets: targets,
            preferredIssueLabel: widget.preferredIssueLabel,
            ocrEngine: widget.captchaOcrEngine,
            portalClient: widget.cdscPortalClient,
            onManualCheck: _openManualCheck,
            onAddBoid: _openAddBoidSheet,
            onRemoveTarget: (target) {
              final guestId = guestIdByBoid[target.boid];
              if (guestId != null) {
                _deleteGuestBoid(guestId);
              }
            },
            canRemoveTarget: (target) =>
                guestIdByBoid.containsKey(target.boid),
          ),
        ),
      ],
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
          child: SingleChildScrollView(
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
                      constraints: const BoxConstraints(
                        minWidth: 44,
                        minHeight: 44,
                      ),
                      onPressed: _saving
                          ? null
                          : () => Navigator.of(context).pop(),
                      icon: Icon(
                        Icons.close_rounded,
                        size: 20,
                        color: context.appInkMuted,
                      ),
                    ),
                  ],
                ),
                Text(
                  'Stored encrypted on this device only.',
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

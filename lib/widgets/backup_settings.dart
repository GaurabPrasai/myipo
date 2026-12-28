import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:local_auth/local_auth.dart';
import 'package:uuid/uuid.dart';

import '../models/guest_boid.dart';
import '../services/backup_service.dart';
import '../services/file_transfer_service.dart';
import '../services/ipo_api_service.dart';
import '../services/storage_service.dart';
import '../theme/app_theme.dart';
import '../utils/boid_csv.dart';
import 'shared_widgets.dart';

/// Settings rows for encrypted backups and family BOID lists.
class BackupSettings extends StatefulWidget {
  final StorageService storage;
  final BackupService backup;
  final FileTransferService files;

  /// Overrides the device lock prompt in tests.
  final Future<bool> Function(String reason)? authenticate;

  /// Runs encryption on the calling isolate in tests, where fake time stops
  /// background isolates from finishing.
  final bool useIsolate;

  const BackupSettings({
    super.key,
    required this.storage,
    this.backup = const BackupService(),
    this.files = const FileTransferService(),
    this.authenticate,
    this.useIsolate = true,
  });

  @override
  State<BackupSettings> createState() => _BackupSettingsState();
}

class _BackupSettingsState extends State<BackupSettings> {
  final _auth = LocalAuthentication();
  bool _busy = false;

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  /// Runs one flow at a time and turns known failures into messages.
  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    HapticFeedback.selectionClick();
    setState(() => _busy = true);
    try {
      await action();
    } on FileTransferException catch (e) {
      _showMessage(e.message);
    } on BackupException catch (e) {
      _showMessage(e.message);
    } on SecureStorageException catch (e) {
      _showMessage(e.message);
    } on FormatException catch (e) {
      _showMessage(e.message);
    } catch (_) {
      _showMessage('Something went wrong. Please try again.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Exports hand over every saved login, so they always ask for the device
  /// lock, even when app lock is off. Phones without a lock have none to ask.
  Future<bool> _authorizeExport(String reason) async {
    final override = widget.authenticate;
    if (override != null) return override(reason);
    try {
      if (!widget.storage.biometricEnabled &&
          !await _auth.isDeviceSupported()) {
        return true;
      }
      return await _auth.authenticate(
        localizedReason: reason,
        options: const AuthenticationOptions(
          biometricOnly: false,
          stickyAuth: true,
        ),
      );
    } on PlatformException {
      _showMessage('Device authentication not available');
      return false;
    }
  }

  Future<T?> _showSheet<T>(Widget sheet) => showModalBottomSheet<T>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => sheet,
  );

  Future<void> _createBackup() async {
    final data = widget.storage.exportBackupData();
    if (data.isEmpty) {
      _showMessage('Nothing to back up yet. Add an account or a BOID first.');
      return;
    }
    if (!await _authorizeExport('Authenticate to back up your accounts')) {
      return;
    }
    if (!mounted) return;
    final now = DateTime.now();
    final withoutLogin = data.accounts.where((a) => !a.hasCredentials).length;
    final bytes = await _showSheet<Uint8List>(
      _PassphraseSheet<Uint8List>(
        title: 'Back up',
        description:
            '${_contents(data)}, including MeroShare passwords, CRNs and PINs. '
            'The file is encrypted with your passphrase.',
        warning: withoutLogin > 0
            ? '${_count(withoutLogin, 'account')} saved without a full login will be backed up as is.'
            : null,
        actionLabel: 'Choose where to save',
        isNew: true,
        onSubmit: (passphrase) => widget.useIsolate
            ? widget.backup.encryptInBackground(
                data,
                passphrase,
                createdAt: now,
              )
            : widget.backup.encrypt(data, passphrase, createdAt: now),
      ),
    );
    if (bytes == null) return;
    final saved = await widget.files.save(
      name: BackupService.fileNameFor(now),
      mimeType: 'application/json',
      bytes: bytes,
    );
    if (saved) _showMessage('Backup saved');
  }

  Future<void> _restoreBackup() async {
    final bytes = await widget.files.open(maxBytes: BackupService.maxFileBytes);
    if (bytes == null) return;
    final createdAt = BackupService.inspect(bytes);
    if (!mounted) return;
    final date = MaterialLocalizations.of(context).formatMediumDate(createdAt);
    final data = await _showSheet<BackupData>(
      _PassphraseSheet<BackupData>(
        title: 'Restore backup',
        description: 'Made on $date. Enter the passphrase you chose then.',
        actionLabel: 'Open backup',
        onSubmit: (passphrase) => widget.useIsolate
            ? widget.backup.decryptInBackground(bytes, passphrase)
            : widget.backup.decrypt(bytes, passphrase),
      ),
    );
    if (data == null || !mounted) return;
    if (data.isEmpty) {
      _showMessage('This backup is empty.');
      return;
    }
    final overwrite = await _showSheet<bool>(
      _RestoreSheet(
        contents: _contents(data),
        summary: widget.storage.previewRestore(data),
      ),
    );
    if (overwrite == null) return;
    final summary = await widget.storage.restoreBackup(
      data,
      overwrite: overwrite,
    );
    // Sessions may belong to logins that were just replaced.
    IpoApiService.instance.clearAllTokens();
    final added = _joinCounts(
      summary.newAccounts,
      summary.newGuestBoids,
      summary.newTrades,
      summary.newShareCosts,
    );
    _showMessage(
      added.isEmpty
          ? (overwrite ? 'Backup restored' : 'Everything was already here')
          : 'Added $added',
    );
  }

  Future<void> _exportCsv() async {
    final boids = widget.storage.getGuestBoids();
    if (boids.isEmpty) {
      _showMessage('No family BOIDs saved yet. Add them in Results first.');
      return;
    }
    if (!await _authorizeExport('Authenticate to export family BOIDs')) return;
    final saved = await widget.files.save(
      name: BoidCsv.fileNameFor(DateTime.now()),
      mimeType: 'text/csv',
      bytes: BoidCsv.encode(boids),
    );
    if (saved) _showMessage('${_count(boids.length, 'BOID')} exported');
  }

  Future<void> _importCsv() async {
    final bytes = await widget.files.open(maxBytes: BoidCsv.maxFileBytes);
    if (bytes == null) return;
    final result = BoidCsv.decode(bytes);
    final known = {
      for (final g in widget.storage.getGuestBoids()) g.boid,
      for (final a in widget.storage.getAccounts()) a.demat,
    };
    final fresh = [
      for (final entry in result.entries)
        if (!known.contains(entry.boid))
          GuestBoid(
            id: const Uuid().v4(),
            label: entry.label,
            boid: entry.boid,
          ),
    ];
    if (!mounted) return;
    final confirmed = await _showSheet<bool>(
      _CsvPreviewSheet(
        fresh: fresh,
        alreadySaved: result.entries.length - fresh.length,
        problems: result.problems,
      ),
    );
    if (confirmed != true) return;
    final added = await widget.storage.addGuestBoids(fresh);
    _showMessage('${_count(added, 'BOID')} added. Check them in Results.');
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        SettingsRow(
          icon: Icons.lock_outline_rounded,
          title: 'Back up',
          subtitle: 'Save accounts, BOIDs and trades to an encrypted file',
          iconColor: context.appSuccess,
          onTap: _busy ? null : () => _run(_createBackup),
        ),
        const FlatDivider(indent: 66, endIndent: 16),
        SettingsRow(
          icon: Icons.settings_backup_restore_rounded,
          title: 'Restore backup',
          subtitle: 'Add what is in a backup file to this phone',
          onTap: _busy ? null : () => _run(_restoreBackup),
        ),
        const FlatDivider(indent: 66, endIndent: 16),
        SettingsRow(
          icon: Icons.upload_file_rounded,
          title: 'Import family BOIDs',
          subtitle: 'From a CSV file with a name and BOID on each row',
          onTap: _busy ? null : () => _run(_importCsv),
        ),
        const FlatDivider(indent: 66, endIndent: 16),
        SettingsRow(
          icon: Icons.file_download_outlined,
          title: 'Export family BOIDs',
          subtitle: 'To a CSV file that is not encrypted',
          iconColor: context.appWarning,
          onTap: _busy ? null : () => _run(_exportCsv),
        ),
      ],
    );
  }
}

String _count(int count, String noun) => '$count $noun${count == 1 ? '' : 's'}';

String _joinCounts(int accounts, int boids, int trades, [int costs = 0]) => [
  if (accounts > 0) _count(accounts, 'account'),
  if (boids > 0) _count(boids, 'BOID'),
  if (trades > 0) _count(trades, 'trade'),
  if (costs > 0) _count(costs, 'share cost'),
].join(', ');

String _contents(BackupData data) => _joinCounts(
  data.accounts.length,
  data.guestBoids.length,
  data.trades.length,
  data.holdings.fold(0, (sum, row) => sum + row.typedCostCount),
);

// ── Shared sheet layout ───────────────────────────────────────────────────────
class _Sheet extends StatelessWidget {
  final String title;
  final bool canClose;
  final List<Widget> children;

  const _Sheet({
    required this.title,
    this.canClose = true,
    required this.children,
  });

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: canClose,
      child: Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: Container(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * 0.9,
          ),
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
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const BottomSheetHandle(),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          title,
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
                        onPressed: canClose
                            ? () => Navigator.of(context).pop()
                            : null,
                        icon: Icon(
                          Icons.close_rounded,
                          size: 20,
                          color: context.appInkMuted,
                        ),
                      ),
                    ],
                  ),
                  ...children,
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _BodyText extends StatelessWidget {
  final String text;
  const _BodyText(this.text);

  @override
  Widget build(BuildContext context) => Text(
    text,
    style: TextStyle(fontSize: 13, height: 1.4, color: context.appInkMuted),
  );
}

// ── Passphrase ────────────────────────────────────────────────────────────────

/// Asks for a passphrase and closes with the result of [onSubmit]. Stays open
/// with a message when [onSubmit] throws a [BackupException].
class _PassphraseSheet<T> extends StatefulWidget {
  final String title;
  final String description;
  final String? warning;
  final String actionLabel;

  /// Asks twice and checks the strength, for a new backup.
  final bool isNew;
  final Future<T> Function(String passphrase) onSubmit;

  const _PassphraseSheet({
    required this.title,
    required this.description,
    this.warning,
    required this.actionLabel,
    this.isNew = false,
    required this.onSubmit,
  });

  @override
  State<_PassphraseSheet<T>> createState() => _PassphraseSheetState<T>();
}

class _PassphraseSheetState<T> extends State<_PassphraseSheet<T>> {
  final _passphrase = TextEditingController();
  final _confirmation = TextEditingController();
  bool _visible = false;
  bool _working = false;
  String? _error;

  @override
  void dispose() {
    _passphrase.dispose();
    _confirmation.dispose();
    super.dispose();
  }

  String? _problem() {
    if (!widget.isNew) {
      return _passphrase.text.isEmpty ? 'Enter the passphrase.' : null;
    }
    return BackupService.passphraseProblem(_passphrase.text) ??
        (_passphrase.text == _confirmation.text
            ? null
            : 'The two passphrases do not match.');
  }

  Future<void> _submit() async {
    if (_working) return;
    final problem = _problem();
    setState(() {
      _error = problem;
      _working = problem == null;
    });
    if (problem != null) return;
    FocusScope.of(context).unfocus();
    try {
      final result = await widget.onSubmit(_passphrase.text);
      if (!mounted) return;
      Navigator.of(context).pop(result);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _working = false;
        _error = e is BackupException
            ? e.message
            : 'Something went wrong. Please try again.';
      });
    }
  }

  Widget _field(
    TextEditingController controller,
    String label, {
    required bool isLast,
  }) {
    return TextField(
      controller: controller,
      enabled: !_working,
      obscureText: !_visible,
      autocorrect: false,
      enableSuggestions: false,
      keyboardType: TextInputType.visiblePassword,
      textInputAction: isLast ? TextInputAction.done : TextInputAction.next,
      onSubmitted: isLast ? (_) => _submit() : null,
      decoration: InputDecoration(
        labelText: label,
        suffixIcon: isLast && widget.isNew
            ? null
            : IconButton(
                tooltip: _visible ? 'Hide passphrase' : 'Show passphrase',
                onPressed: () => setState(() => _visible = !_visible),
                icon: Icon(
                  _visible
                      ? Icons.visibility_off_outlined
                      : Icons.visibility_outlined,
                  size: 20,
                ),
              ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final error = _error;
    final warning = widget.warning;
    return _Sheet(
      title: widget.title,
      canClose: !_working,
      children: [
        _BodyText(widget.description),
        if (warning != null) ...[const SizedBox(height: 6), _BodyText(warning)],
        const SizedBox(height: 14),
        _field(_passphrase, 'Passphrase', isLast: !widget.isNew),
        if (widget.isNew) ...[
          const SizedBox(height: 10),
          _field(_confirmation, 'Repeat passphrase', isLast: true),
          const SizedBox(height: 12),
          NoticeBanner(
            icon: Icons.warning_amber_rounded,
            color: context.appWarning,
            background: context.appSurfaceAlt,
            message:
                'Keep this passphrase safe. Without it, nobody can open the backup, including you.',
          ),
        ],
        if (error != null) ...[
          const SizedBox(height: 10),
          Text(
            error,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: context.appError,
            ),
          ),
        ],
        const SizedBox(height: 16),
        ElevatedButton(
          onPressed: _working ? null : _submit,
          style: ElevatedButton.styleFrom(
            minimumSize: const Size.fromHeight(48),
          ),
          child: _working
              ? AppSpinner(size: 16, color: context.appOnButton)
              : Text(widget.actionLabel),
        ),
      ],
    );
  }
}

// ── Restore preview ───────────────────────────────────────────────────────────

/// Closes with whether to replace items that are already on this phone.
class _RestoreSheet extends StatefulWidget {
  final String contents;
  final RestoreSummary summary;
  const _RestoreSheet({required this.contents, required this.summary});

  @override
  State<_RestoreSheet> createState() => _RestoreSheetState();
}

class _RestoreSheetState extends State<_RestoreSheet> {
  bool _overwrite = false;

  @override
  Widget build(BuildContext context) {
    final s = widget.summary;
    final fresh = _joinCounts(
      s.newAccounts,
      s.newGuestBoids,
      s.newTrades,
      s.newShareCosts,
    );
    final existing = _joinCounts(
      s.existingAccounts,
      s.existingGuestBoids,
      s.existingTrades,
    );
    return _Sheet(
      title: 'Restore backup',
      children: [
        _BodyText('This backup has ${widget.contents}.'),
        const SizedBox(height: 10),
        _BodyText(
          fresh.isEmpty
              ? 'Nothing in it is new to this phone.'
              : 'New to this phone: $fresh.',
        ),
        if (existing.isNotEmpty) ...[
          const SizedBox(height: 4),
          _BodyText('Already on this phone: $existing.'),
          const SizedBox(height: 14),
          SegmentedTabs(
            labels: const ['Keep phone\'s', 'Use backup\'s'],
            selectedIndex: _overwrite ? 1 : 0,
            onChanged: (i) => setState(() => _overwrite = i == 1),
          ),
          const SizedBox(height: 8),
          _BodyText(
            _overwrite
                ? 'Items already here are replaced, including passwords and PINs. Choose this only if the backup is newer.'
                : 'Items already here stay as they are.',
          ),
        ],
        const SizedBox(height: 16),
        ElevatedButton(
          onPressed: () => Navigator.of(context).pop(_overwrite),
          style: ElevatedButton.styleFrom(
            minimumSize: const Size.fromHeight(48),
          ),
          child: const Text('Restore'),
        ),
      ],
    );
  }
}

// ── CSV preview ───────────────────────────────────────────────────────────────

/// Closes with true when the user confirms the import.
class _CsvPreviewSheet extends StatelessWidget {
  static const _maxShown = 5;

  final List<GuestBoid> fresh;
  final int alreadySaved;
  final List<BoidCsvProblem> problems;

  const _CsvPreviewSheet({
    required this.fresh,
    required this.alreadySaved,
    required this.problems,
  });

  @override
  Widget build(BuildContext context) {
    return _Sheet(
      title: 'Import family BOIDs',
      children: [
        _BodyText(
          fresh.isEmpty
              ? 'There are no new BOIDs in this file.'
              : '${_count(fresh.length, 'new BOID')} will be saved, encrypted on this phone.',
        ),
        if (alreadySaved > 0) ...[
          const SizedBox(height: 4),
          _BodyText('${_count(alreadySaved, 'BOID')} already saved.'),
        ],
        if (fresh.isNotEmpty) const SizedBox(height: 10),
        for (final item in fresh.take(_maxShown))
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 5),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    item.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: context.appInk,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Text(
                  item.maskedBoid,
                  style: TextStyle(fontSize: 13, color: context.appInkMuted),
                ),
              ],
            ),
          ),
        if (fresh.length > _maxShown)
          _BodyText('and ${fresh.length - _maxShown} more'),
        if (problems.isNotEmpty) ...[
          const SizedBox(height: 12),
          NoticeBanner(
            icon: Icons.warning_amber_rounded,
            color: context.appWarning,
            background: context.appSurfaceAlt,
            title: '${_count(problems.length, 'row')} skipped',
            message: [
              for (final p in problems.take(_maxShown))
                'Line ${p.line}: ${p.reason}',
              if (problems.length > _maxShown)
                'and ${problems.length - _maxShown} more',
            ].join('\n'),
          ),
        ],
        const SizedBox(height: 16),
        ElevatedButton(
          onPressed: () => Navigator.of(context).pop(fresh.isNotEmpty),
          style: ElevatedButton.styleFrom(
            minimumSize: const Size.fromHeight(48),
          ),
          child: Text(
            fresh.isEmpty ? 'Close' : 'Import ${_count(fresh.length, 'BOID')}',
          ),
        ),
      ],
    );
  }
}

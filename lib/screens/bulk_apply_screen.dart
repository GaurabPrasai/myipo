import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../models/account.dart';
import '../models/apply_journal.dart';
import '../models/ipo.dart';
import '../services/apply_queue.dart';
import '../services/ipo_api_service.dart';
import '../services/storage_service.dart';
import '../theme/app_theme.dart';
import '../widgets/shared_widgets.dart';

final NumberFormat _moneyFormat = NumberFormat('#,##0');

String _money(num value) => 'Rs. ${_moneyFormat.format(value)}';

class _AccountIssue {
  final String label;
  final StatusType type;
  final IconData icon;

  const _AccountIssue(this.label, this.type, this.icon);
}

/// Why an account cannot be selected for a bulk apply, or null when it is
/// ready. Order matters: the first blocker is the most actionable one.
_AccountIssue? _accountIssueFor(Account account) {
  if (account.passwordExpired) {
    return const _AccountIssue(
      'Password expired',
      StatusType.warning,
      Icons.key_off_rounded,
    );
  }
  if (account.accountExpired) {
    return const _AccountIssue(
      'Account expired',
      StatusType.error,
      Icons.event_busy_rounded,
    );
  }
  if (account.dematExpired) {
    return const _AccountIssue(
      'DEMAT expired',
      StatusType.error,
      Icons.badge_outlined,
    );
  }
  if (!account.isVerified) {
    return const _AccountIssue(
      'Needs verification',
      StatusType.warning,
      Icons.verified_user_outlined,
    );
  }
  if (!account.isActive) {
    return const _AccountIssue(
      'Inactive',
      StatusType.neutral,
      Icons.pause_circle_outline_rounded,
    );
  }
  if (!account.hasCredentials) {
    return const _AccountIssue(
      'No credentials',
      StatusType.error,
      Icons.lock_outline_rounded,
    );
  }
  if (!account.hasValidDemat) {
    return const _AccountIssue(
      'DEMAT missing',
      StatusType.error,
      Icons.badge_outlined,
    );
  }
  return null;
}

bool _isEligible(Account account) => _accountIssueFor(account) == null;

class BulkApplyScreen extends StatefulWidget {
  final StorageService storage;

  /// Optional request channel used by the dashboard to pre-select an IPO.
  final ValueNotifier<Ipo?>? prefillIpo;

  /// Optional callback to open account setup or management.
  final VoidCallback? onAddAccount;

  const BulkApplyScreen({
    super.key,
    required this.storage,
    this.prefillIpo,
    this.onAddAccount,
  });

  @override
  State<BulkApplyScreen> createState() => _BulkApplyScreenState();
}

class _BulkApplyScreenState extends State<BulkApplyScreen>
    with AutomaticKeepAliveClientMixin {
  List<Ipo> _ipos = [];
  Ipo? _selectedIpo;
  Ipo? _pinnedIpo;
  final Set<String> _selectedAccounts = {};

  bool _loading = true;
  bool _applying = false;
  bool _paused = false;
  bool _pauseRequested = false;
  bool _cancelRequested = false;

  Map<String, ApplyResult> _results = {};
  String? _fetchError;
  String? _activeAccountId;
  int _progressDone = 0;
  int _progressTotal = 0;
  ApplyQueue? _queue;

  final Map<String, int> _kittaByIpoId = {};
  final Map<String, Map<String, int>> _kittaOverridesByIpo = {};

  ApplyJournal? _journal;
  List<String> _journalPending = const [];
  List<String> _journalMissing = const [];
  bool _journalResultsRestored = false;
  late int _lastResetEpoch;
  late int _lastAccountsRevision;
  String? _lastApiAccountKey;
  Set<String> _knownEligibleIds = {};

  @override
  bool get wantKeepAlive => true;

  List<Account> get _accounts => widget.storage.getAccounts();

  List<Account> get _eligibleAccounts =>
      _accounts.where(_isEligible).toList();

  Account? get _apiAccount {
    for (final account in _accounts) {
      if (_isEligible(account)) return account;
    }
    for (final account in _accounts) {
      if (account.hasCredentials && account.isActive) return account;
    }
    for (final account in _accounts) {
      if (account.hasCredentials) return account;
    }
    return null;
  }

  @override
  void initState() {
    super.initState();
    final eligibleIds = _eligibleAccounts.map((a) => a.id).toSet();
    _knownEligibleIds = eligibleIds;
    _selectedAccounts.addAll(eligibleIds);
    _lastResetEpoch = widget.storage.dataResetEpoch;
    _lastAccountsRevision = widget.storage.accountsRevision;
    _lastApiAccountKey = _apiAccountKeyFor(_apiAccount);
    widget.storage.addListener(_onStorageChanged);
    widget.prefillIpo?.addListener(_handlePrefillRequest);

    final incoming = widget.prefillIpo?.value;
    if (incoming != null) {
      widget.prefillIpo!.value = null;
      _pinnedIpo = incoming;
      _ipos = [incoming];
      _selectedIpo = incoming;
      _kittaByIpoId.putIfAbsent(incoming.id, () => _defaultKitta(incoming));
    }

    unawaited(_loadJournal());
    unawaited(_loadIpos());
  }

  @override
  void dispose() {
    widget.storage.removeListener(_onStorageChanged);
    widget.prefillIpo?.removeListener(_handlePrefillRequest);
    _queue?.cancel();
    super.dispose();
  }

  String? _apiAccountKeyFor(Account? account) => account?.authStateKey;

  void _onStorageChanged() {
    if (!mounted) return;
    final resetEpoch = widget.storage.dataResetEpoch;
    if (resetEpoch != _lastResetEpoch) {
      _lastResetEpoch = resetEpoch;
      _lastAccountsRevision = widget.storage.accountsRevision;
      _lastApiAccountKey = _apiAccountKeyFor(_apiAccount);
      _knownEligibleIds = {};
      _queue?.cancel();
      _queue = null;
      setState(() {
        _ipos = [];
        _selectedIpo = null;
        _pinnedIpo = null;
        _selectedAccounts.clear();
        _results = {};
        _fetchError = null;
        _activeAccountId = null;
        _progressDone = 0;
        _progressTotal = 0;
        _kittaByIpoId.clear();
        _kittaOverridesByIpo.clear();
        _journal = null;
        _journalPending = const [];
        _journalMissing = const [];
        _journalResultsRestored = false;
        _loading = false;
        _applying = false;
        _paused = false;
        _pauseRequested = false;
        _cancelRequested = false;
      });
      return;
    }

    final accountsRev = widget.storage.accountsRevision;
    if (accountsRev == _lastAccountsRevision) return;
    _lastAccountsRevision = accountsRev;

    final eligibleIds = _eligibleAccounts.map((a) => a.id).toSet();
    final newlyEligible = eligibleIds.difference(_knownEligibleIds);
    _knownEligibleIds = eligibleIds;

    if (!_applying && !_paused) {
      _selectedAccounts
        ..retainAll(eligibleIds)
        ..addAll(newlyEligible);
    }

    final nextAccount = _apiAccount;
    final nextKey = _apiAccountKeyFor(nextAccount);
    final prevKey = _lastApiAccountKey;
    _lastApiAccountKey = nextKey;

    if (nextAccount != null && prevKey != nextKey) {
      unawaited(_loadIpos());
    }
    setState(() {});
  }

  void _handlePrefillRequest() {
    final incoming = widget.prefillIpo?.value;
    if (incoming == null) return;
    widget.prefillIpo!.value = null;
    if (!mounted || _applying || _paused) return;
    setState(() {
      _pinnedIpo = incoming;
      if (!_ipos.any((i) => i.id == incoming.id)) {
        _ipos = [incoming, ..._ipos];
      }
      _selectIpoInternal(incoming);
    });
  }

  // ── Units / kitta configuration ───────────────────────────────────────────

  int _defaultKitta(Ipo ipo) => ipo.minShares > 0 ? ipo.minShares : 1;

  int _stepFor(Ipo ipo) => ipo.minShares > 0 ? ipo.minShares : 10;

  int _globalKitta(Ipo ipo) => _kittaByIpoId[ipo.id] ?? _defaultKitta(ipo);

  int _effectiveKitta(Account account, Ipo ipo) =>
      _kittaOverridesByIpo[ipo.id]?[account.id] ?? _globalKitta(ipo);

  bool _hasKittaOverride(Account account, Ipo ipo) =>
      _kittaOverridesByIpo[ipo.id]?.containsKey(account.id) ?? false;

  void _adjustGlobalKitta(Ipo ipo, int direction) {
    if (_applying || _paused) return;
    final minimum = _defaultKitta(ipo);
    final current = _globalKitta(ipo);
    final next = (current + direction * _stepFor(ipo))
        .clamp(minimum, 1000000)
        .toInt();
    if (next == current) return;
    HapticFeedback.selectionClick();
    setState(() => _kittaByIpoId[ipo.id] = next);
  }

  Future<void> _editGlobalKitta(Ipo ipo) async {
    if (_applying || _paused) return;
    final minimum = _defaultKitta(ipo);
    final result = await showModalBottomSheet<_KittaSheetResult>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _KittaSheet(
        title: 'Units per account',
        subtitle: ipo.companyName,
        initialKitta: _globalKitta(ipo),
        minKitta: minimum,
        step: _stepFor(ipo),
        sharePrice: ipo.sharePrice,
        resetLabel: 'Reset to minimum ($minimum units)',
        resetKitta: minimum,
      ),
    );
    if (result == null || !mounted) return;
    final kitta = result.kitta;
    if (kitta == null) return;
    setState(() => _kittaByIpoId[ipo.id] = kitta);
  }

  Future<void> _editAccountKitta(Account account, Ipo ipo) async {
    if (_applying || _paused || !_isEligible(account)) return;
    final result = await showModalBottomSheet<_KittaSheetResult>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _KittaSheet(
        title: 'Units for ${account.name}',
        subtitle: ipo.companyName,
        initialKitta: _effectiveKitta(account, ipo),
        minKitta: _defaultKitta(ipo),
        step: _stepFor(ipo),
        sharePrice: ipo.sharePrice,
        resetLabel: _hasKittaOverride(account, ipo)
            ? 'Use default (${_globalKitta(ipo)} units)'
            : null,
        resetKitta: null,
      ),
    );
    if (result == null || !mounted) return;
    setState(() {
      final overrides = _kittaOverridesByIpo.putIfAbsent(
        ipo.id,
        () => <String, int>{},
      );
      if (result.resetToDefault) {
        overrides.remove(account.id);
      } else if (result.kitta != null) {
        overrides[account.id] = result.kitta!;
      }
      if (overrides.isEmpty) _kittaOverridesByIpo.remove(ipo.id);
    });
  }

  // ── Loading ───────────────────────────────────────────────────────────────

  Future<void> _loadIpos() async {
    final cached = widget.storage.getCachedOpenIpos();
    final cachedOpen = cached == null
        ? const <Ipo>[]
        : Ipo.filterOpenAt(cached, DateTime.now());

    if (mounted && (cachedOpen.isNotEmpty || _ipos.isNotEmpty)) {
      setState(() {
        _mergeIpos(cachedOpen);
        _loading = false;
      });
    }

    final account = _apiAccount;
    if (account == null) {
      if (mounted) {
        setState(() {
          if (cachedOpen.isEmpty) _mergeIpos(const []);
          _loading = false;
        });
      }
      return;
    }

    try {
      final fetched = await IpoApiService.instance.fetchOpenIpos(
        account: account,
      );
      if (!mounted) return;
      final open = Ipo.filterOpenAt(fetched, DateTime.now());
      setState(() {
        // The live list is authoritative: if a dashboard-prefilled issue is no
        // longer listed, drop it rather than showing a stale open card.
        final pinned = _pinnedIpo;
        if (pinned != null && !open.any((i) => i.id == pinned.id)) {
          _pinnedIpo = null;
        }
        _mergeIpos(open);
        _loading = false;
        _fetchError = null;
      });
      // Persist the authoritative live result (including an empty list) so
      // stale cached issues can never resurface.
      unawaited(widget.storage.cacheOpenIpos(open));
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _fetchError = _friendlyError(error);
      });
    }
  }

  String _friendlyError(Object error) {
    final text = error.toString().replaceFirst('Exception: ', '').trim();
    if (text.isEmpty) {
      return 'Could not load open issues. Check your connection and retry.';
    }
    return text;
  }

  void _mergeIpos(List<Ipo> base) {
    final now = DateTime.now();
    final merged = <Ipo>[];
    final seen = <String>{};

    void add(Ipo? ipo) {
      if (ipo == null || !ipo.isOpenAt(now)) return;
      if (ipo.id.isNotEmpty && !seen.add(ipo.id)) return;
      merged.add(ipo);
    }

    add(_pinnedIpo);
    add(_journal?.ipo);
    for (final ipo in base) {
      add(ipo);
    }
    merged.sort((a, b) => a.closeDate.compareTo(b.closeDate));

    _ipos = merged;
    Ipo? next;
    final current = _selectedIpo;
    if (current != null) {
      for (final ipo in merged) {
        if (ipo.id == current.id) {
          next = ipo;
          break;
        }
      }
    }
    next ??= merged.isNotEmpty ? merged.first : null;
    _selectIpoInternal(next);

    final pinned = _pinnedIpo;
    if (pinned != null && !merged.any((i) => i.id == pinned.id)) {
      _pinnedIpo = null;
    }
  }

  void _selectIpoInternal(Ipo? ipo) {
    final changed = _selectedIpo?.id != ipo?.id;
    _selectedIpo = ipo;
    if (ipo != null) {
      _kittaByIpoId.putIfAbsent(ipo.id, () => _defaultKitta(ipo));
    }
    if (changed) {
      _results = {};
      _progressDone = 0;
      _progressTotal = 0;
      _journalResultsRestored = false;
      _selectedAccounts
        ..clear()
        ..addAll(_eligibleAccounts.map((a) => a.id));
    }
  }

  void _selectIpo(Ipo ipo) {
    if (_applying || _paused) return;
    if (_selectedIpo?.id == ipo.id) return;
    if (!ipo.isOpenAt(DateTime.now())) return;
    HapticFeedback.selectionClick();
    setState(() => _selectIpoInternal(ipo));
  }

  Future<void> _loadJournal() async {
    final journal = await widget.storage.getApplyJournal();
    if (!mounted || journal == null) return;

    if (journal.isComplete) {
      await widget.storage.clearApplyJournal();
      return;
    }

    final known = _accounts.map((a) => a.id).toSet();
    final pending = journal.pendingAccountIds
        .where(known.contains)
        .toList();
    final missing = journal.pendingAccountIds
        .where((id) => !known.contains(id))
        .toList();

    if (pending.isEmpty) {
      await widget.storage.clearApplyJournal();
      if (!mounted) return;
      _showSnack(
        'A saved run was discarded because its accounts were removed.',
      );
      return;
    }

    setState(() {
      _journal = journal;
      _journalPending = pending;
      _journalMissing = missing;
    });

    if (_selectedIpo == null) {
      final ipo = journal.ipo;
      if (ipo.isOpenAt(DateTime.now())) {
        setState(() {
          _pinnedIpo = ipo;
          if (!_ipos.any((i) => i.id == ipo.id)) {
            _ipos = [ipo, ..._ipos];
          }
          _selectIpoInternal(ipo);
        });
      }
    }
  }

  // ── Selection ─────────────────────────────────────────────────────────────

  void _toggleAccount(String id) {
    if (_applying || _paused) return;
    final account = _findAccount(_accounts, id);
    if (account == null || !_isEligible(account)) return;
    HapticFeedback.selectionClick();
    setState(() {
      if (!_selectedAccounts.remove(id)) {
        _selectedAccounts.add(id);
      }
    });
  }

  void _toggleAllEligible() {
    if (_applying || _paused) return;
    final eligible = _eligibleAccounts;
    if (eligible.isEmpty) return;
    HapticFeedback.selectionClick();
    final allSelected = eligible.every(
      (a) => _selectedAccounts.contains(a.id),
    );
    setState(() {
      if (allSelected) {
        for (final account in eligible) {
          _selectedAccounts.remove(account.id);
        }
      } else {
        _selectedAccounts.addAll(eligible.map((a) => a.id));
      }
    });
  }

  // ── Apply run ─────────────────────────────────────────────────────────────

  Future<void> _applySelected() async {
    if (_applying || _paused) return;
    final ipo = _selectedIpo;
    if (ipo == null) return;
    if (!ipo.isOpenAt(DateTime.now())) {
      _showSnack('This issue has closed and can no longer be applied for.');
      return;
    }

    final accounts = _accounts
        .where((a) => _selectedAccounts.contains(a.id) && _isEligible(a))
        .toList();
    if (accounts.isEmpty) {
      _showSnack('Select at least one eligible account.');
      return;
    }

    final confirmed = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _ConfirmSheet(
        ipo: ipo,
        accounts: accounts,
        kittaFor: (account) => _effectiveKitta(account, ipo),
      ),
    );
    if (confirmed != true || !mounted) return;

    HapticFeedback.mediumImpact();
    await _startRun(ipo, accounts, clearResults: true);
  }

  Future<void> _startRun(
    Ipo ipo,
    List<Account> accounts, {
    required bool clearResults,
  }) async {
    if (_applying || accounts.isEmpty) return;

    setState(() {
      if (clearResults) _results = {};
      _applying = true;
      _paused = false;
      _pauseRequested = false;
      _cancelRequested = false;
      _activeAccountId = null;
      _progressDone = _results.length;
      _progressTotal = _results.length + accounts.length;
      _journalResultsRestored = false;
      // This run replaces any saved journal on disk.
      _journal = null;
      _journalPending = const [];
      _journalMissing = const [];
    });

    await _saveJournal(
      ipo,
      pending: accounts.map((a) => a.id).toList(),
      paused: false,
    );

    final queue = ApplyQueue(
      accounts: accounts,
      kittaFor: (account) => _effectiveKitta(account, ipo),
      apply: (account, kitta) => IpoApiService.instance.applyIpo(
        account: account,
        ipo: ipo,
        appliedKitta: kitta,
      ),
      onAccountStart: (account) {
        if (!mounted) return;
        setState(() => _activeAccountId = account.id);
      },
      onResult: (account, result) {
        if (!mounted) return;
        setState(() {
          _results[account.id] = result;
          _progressDone = _results.length;
          _activeAccountId = null;
        });
        if (result.success) {
          HapticFeedback.lightImpact();
        } else {
          HapticFeedback.vibrate();
        }
      },
      onCheckpoint: (snapshot) => _persistSnapshot(ipo, snapshot),
    );

    _queue = queue;
    await _runQueue(queue);
  }

  Future<void> _runQueue(ApplyQueue queue) async {
    ApplyQueueOutcome outcome;
    try {
      outcome = await queue.run();
    } catch (_) {
      if (!mounted) return;
      _queue = null;
      setState(() {
        _applying = false;
        _paused = false;
        _pauseRequested = false;
        _cancelRequested = false;
        _activeAccountId = null;
      });
      _showSnack('Apply stopped unexpectedly. Completed results were kept.');
      return;
    }

    if (!mounted) return;

    if (outcome.status == ApplyQueueStatus.paused) {
      setState(() {
        _applying = false;
        _paused = true;
        _pauseRequested = false;
        _cancelRequested = false;
        _activeAccountId = null;
        _progressDone = _results.length;
      });
      _showSnack(
        'Paused. ${outcome.pendingAccountIds.length} account(s) remaining.',
      );
      return;
    }

    if (outcome.status == ApplyQueueStatus.completed) {
      _queue = null;
      await widget.storage.clearApplyJournal();
      if (!mounted) return;
      setState(() {
        _applying = false;
        _paused = false;
        _pauseRequested = false;
        _cancelRequested = false;
        _activeAccountId = null;
        _progressDone = _results.length;
        _progressTotal = _results.length;
        _journal = null;
        _journalPending = const [];
        _journalMissing = const [];
        _journalResultsRestored = false;
      });
      HapticFeedback.heavyImpact();
      return;
    }

    if (outcome.status == ApplyQueueStatus.cancelled) {
      _queue = null;
      await widget.storage.clearApplyJournal();
      if (!mounted) return;
      setState(() {
        _applying = false;
        _paused = false;
        _pauseRequested = false;
        _cancelRequested = false;
        _activeAccountId = null;
        _progressDone = _results.length;
        _journal = null;
        _journalPending = const [];
        _journalMissing = const [];
        _journalResultsRestored = false;
      });
      _showSnack('Stopped. Completed applications were kept.');
      return;
    }

    setState(() {
      _applying = false;
      _paused = false;
      _pauseRequested = false;
      _cancelRequested = false;
      _activeAccountId = null;
    });
  }

  Future<void> _resumeRun() async {
    final queue = _queue;
    if (queue == null || _applying) return;
    setState(() {
      _applying = true;
      _paused = false;
      _pauseRequested = false;
      _cancelRequested = false;
    });
    await _runQueue(queue);
  }

  void _pauseRun() {
    final queue = _queue;
    if (queue == null || !_applying || _pauseRequested) return;
    HapticFeedback.selectionClick();
    setState(() => _pauseRequested = true);
    queue.pause();
  }

  Future<void> _cancelRun() async {
    if (!_applying && !_paused) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Stop applying?'),
        content: Text(
          _applying
              ? 'The current account will finish, then the remaining accounts '
                    'will be skipped. Completed results are kept.'
              : 'The remaining accounts will be skipped. Completed results are kept.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Keep going'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            style: TextButton.styleFrom(foregroundColor: context.appError),
            child: const Text('Stop'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    final queue = _queue;
    if (queue == null) return;
    setState(() => _cancelRequested = true);
    queue.cancel();

    if (!_applying) {
      // A paused queue has no active loop to observe the cancel flag.
      _queue = null;
      await widget.storage.clearApplyJournal();
      if (!mounted) return;
      setState(() {
        _applying = false;
        _paused = false;
        _pauseRequested = false;
        _cancelRequested = false;
        _activeAccountId = null;
        _journal = null;
        _journalPending = const [];
        _journalMissing = const [];
        _journalResultsRestored = false;
      });
      _showSnack('Stopped. Completed applications were kept.');
    }
  }

  Future<void> _retryFailed() async {
    if (_applying || _paused || _selectedIpo == null) return;
    final ipo = _selectedIpo!;
    final failed = _accounts
        .where((a) => _results[a.id]?.success == false && _isEligible(a))
        .toList();
    if (failed.isEmpty) {
      _showSnack('No failed accounts to retry.');
      return;
    }
    setState(() {
      for (final account in failed) {
        _results.remove(account.id);
      }
    });
    await _startRun(ipo, failed, clearResults: false);
  }

  Future<void> _retryAccount(Account account) async {
    if (_applying || _paused || _selectedIpo == null) return;
    final ipo = _selectedIpo!;
    if (!_isEligible(account)) {
      _showSnack('This account is not ready to apply. Fix it in Accounts.');
      return;
    }
    setState(() => _results.remove(account.id));
    await _startRun(ipo, [account], clearResults: false);
  }

  void _clearResults() {
    if (_applying || _paused) return;
    setState(() {
      _results = {};
      _progressDone = 0;
      _progressTotal = 0;
      _journalResultsRestored = false;
    });
  }

  // ── Journal persistence ───────────────────────────────────────────────────

  Future<void> _persistSnapshot(
    Ipo ipo,
    ApplyQueueSnapshot snapshot,
  ) async {
    if (snapshot.status == ApplyQueueStatus.completed ||
        snapshot.status == ApplyQueueStatus.cancelled) {
      await widget.storage.clearApplyJournal();
      return;
    }
    await _saveJournal(
      ipo,
      pending: snapshot.pendingAccountIds,
      paused: snapshot.status != ApplyQueueStatus.running,
    );
  }

  Future<void> _saveJournal(
    Ipo ipo, {
    required List<String> pending,
    required bool paused,
  }) async {
    if (pending.isEmpty && _results.isEmpty) {
      await widget.storage.clearApplyJournal();
      return;
    }
    final journal = ApplyJournal(
      ipo: ipo,
      appliedKitta: _globalKitta(ipo),
      kittaOverrides: Map<String, int>.of(
        _kittaOverridesByIpo[ipo.id] ?? const {},
      ),
      pendingAccountIds: pending,
      results: _results,
      paused: paused,
    );
    await widget.storage.saveApplyJournal(journal);
  }

  Future<void> _resumeJournal() async {
    final journal = _journal;
    if (journal == null || _applying || _paused) return;
    final ipo = journal.ipo;
    if (!ipo.isOpenAt(DateTime.now())) {
      _showSnack('This issue has closed. Discard the saved run instead.');
      return;
    }

    final byId = <String, Account>{
      for (final account in _accounts) account.id: account,
    };
    final pendingAccounts = <Account>[];
    final skipped = <String>[];
    for (final id in _journalPending) {
      final account = byId[id];
      if (account == null || !_isEligible(account)) {
        skipped.add(id);
        continue;
      }
      pendingAccounts.add(account);
    }

    if (pendingAccounts.isEmpty) {
      _showSnack('No eligible accounts remain in the saved run.');
      return;
    }

    setState(() {
      _pinnedIpo = ipo;
      if (!_ipos.any((i) => i.id == ipo.id)) {
        _ipos = [ipo, ..._ipos];
      }
      _selectedIpo = ipo;
      _kittaByIpoId[ipo.id] = journal.appliedKitta;
      _kittaOverridesByIpo[ipo.id] = Map<String, int>.of(
        journal.kittaOverrides,
      );
      _results = Map<String, ApplyResult>.of(journal.results);
      _selectedAccounts
        ..clear()
        ..addAll(pendingAccounts.map((a) => a.id));
      _journalResultsRestored = true;
      _journal = null;
      _journalPending = const [];
      _journalMissing = const [];
      _progressDone = _results.length;
      _progressTotal = _results.length + pendingAccounts.length;
    });

    if (skipped.isNotEmpty) {
      _showSnack(
        'Skipped ${skipped.length} account(s) that are no longer eligible.',
      );
    }

    await _startRun(ipo, pendingAccounts, clearResults: false);
  }

  Future<void> _discardJournal() async {
    await widget.storage.clearApplyJournal();
    if (!mounted) return;
    setState(() {
      _journal = null;
      _journalPending = const [];
      _journalMissing = const [];
      if (_journalResultsRestored) {
        _results = {};
        _progressDone = 0;
        _progressTotal = 0;
        _journalResultsRestored = false;
      }
    });
    _showSnack('Saved run discarded.');
  }

  // ── Helpers ───────────────────────────────────────────────────────────────

  Account? _findAccount(List<Account> accounts, String id) {
    for (final account in accounts) {
      if (account.id == id) return account;
    }
    return null;
  }

  void _showSnack(String message) {
    if (!mounted) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final messenger = ScaffoldMessenger.maybeOf(context);
      messenger
        ?..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(message)));
    });
  }

  // ── Build ────────────────────────────────────────────────────────────────

  bool get _applyBlocking => _applying || _paused;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final accounts = _accounts;
    final selectedIpo = _selectedIpo;
    final selectedAccounts = accounts
        .where(
          (a) => _selectedAccounts.contains(a.id) && _isEligible(a),
        )
        .toList();

    final totalInvestment = selectedIpo == null
        ? 0.0
        : selectedAccounts.fold<double>(
            0,
            (sum, account) =>
                sum +
                _effectiveKitta(account, selectedIpo) * selectedIpo.sharePrice,
          );

    final failures = <_FailureInfo>[];
    for (final entry in _results.entries) {
      if (entry.value.success) continue;
      final account = _findAccount(accounts, entry.key);
      final message = (entry.value.message ?? '').trim();
      failures.add(
        _FailureInfo(
          name: account?.name ?? 'Removed account',
          message: message.isEmpty ? 'Application failed' : message,
        ),
      );
    }

    return Scaffold(
      backgroundColor: context.appBg,
      appBar: AppBar(
        title: const Text('Bulk Apply'),
        actions: [
          if (accounts.isNotEmpty &&
              !_applyBlocking &&
              !(_loading && _ipos.isEmpty))
            IconButton(
              icon: const Icon(Icons.refresh_rounded, size: 20),
              onPressed: _loadIpos,
              tooltip: 'Refresh open issues',
            ),
        ],
      ),
      body: _loading && _ipos.isEmpty
          ? const Center(child: AppSpinner(size: 28))
          : accounts.isEmpty
          ? EmptyState(
              icon: Icons.person_outline_rounded,
              title: 'No accounts added',
              subtitle: selectedIpo != null
                  ? 'Add and verify a MeroShare account to apply for ${selectedIpo.companyName}.'
                  : 'Add and verify a MeroShare account before applying for '
                        'issues in bulk.',
              action: widget.onAddAccount == null
                  ? null
                  : ElevatedButton.icon(
                      onPressed: widget.onAddAccount,
                      icon: const Icon(Icons.add_rounded, size: 18),
                      label: const Text('Add account'),
                    ),
            )
          : _buildBody(
              context,
              accounts,
              selectedIpo,
              selectedAccounts,
              totalInvestment,
              failures,
            ),
    );
  }

  Widget _buildBody(
    BuildContext context,
    List<Account> accounts,
    Ipo? selectedIpo,
    List<Account> selectedAccounts,
    double totalInvestment,
    List<_FailureInfo> failures,
  ) {
    final eligible = accounts.where(_isEligible).toList();
    final hasIpos = _ipos.isNotEmpty;
    final allEligibleSelected =
        eligible.isNotEmpty &&
        eligible.every((a) => _selectedAccounts.contains(a.id));
    final activeAccount = _activeAccountId == null
        ? null
        : _findAccount(accounts, _activeAccountId!);
    final overrideCount = selectedIpo == null
        ? 0
        : (_kittaOverridesByIpo[selectedIpo.id]?.length ?? 0);
    final canApply =
        selectedIpo != null &&
        selectedIpo.isOpenAt(DateTime.now()) &&
        selectedAccounts.isNotEmpty &&
        !_applyBlocking;

    final content = <Widget>[
      if (_journal != null) ...[
        _JournalBanner(
          journal: _journal!,
          pendingCount: _journalPending.length,
          missingCount: _journalMissing.length,
          open: _journal!.ipo.isOpenAt(DateTime.now()),
          onResume: _resumeJournal,
          onDiscard: _discardJournal,
        ),
        const SizedBox(height: 16),
      ],
      if (_fetchError != null && hasIpos) ...[
        NoticeBanner(
          icon: Icons.cloud_off_rounded,
          color: context.appWarning,
          background: context.appWarningLight,
          title: 'Showing saved issues',
          message: _fetchError!,
          action: TextButton(
            onPressed: _applyBlocking ? null : _loadIpos,
            child: const Text('Retry'),
          ),
        ),
        const SizedBox(height: 16),
      ],
      if (_results.isNotEmpty && !_applying) ...[
        _ApplySummary(
          success: _results.values.where((r) => r.success).length,
          failed: failures.length,
          failures: failures,
          onRetryFailed: _applyBlocking ? null : _retryFailed,
        ),
        const SizedBox(height: 18),
      ],
      if (_applying || _paused) ...[
        _ProgressCard(
          done: _progressDone,
          total: _progressTotal,
          paused: _paused,
          pauseRequested: _pauseRequested,
          activeName: activeAccount?.name,
        ),
        const SizedBox(height: 16),
      ],
      if (!hasIpos) ...[
        _buildEmptyIpos(context),
      ] else ...[
        const SectionHeader(title: 'Select IPO'),
        const SizedBox(height: 10),
        ..._ipos.map((ipo) {
          final open = ipo.isOpenAt(DateTime.now());
          return Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: _IpoSelector(
              ipo: ipo,
              selected: selectedIpo?.id == ipo.id,
              open: open,
              onTap: _applyBlocking || !open ? null : () => _selectIpo(ipo),
            ),
          );
        }),
        const SizedBox(height: 12),
        if (selectedIpo != null) ...[
          _KittaCard(
            ipo: selectedIpo,
            kitta: _globalKitta(selectedIpo),
            overrideCount: overrideCount,
            enabled: !_applyBlocking,
            onMinus: () => _adjustGlobalKitta(selectedIpo, -1),
            onPlus: () => _adjustGlobalKitta(selectedIpo, 1),
            onEdit: () => _editGlobalKitta(selectedIpo),
          ),
          SizedBox(height: eligible.isEmpty ? 20 : 8),
        ],
        SectionHeader(
          title: 'Accounts',
          trailing: eligible.isEmpty
              ? null
              : TextButton(
                  onPressed: _applyBlocking ? null : _toggleAllEligible,
                  style: TextButton.styleFrom(
                    foregroundColor: context.appAccent,
                    disabledForegroundColor: context.appInkLight,
                    minimumSize: const Size(44, 40),
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    textStyle: AppTheme.sans(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  child: Text(
                    allEligibleSelected ? 'Deselect all' : 'Select all',
                  ),
                ),
        ),
        if (eligible.isEmpty) const SizedBox(height: 10),
        if (eligible.isEmpty) ...[
          NoticeBanner(
            icon: Icons.error_outline_rounded,
            color: context.appWarning,
            background: context.appWarningLight,
            title: 'No accounts ready to apply',
            message:
                'Verify your accounts in the Accounts tab. Expired passwords, '
                'expired DEMAT/accounts, or inactive accounts must be fixed first.',
            action: widget.onAddAccount == null
                ? null
                : TextButton(
                    onPressed: widget.onAddAccount,
                    style: TextButton.styleFrom(
                      foregroundColor: context.appWarning,
                      minimumSize: const Size(44, 40),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 8,
                      ),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      textStyle: AppTheme.sans(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    child: const Text('Fix'),
                  ),
          ),
          const SizedBox(height: 10),
        ] else if (_apiAccount == null) ...[
          NoticeBanner(
            icon: Icons.key_off_rounded,
            color: context.appWarning,
            background: context.appWarningLight,
            message:
                'No account has MeroShare credentials saved yet. Add them in Accounts.',
          ),
          const SizedBox(height: 10),
        ],
        _AccountList(
          accounts: accounts,
          selected: _selectedAccounts,
          results: _results,
          applying: _applying,
          paused: _paused,
          activeAccountId: _activeAccountId,
          kittaFor: selectedIpo == null
              ? null
              : (account) => _effectiveKitta(account, selectedIpo),
          hasOverride: selectedIpo == null
              ? null
              : (account) => _hasKittaOverride(account, selectedIpo),
          onToggle: _applyBlocking ? null : _toggleAccount,
          onRetry: _applyBlocking ? null : _retryAccount,
          onEditKitta: !_applyBlocking && selectedIpo != null
              ? (account) => _editAccountKitta(account, selectedIpo)
              : null,
        ),
        const SizedBox(height: 100),
      ],
    ];

    return Column(
      children: [
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: content,
            ),
          ),
        ),
        if (hasIpos)
          _BottomBar(
            applying: _applying,
            paused: _paused,
            pauseRequested: _pauseRequested,
            cancelRequested: _cancelRequested,
            selectedCount: selectedAccounts.length,
            totalInvestment: totalInvestment,
            canApply: canApply,
            hasResults: _results.isNotEmpty,
            onApply: _applySelected,
            onPause: _pauseRun,
            onResume: _resumeRun,
            onCancel: _cancelRun,
            onClear: _clearResults,
          ),
      ],
    );
  }

  Widget _buildEmptyIpos(BuildContext context) {
    if (_fetchError != null) {
      return EmptyState(
        icon: Icons.wifi_off_rounded,
        title: 'Could not load open issues',
        subtitle: _fetchError!,
        action: ElevatedButton(
          onPressed: _loadIpos,
          child: const Text('Retry'),
        ),
      );
    }
    final noApiAccount = _apiAccount == null;
    return EmptyState(
      icon: Icons.inbox_outlined,
      title: 'No open IPOs',
      subtitle: noApiAccount
          ? 'Verify a MeroShare account to fetch live issues.'
          : 'Nothing is open for application right now. Refresh to check again.',
      action: OutlinedButton(
        onPressed: _loadIpos,
        child: const Text('Refresh'),
      ),
    );
  }
}

// ── Summary & progress ───────────────────────────────────────────────────────

class _FailureInfo {
  final String name;
  final String message;

  const _FailureInfo({required this.name, required this.message});
}

class _ApplySummary extends StatelessWidget {
  final int success;
  final int failed;
  final List<_FailureInfo> failures;
  final VoidCallback? onRetryFailed;

  const _ApplySummary({
    required this.success,
    required this.failed,
    required this.failures,
    this.onRetryFailed,
  });

  @override
  Widget build(BuildContext context) {
    final allOk = failed == 0;
    final accent = allOk ? context.appSuccess : context.appWarning;
    final bg = allOk ? context.appSuccessLight : context.appWarningLight;

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: accent.withValues(alpha: 0.3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                allOk
                    ? Icons.check_circle_outline_rounded
                    : Icons.warning_amber_rounded,
                size: 18,
                color: accent,
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Text(
                  allOk
                      ? '$success application${success == 1 ? '' : 's'} submitted successfully'
                      : '$success succeeded · $failed failed',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: accent,
                  ),
                ),
              ),
              if (!allOk && onRetryFailed != null)
                TextButton(
                  onPressed: onRetryFailed,
                  style: TextButton.styleFrom(
                    foregroundColor: context.appWarning,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    minimumSize: const Size(48, 48),
                  ),
                  child: const Text(
                    'Retry Failed',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                  ),
                ),
            ],
          ),
          if (failures.isNotEmpty) ...[
            const SizedBox(height: 8),
            const FlatDivider(),
            const SizedBox(height: 8),
            ...failures.map(
              (failure) => Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Icon(
                        Icons.close_rounded,
                        size: 12,
                        color: context.appWarning,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            failure.name,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: context.appInk,
                            ),
                          ),
                          Text(
                            failure.message,
                            style: TextStyle(
                              fontSize: 11,
                              height: 1.35,
                              color: context.appWarning,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _ProgressCard extends StatelessWidget {
  final int done;
  final int total;
  final bool paused;
  final bool pauseRequested;
  final String? activeName;

  const _ProgressCard({
    required this.done,
    required this.total,
    required this.paused,
    required this.pauseRequested,
    this.activeName,
  });

  @override
  Widget build(BuildContext context) {
    final pct = total <= 0
        ? 0.0
        : (done / total).clamp(0.0, 1.0).toDouble();
    final tint = paused ? context.appWarning : context.appAccent;

    return SurfaceCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              if (paused)
                Icon(
                  Icons.pause_circle_filled_rounded,
                  size: 16,
                  color: tint,
                )
              else
                const AppSpinner(size: 14),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  paused
                      ? 'Paused · $done of $total complete'
                      : activeName != null
                      ? 'Applying for $activeName'
                      : 'Applying · $done of $total',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: context.appInk,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '$done/$total',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: context.appInkMuted,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: pct,
              minHeight: 5,
              backgroundColor: context.appBorder,
              color: tint,
            ),
          ),
          if (!paused && pauseRequested) ...[
            const SizedBox(height: 8),
            Text(
              'Pausing after the current account finishes…',
              style: TextStyle(
                fontSize: 11,
                color: context.appInkMuted,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _JournalBanner extends StatelessWidget {
  final ApplyJournal journal;
  final int pendingCount;
  final int missingCount;
  final bool open;
  final VoidCallback onResume;
  final VoidCallback onDiscard;

  const _JournalBanner({
    required this.journal,
    required this.pendingCount,
    required this.missingCount,
    required this.open,
    required this.onResume,
    required this.onDiscard,
  });

  @override
  Widget build(BuildContext context) {
    final done = journal.results.length;
    final total = journal.totalCount;
    final pct = total <= 0 ? 0.0 : (done / total).clamp(0.0, 1.0).toDouble();

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: context.appAccentLight,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: context.appAccent.withValues(alpha: 0.28),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                Icons.history_rounded,
                size: 18,
                color: context.appAccent,
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'UNFINISHED RUN',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.7,
                        color: context.appAccent,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      journal.ipo.companyName,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: context.appInk,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '$done of $total accounts complete · $pendingCount remaining',
                      style: TextStyle(
                        fontSize: 11,
                        color: context.appInkMuted,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: pct,
              minHeight: 4,
              backgroundColor: context.appSurface,
              color: context.appAccent,
            ),
          ),
          if (!open) ...[
            const SizedBox(height: 8),
            Text(
              'This issue has closed. Resume is unavailable, but you can discard the saved run.',
              style: TextStyle(
                fontSize: 11,
                height: 1.35,
                fontWeight: FontWeight.w600,
                color: context.appWarning,
              ),
            ),
          ] else if (missingCount > 0) ...[
            const SizedBox(height: 8),
            Text(
              '$missingCount saved account${missingCount == 1 ? '' : 's'} no longer exist and will be skipped.',
              style: TextStyle(
                fontSize: 11,
                height: 1.35,
                fontWeight: FontWeight.w600,
                color: context.appWarning,
              ),
            ),
          ],
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: ElevatedButton(
                  onPressed: open ? onResume : null,
                  style: ElevatedButton.styleFrom(
                    minimumSize: const Size.fromHeight(42),
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                  ),
                  child: Text(open ? 'Resume saved run' : 'Issue closed'),
                ),
              ),
              const SizedBox(width: 10),
              OutlinedButton(
                onPressed: onDiscard,
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(0, 42),
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                ),
                child: const Text('Discard'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// ── Units editor card ────────────────────────────────────────────────────────

class _KittaCard extends StatelessWidget {
  final Ipo ipo;
  final int kitta;
  final int overrideCount;
  final bool enabled;
  final VoidCallback onMinus;
  final VoidCallback onPlus;
  final VoidCallback onEdit;

  const _KittaCard({
    required this.ipo,
    required this.kitta,
    required this.overrideCount,
    required this.enabled,
    required this.onMinus,
    required this.onPlus,
    required this.onEdit,
  });

  @override
  Widget build(BuildContext context) {
    final minimum = ipo.minShares > 0 ? ipo.minShares : 1;
    return SurfaceCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.tune_rounded,
                size: 16,
                color: context.appAccent,
              ),
              const SizedBox(width: 8),
              Text(
                'Units per account',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: context.appInk,
                ),
              ),
              const Spacer(),
              if (overrideCount > 0)
                TagChip(
                  label:
                      '$overrideCount custom',
                  color: context.appAccent,
                  bgColor: context.appAccentLight,
                ),
            ],
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              _StepButton(
                icon: Icons.remove_rounded,
                onTap: enabled && kitta > minimum ? onMinus : null,
              ),
              Expanded(
                child: InkWell(
                  onTap: enabled ? onEdit : null,
                  borderRadius: BorderRadius.circular(12),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Column(
                      children: [
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.baseline,
                            textBaseline: TextBaseline.alphabetic,
                            children: [
                              Text(
                                '$kitta',
                                style: TextStyle(
                                  fontSize: 26,
                                  fontWeight: FontWeight.w800,
                                  height: 1.1,
                                  color: context.appInk,
                                ),
                              ),
                              const SizedBox(width: 5),
                              Text(
                                'units each',
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                  color: context.appInkMuted,
                                ),
                              ),
                              if (enabled) ...[
                                const SizedBox(width: 5),
                                Icon(
                                  Icons.edit_rounded,
                                  size: 12,
                                  color: context.appInkMuted,
                                ),
                              ],
                            ],
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          '${_money(kitta * ipo.sharePrice)} per account',
                          style: TextStyle(
                            fontSize: 11,
                            color: context.appInkMuted,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              _StepButton(
                icon: Icons.add_rounded,
                onTap: enabled ? onPlus : null,
              ),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            'Minimum ${ipo.minShares > 0 ? ipo.minShares : 1} units · step '
            '${ipo.minShares > 0 ? ipo.minShares : 10} · tap the number to type an exact amount',
            style: TextStyle(
              fontSize: 11,
              height: 1.35,
              color: context.appInkMuted,
            ),
          ),
          if (overrideCount > 0) ...[
            const SizedBox(height: 6),
            Text(
              'Some selected accounts use custom units. Tap an account’s unit chip to change it.',
              style: TextStyle(
                fontSize: 11,
                height: 1.35,
                fontWeight: FontWeight.w600,
                color: context.appAccent,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _StepButton extends StatelessWidget {
  final IconData icon;
  final VoidCallback? onTap;
  final double size;

  const _StepButton({
    required this.icon,
    this.onTap,
    this.size = 42,
  });

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;
    return Material(
      color: context.appSurfaceAlt,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: SizedBox(
          width: size,
          height: size,
          child: Icon(
            icon,
            size: 19,
            color: enabled ? context.appInk : context.appInkLight,
          ),
        ),
      ),
    );
  }
}

// ── IPO selector ─────────────────────────────────────────────────────────────

class _IpoSelector extends StatelessWidget {
  final Ipo ipo;
  final bool selected;
  final bool open;
  final VoidCallback? onTap;

  const _IpoSelector({
    required this.ipo,
    required this.selected,
    required this.open,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final fmt = DateFormat('MMM d');
    final closingSoon = open && ipo.closingUrgent;
    final fg = !open
        ? context.appInkMuted
        : selected
        ? context.appAccent
        : context.appInk;
    final tagColor = !open
        ? context.appError
        : selected
        ? context.appAccent
        : context.appInkMuted;
    final tagBg = !open
        ? context.appErrorLight
        : selected
        ? context.appAccent.withValues(alpha: 0.15)
        : context.appSurfaceAlt;

    return Semantics(
      button: true,
      enabled: onTap != null,
      selected: selected,
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          padding: const EdgeInsets.all(13),
          decoration: BoxDecoration(
            color: selected ? context.appAccentLight : context.appSurface,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: selected
                  ? context.appAccent
                  : closingSoon
                  ? context.appWarning.withValues(alpha: 0.45)
                  : context.appBorder,
              width: selected ? 1.5 : 1,
            ),
          ),
          child: Row(
            children: [
              AnimatedContainer(
                duration: const Duration(milliseconds: 200),
                width: 18,
                height: 18,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: selected ? context.appAccent : context.appBorder,
                    width: 1.5,
                  ),
                  color: selected ? context.appAccent : Colors.transparent,
                ),
                child: selected
                    ? const Icon(Icons.check, size: 11, color: Colors.white)
                    : null,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      ipo.companyName,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: fg,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${ipo.symbol} · ${_money(ipo.sharePrice)} · Min ${ipo.minShares} units',
                      style: TextStyle(
                        fontSize: 11,
                        color: selected
                            ? context.appAccent
                            : context.appInkMuted,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 2),
                    Text(
                      !ipo.datesConfirmed
                          ? 'Dates not announced'
                          : open
                          ? 'Closes ${fmt.format(ipo.closeDate)}'
                          : 'Closed ${fmt.format(ipo.closeDate)}',
                      style: TextStyle(
                        fontSize: 11,
                        color: selected
                            ? context.appAccent
                            : context.appInkMuted,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  TagChip(
                    label: open ? issueTypeLabel(ipo.type) : 'Closed',
                    color: tagColor,
                    bgColor: tagBg,
                  ),
                  if (closingSoon) ...[
                    const SizedBox(height: 4),
                    Text(
                      ipo.daysLeft <= 0 ? 'Closes today' : 'Closing soon',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: context.appWarning,
                      ),
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ── Account list ─────────────────────────────────────────────────────────────

class _AccountList extends StatelessWidget {
  final List<Account> accounts;
  final Set<String> selected;
  final Map<String, ApplyResult> results;
  final bool applying;
  final bool paused;
  final String? activeAccountId;
  final int Function(Account)? kittaFor;
  final bool Function(Account)? hasOverride;
  final void Function(String)? onToggle;
  final void Function(Account)? onRetry;
  final void Function(Account)? onEditKitta;

  const _AccountList({
    required this.accounts,
    required this.selected,
    required this.results,
    required this.applying,
    required this.paused,
    this.activeAccountId,
    this.kittaFor,
    this.hasOverride,
    this.onToggle,
    this.onRetry,
    this.onEditKitta,
  });

  @override
  Widget build(BuildContext context) {
    return SurfaceCard(
      padding: EdgeInsets.zero,
      child: Column(
        children: accounts.asMap().entries.map((entry) {
          final account = entry.value;
          final issue = _accountIssueFor(account);
          final eligible = issue == null;
          final isSelected = eligible && selected.contains(account.id);
          final result = results[account.id];
          final isActive = activeAccountId == account.id;
          final isQueued =
              applying && isSelected && result == null && !isActive;
          final isPausedPending = paused && isSelected && result == null;
          final kitta = kittaFor?.call(account);
          final custom = hasOverride?.call(account) ?? false;

          return Column(
            children: [
              if (entry.key > 0) const FlatDivider(indent: 14),
              _AccountApplyTile(
                account: account,
                eligible: eligible,
                issue: issue,
                selected: isSelected,
                result: result,
                active: isActive,
                queued: isQueued,
                pausedPending: isPausedPending,
                kitta: eligible ? kitta : null,
                customKitta: custom,
                onTap: eligible && onToggle != null
                    ? () => onToggle!(account.id)
                    : null,
                onRetry: eligible && onRetry != null
                    ? () => onRetry!(account)
                    : null,
                onEditKitta:
                    eligible && !applying && !paused && onEditKitta != null
                    ? () => onEditKitta!(account)
                    : null,
              ),
            ],
          );
        }).toList(),
      ),
    );
  }
}

class _AccountApplyTile extends StatelessWidget {
  final Account account;
  final bool eligible;
  final _AccountIssue? issue;
  final bool selected;
  final ApplyResult? result;
  final bool active;
  final bool queued;
  final bool pausedPending;
  final int? kitta;
  final bool customKitta;
  final VoidCallback? onTap;
  final VoidCallback? onRetry;
  final VoidCallback? onEditKitta;

  const _AccountApplyTile({
    required this.account,
    required this.eligible,
    this.issue,
    required this.selected,
    this.result,
    required this.active,
    required this.queued,
    required this.pausedPending,
    this.kitta,
    this.customKitta = false,
    this.onTap,
    this.onRetry,
    this.onEditKitta,
  });

  @override
  Widget build(BuildContext context) {
    Color? tileColor;
    if (result != null) {
      tileColor = result!.success
          ? context.appSuccess.withValues(alpha: 0.06)
          : context.appError.withValues(alpha: 0.05);
    }

    final subtitle = StringBuffer(account.maskedBoid);
    if (account.dpName.isNotEmpty) subtitle.write(' · ${account.dpName}');

    return Material(
      color: tileColor ?? Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: _SelectionMark(
                  selected: selected,
                  enabled: eligible,
                ),
              ),
              const SizedBox(width: 10),
              AppAvatar(name: account.name, size: 38),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      account.name,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: eligible
                            ? context.appInk
                            : context.appInkMuted,
                      ),
                    ),
                    const SizedBox(height: 1),
                    Text(
                      subtitle.toString(),
                      style: TextStyle(
                        fontSize: 11,
                        color: context.appInkMuted,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (issue != null) ...[
                      const SizedBox(height: 6),
                      StatusBadge(
                        label: issue!.label,
                        type: issue!.type,
                        icon: issue!.icon,
                      ),
                    ],
                    if (eligible && kitta != null) ...[
                      const SizedBox(height: 7),
                      _KittaChip(
                        kitta: kitta!,
                        custom: customKitta,
                        onTap: onEditKitta,
                      ),
                    ],
                    if (result != null && !result!.success) ...[
                      const SizedBox(height: 7),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 9,
                          vertical: 7,
                        ),
                        decoration: BoxDecoration(
                          color: context.appErrorLight,
                          borderRadius: BorderRadius.circular(9),
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Padding(
                              padding: const EdgeInsets.only(top: 1),
                              child: Icon(
                                Icons.error_outline_rounded,
                                size: 13,
                                color: context.appError,
                              ),
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                (result!.message ?? '').trim().isEmpty
                                    ? 'Application failed'
                                    : result!.message!.trim(),
                                style: TextStyle(
                                  fontSize: 11,
                                  height: 1.35,
                                  fontWeight: FontWeight.w500,
                                  color: context.appError,
                                ),
                                maxLines: 4,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            if (onRetry != null) ...[
                              const SizedBox(width: 4),
                              InkWell(
                                onTap: onRetry,
                                borderRadius: BorderRadius.circular(6),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 2,
                                  ),
                                  child: Text(
                                    'Retry',
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w800,
                                      color: context.appError,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: _buildTrailing(context),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTrailing(BuildContext context) {
    if (active) return const AppSpinner(size: 16);
    if (result != null) return _ResultPill(success: result!.success);
    if (queued) {
      return Text(
        'Queued',
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w700,
          color: context.appInkMuted,
        ),
      );
    }
    if (pausedPending) {
      return Icon(
        Icons.pause_circle_outline_rounded,
        size: 17,
        color: context.appWarning,
      );
    }
    return const SizedBox.shrink();
  }
}

class _SelectionMark extends StatelessWidget {
  final bool selected;
  final bool enabled;

  const _SelectionMark({required this.selected, required this.enabled});

  @override
  Widget build(BuildContext context) {
    final Color fill;
    final Color border;
    if (!enabled) {
      fill = context.appSurfaceAlt;
      border = context.appBorder;
    } else if (selected) {
      fill = context.appAccent;
      border = context.appAccent;
    } else {
      fill = Colors.transparent;
      border = context.appBorder;
    }

    return Semantics(
      selected: enabled ? selected : false,
      enabled: enabled,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        width: 20,
        height: 20,
        decoration: BoxDecoration(
          color: fill,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: border, width: 1.5),
        ),
        alignment: Alignment.center,
        child: selected && enabled
            ? const Icon(Icons.check_rounded, size: 13, color: Colors.white)
            : !enabled
            ? Icon(
                Icons.remove_rounded,
                size: 12,
                color: context.appInkLight,
              )
            : null,
      ),
    );
  }
}

class _KittaChip extends StatelessWidget {
  final int kitta;
  final bool custom;
  final VoidCallback? onTap;

  const _KittaChip({
    required this.kitta,
    required this.custom,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final fg = custom ? context.appAccent : context.appInkMuted;
    final bg = custom ? context.appAccentLight : context.appSurfaceAlt;
    return Material(
      color: bg,
      borderRadius: BorderRadius.circular(8),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.tune_rounded, size: 11, color: fg),
              const SizedBox(width: 4),
              Text(
                '$kitta units',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: fg,
                ),
              ),
              if (custom) ...[
                const SizedBox(width: 3),
                Text(
                  'custom',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: fg,
                  ),
                ),
              ],
              if (onTap != null) ...[
                const SizedBox(width: 3),
                Icon(Icons.edit_rounded, size: 10, color: fg),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _ResultPill extends StatelessWidget {
  final bool success;

  const _ResultPill({required this.success});

  @override
  Widget build(BuildContext context) {
    return AnimatedContainer(
      duration: const Duration(milliseconds: 250),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: success ? context.appSuccessLight : context.appErrorLight,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            success ? Icons.check_rounded : Icons.close_rounded,
            size: 11,
            color: success ? context.appSuccess : context.appError,
          ),
          const SizedBox(width: 3),
          Text(
            success ? 'Applied' : 'Failed',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: success ? context.appSuccess : context.appError,
            ),
          ),
        ],
      ),
    );
  }
}

// ── Bottom action bar ────────────────────────────────────────────────────────

class _BottomBar extends StatelessWidget {
  final bool applying;
  final bool paused;
  final bool pauseRequested;
  final bool cancelRequested;
  final int selectedCount;
  final double totalInvestment;
  final bool canApply;
  final bool hasResults;
  final VoidCallback onApply;
  final VoidCallback onPause;
  final VoidCallback onResume;
  final VoidCallback onCancel;
  final VoidCallback onClear;

  const _BottomBar({
    required this.applying,
    required this.paused,
    required this.pauseRequested,
    required this.cancelRequested,
    required this.selectedCount,
    required this.totalInvestment,
    required this.canApply,
    required this.hasResults,
    required this.onApply,
    required this.onPause,
    required this.onResume,
    required this.onCancel,
    required this.onClear,
  });

  @override
  Widget build(BuildContext context) {
    if (applying) {
      return BottomActionBar(
        child: Row(
          children: [
            Expanded(
              child: OutlinedButton(
                onPressed: pauseRequested ? null : onPause,
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size.fromHeight(46),
                ),
                child: Text(pauseRequested ? 'Pausing…' : 'Pause'),
              ),
            ),
            const SizedBox(width: 10),
            TextButton(
              onPressed: cancelRequested ? null : onCancel,
              style: TextButton.styleFrom(
                foregroundColor: context.appError,
                minimumSize: const Size(0, 46),
                padding: const EdgeInsets.symmetric(horizontal: 16),
              ),
              child: Text(cancelRequested ? 'Stopping…' : 'Stop'),
            ),
          ],
        ),
      );
    }

    if (paused) {
      return BottomActionBar(
        child: Row(
          children: [
            Expanded(
              child: ElevatedButton(
                onPressed: onResume,
                style: ElevatedButton.styleFrom(
                  minimumSize: const Size.fromHeight(48),
                ),
                child: const Text('Resume applying'),
              ),
            ),
            const SizedBox(width: 10),
            OutlinedButton(
              onPressed: cancelRequested ? null : onCancel,
              style: OutlinedButton.styleFrom(
                minimumSize: const Size(0, 48),
                padding: const EdgeInsets.symmetric(horizontal: 16),
              ),
              child: const Text('Stop'),
            ),
          ],
        ),
      );
    }

    return BottomActionBar(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (selectedCount > 0) ...[
            Row(
              children: [
                Expanded(
                  child: Text(
                    '$selectedCount account${selectedCount == 1 ? '' : 's'} selected',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: context.appInkMuted,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  '${_money(totalInvestment)} total',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: context.appInk,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
          ],
          Row(
            children: [
              if (hasResults) ...[
                OutlinedButton(
                  onPressed: onClear,
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(0, 48),
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                  ),
                  child: const Text('Clear'),
                ),
                const SizedBox(width: 10),
              ],
              Expanded(
                child: ElevatedButton(
                  onPressed: canApply ? onApply : null,
                  style: ElevatedButton.styleFrom(
                    minimumSize: const Size.fromHeight(48),
                    backgroundColor: canApply
                        ? context.appAccent
                        : context.appSurfaceAlt,
                    foregroundColor: canApply
                        ? Colors.white
                        : context.appInkLight,
                  ),
                  child: Text(
                    selectedCount == 0
                        ? 'Select accounts to apply'
                        : 'Apply · $selectedCount account${selectedCount == 1 ? '' : 's'}',
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// ── Confirmation sheet ───────────────────────────────────────────────────────

class _ConfirmSheet extends StatelessWidget {
  final Ipo ipo;
  final List<Account> accounts;
  final int Function(Account) kittaFor;

  const _ConfirmSheet({
    required this.ipo,
    required this.accounts,
    required this.kittaFor,
  });

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final maxHeight =
        ((media.size.height - media.padding.top) * 0.9)
            .clamp(200.0, media.size.height)
            .toDouble();
    final kittas = accounts.map(kittaFor).toList();
    final totalUnits = kittas.fold<int>(0, (sum, k) => sum + k);
    final totalInvest = totalUnits * ipo.sharePrice;
    final uniform = kittas.isEmpty || kittas.every((k) => k == kittas.first);
    var minK = kittas.isEmpty ? 0 : kittas.first;
    var maxK = kittas.isEmpty ? 0 : kittas.first;
    for (final k in kittas) {
      if (k < minK) minK = k;
      if (k > maxK) maxK = k;
    }

    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: maxHeight),
      child: Container(
        decoration: BoxDecoration(
          color: context.appSurface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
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
                Flexible(
                  child: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Confirm bulk apply',
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w800,
                            color: context.appInk,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'Applications are submitted one account at a time with a short pause between accounts.',
                          style: TextStyle(
                            fontSize: 12,
                            height: 1.35,
                            color: context.appInkMuted,
                          ),
                        ),
                        const SizedBox(height: 16),
                        Container(
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                            color: context.appSurfaceAlt,
                            borderRadius: BorderRadius.circular(14),
                          ),
                          child: Column(
                            children: [
                              _ConfirmRow(
                                label: 'Company',
                                value: ipo.companyName,
                              ),
                              const SizedBox(height: 8),
                              _ConfirmRow(label: 'Symbol', value: ipo.symbol),
                              const SizedBox(height: 8),
                              _ConfirmRow(
                                label: 'Type',
                                value: issueTypeLabel(ipo.type),
                              ),
                              const SizedBox(height: 8),
                              _ConfirmRow(
                                label: 'Share price',
                                value: _money(ipo.sharePrice),
                              ),
                              const SizedBox(height: 8),
                              _ConfirmRow(
                                label: 'Accounts',
                                value: '${accounts.length}',
                              ),
                              const SizedBox(height: 8),
                              _ConfirmRow(
                                label: 'Units',
                                value: uniform
                                    ? '${kittas.isEmpty ? 0 : kittas.first} each'
                                    : 'Custom ($minK–$maxK each)',
                              ),
                              const SizedBox(height: 8),
                              _ConfirmRow(
                                label: 'Total units',
                                value: '$totalUnits',
                              ),
                              const Padding(
                                padding: EdgeInsets.symmetric(vertical: 10),
                                child: FlatDivider(),
                              ),
                              _ConfirmRow(
                                label: 'Total investment',
                                value: _money(totalInvest),
                                bold: true,
                              ),
                            ],
                          ),
                        ),
                        if (!uniform) ...[
                          const SizedBox(height: 10),
                          Text(
                            'Custom per-account units are included in the total.',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: context.appAccent,
                            ),
                          ),
                        ],
                        const SizedBox(height: 18),
                        Row(
                          children: [
                            Expanded(
                              child: OutlinedButton(
                                onPressed: () => Navigator.pop(context, false),
                                style: OutlinedButton.styleFrom(
                                  minimumSize: const Size.fromHeight(46),
                                ),
                                child: const Text('Cancel'),
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: ElevatedButton(
                                onPressed: () => Navigator.pop(context, true),
                                style: ElevatedButton.styleFrom(
                                  minimumSize: const Size.fromHeight(46),
                                ),
                                child: const Text('Apply now'),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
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

class _ConfirmRow extends StatelessWidget {
  final String label;
  final String value;
  final bool bold;

  const _ConfirmRow({
    required this.label,
    required this.value,
    this.bold = false,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: TextStyle(fontSize: 13, color: context.appInkMuted),
        ),
        const SizedBox(width: 16),
        Expanded(
          child: Text(
            value,
            textAlign: TextAlign.right,
            style: TextStyle(
              fontSize: bold ? 14 : 13,
              fontWeight: bold ? FontWeight.w800 : FontWeight.w600,
              color: context.appInk,
            ),
          ),
        ),
      ],
    );
  }
}

// ── Units entry sheet ────────────────────────────────────────────────────────

class _KittaSheetResult {
  final int? kitta;
  final bool resetToDefault;

  const _KittaSheetResult({this.kitta, this.resetToDefault = false});
}

class _KittaSheet extends StatefulWidget {
  final String title;
  final String subtitle;
  final int initialKitta;
  final int minKitta;
  final int step;
  final double sharePrice;

  /// Shows a reset action when non-null.
  ///
  /// When [resetKitta] is non-null the action applies that value (e.g. reset
  /// to the IPO minimum). When it is null the action removes a per-account
  /// override so the account falls back to the global default.
  final String? resetLabel;
  final int? resetKitta;

  const _KittaSheet({
    required this.title,
    required this.subtitle,
    required this.initialKitta,
    required this.minKitta,
    required this.step,
    required this.sharePrice,
    this.resetLabel,
    this.resetKitta,
  });

  @override
  State<_KittaSheet> createState() => _KittaSheetState();
}

class _KittaSheetState extends State<_KittaSheet> {
  late final TextEditingController _controller;

  static const int _maxKitta = 1000000;

  int get _value => int.tryParse(_controller.text.trim()) ?? 0;

  bool get _valid => _value >= widget.minKitta && _value <= _maxKitta;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: '${widget.initialKitta}');
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _bump(int direction) {
    final current = _value < widget.minKitta ? widget.minKitta : _value;
    final next = (current + direction * widget.step)
        .clamp(widget.minKitta, _maxKitta)
        .toInt();
    final text = '$next';
    _controller.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
    setState(() {});
  }

  void _save() {
    if (!_valid) return;
    Navigator.pop(context, _KittaSheetResult(kitta: _value));
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final keyboardInset = media.viewInsets.bottom;
    final maxHeight =
        ((media.size.height - media.padding.top - keyboardInset) * 0.92)
            .clamp(160.0, media.size.height)
            .toDouble();
    final error = _value > 0 && !_valid
        ? 'Enter between ${widget.minKitta} and $_maxKitta units'
        : null;

    return Padding(
      padding: EdgeInsets.only(bottom: keyboardInset),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: Container(
          decoration: BoxDecoration(
            color: context.appSurface,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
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
                  Flexible(
                    child: SingleChildScrollView(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            widget.title,
                            style: TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w800,
                              color: context.appInk,
                            ),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          const SizedBox(height: 3),
                          Text(
                            widget.subtitle,
                            style: TextStyle(
                              fontSize: 12,
                              color: context.appInkMuted,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          const SizedBox(height: 18),
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Padding(
                                padding: const EdgeInsets.only(top: 6),
                                child: _StepButton(
                                  icon: Icons.remove_rounded,
                                  size: 44,
                                  onTap: _value > widget.minKitta
                                      ? () => _bump(-1)
                                      : null,
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: TextField(
                                  controller: _controller,
                                  keyboardType: TextInputType.number,
                                  textAlign: TextAlign.center,
                                  autofocus: true,
                                  inputFormatters: [
                                    FilteringTextInputFormatter.digitsOnly,
                                    LengthLimitingTextInputFormatter(7),
                                  ],
                                  style: TextStyle(
                                    fontSize: 26,
                                    fontWeight: FontWeight.w800,
                                    color: context.appInk,
                                  ),
                                  decoration: InputDecoration(
                                    isDense: true,
                                    hintText: '${widget.minKitta}',
                                    suffixText: 'units',
                                    suffixStyle: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                      color: context.appInkMuted,
                                    ),
                                    helperText:
                                        'Minimum ${widget.minKitta} units',
                                    errorText: error,
                                    contentPadding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                      vertical: 14,
                                    ),
                                  ),
                                  onChanged: (_) => setState(() {}),
                                  onSubmitted: (_) => _save(),
                                ),
                              ),
                              const SizedBox(width: 10),
                              Padding(
                                padding: const EdgeInsets.only(top: 6),
                                child: _StepButton(
                                  icon: Icons.add_rounded,
                                  size: 44,
                                  onTap: () => _bump(1),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          Text(
                            _valid
                                ? '${_money(_value * widget.sharePrice)} at ${_money(widget.sharePrice)} per unit'
                                : 'Enter a valid number of units to continue.',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: _valid
                                  ? context.appInkMuted
                                  : context.appError,
                            ),
                          ),
                          if (widget.resetLabel != null) ...[
                            const SizedBox(height: 2),
                            TextButton(
                              onPressed: () => Navigator.pop(
                                context,
                                _KittaSheetResult(
                                  kitta: widget.resetKitta,
                                  resetToDefault: widget.resetKitta == null,
                                ),
                              ),
                              style: TextButton.styleFrom(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 4,
                                ),
                                minimumSize: const Size(0, 36),
                              ),
                              child: Text(widget.resetLabel!),
                            ),
                          ],
                          const SizedBox(height: 12),
                          Row(
                            children: [
                              Expanded(
                                child: OutlinedButton(
                                  onPressed: () => Navigator.pop(context),
                                  style: OutlinedButton.styleFrom(
                                    minimumSize: const Size.fromHeight(46),
                                  ),
                                  child: const Text('Cancel'),
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: ElevatedButton(
                                  onPressed: _valid ? _save : null,
                                  style: ElevatedButton.styleFrom(
                                    minimumSize: const Size.fromHeight(46),
                                  ),
                                  child: const Text('Save'),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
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

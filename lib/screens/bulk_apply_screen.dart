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
import '../widgets/app_header.dart';
import '../widgets/bank_balance_sheet.dart';
import '../widgets/shared_widgets.dart';

final NumberFormat _moneyFormat = NumberFormat('#,##0');
final DateFormat _shortDateFormat = DateFormat('d MMM');

String _money(num value) {
  final neg = value < 0;
  final formatted = _moneyFormat.format(value.abs());
  return '${neg ? '-' : ''}Rs $formatted';
}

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

/// An account whose entered bank balance does not cover its application.
typedef _LowBalance = ({Account account, double available, double shortfall});

String _lowBalanceMessage(List<_LowBalance> low) {
  final lines = [
    for (final item in low.take(3))
      '${item.account.name} has ${_money(item.available)}, '
          'needs ${_money(item.shortfall)} more.',
    if (low.length > 3) 'And ${low.length - 3} more.',
  ];
  return lines.join('\n');
}

String _lowBalanceTitle(int count) => count == 1
    ? 'Bank balance looks too low'
    : 'Bank balance looks too low in $count accounts';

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
  bool _accountsExpanded = false;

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
  late int _lastBankBalancesRevision;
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
    _lastBankBalancesRevision = widget.storage.bankBalancesRevision;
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
        _accountsExpanded = false;
      });
      return;
    }

    final balancesRev = widget.storage.bankBalancesRevision;
    final balancesChanged = balancesRev != _lastBankBalancesRevision;
    _lastBankBalancesRevision = balancesRev;

    final accountsRev = widget.storage.accountsRevision;
    if (accountsRev == _lastAccountsRevision) {
      if (balancesChanged) setState(() {});
      return;
    }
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

  void _setGlobalKitta(Ipo ipo, int target) {
    if (_applying || _paused) return;
    final minimum = _defaultKitta(ipo);
    final next = target.clamp(minimum, 1000000).toInt();
    if (next == _globalKitta(ipo)) return;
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

  // ── Bank balance ──────────────────────────────────────────────────────────

  /// Accounts whose entered balance is below the cost of applying for [ipo].
  /// Accounts without an entered balance are never flagged.
  List<_LowBalance> _lowBalances(Ipo ipo, List<Account> accounts) {
    final low = <_LowBalance>[];
    for (final account in accounts) {
      final balance = widget.storage.getBankBalance(account.id);
      if (balance == null) continue;
      final shortfall = balance.shortfallFor(
        ipo.id,
        _effectiveKitta(account, ipo) * ipo.sharePrice,
      );
      if (shortfall > 0) {
        low.add((
          account: account,
          available: balance.available,
          shortfall: shortfall,
        ));
      }
    }
    return low;
  }

  Future<void> _holdBalance(Account account, Ipo ipo, int kitta) async {
    try {
      await widget.storage.holdBankBalance(
        account.id,
        ipo.id,
        kitta * ipo.sharePrice,
      );
    } catch (_) {
      // The application itself succeeded; a stale balance must not hide that.
    }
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
        lowBalances: _lowBalances(ipo, accounts),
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
      _accountsExpanded = false;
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
        if (result.success) {
          unawaited(
            _holdBalance(account, ipo, _effectiveKitta(account, ipo)),
          );
        }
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
        backgroundColor: dialogContext.appSurface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(color: dialogContext.appBorder),
        ),
        title: Text(
          'Stop applying?',
          style: TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.w600,
            color: dialogContext.appInk,
          ),
        ),
        content: Text(
          _applying
              ? 'The current account will finish, then the remaining accounts '
                    'will be skipped. Completed results are kept.'
              : 'The remaining accounts will be skipped. Completed results are kept.',
          style: TextStyle(
            fontSize: 14,
            height: 1.45,
            color: dialogContext.appInkMuted,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Keep going'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            style: TextButton.styleFrom(
              foregroundColor: dialogContext.appError,
            ),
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

  Future<void> _showIpoPickerSheet() async {
    if (_applyBlocking || _ipos.length <= 1) return;
    final picked = await showModalBottomSheet<Ipo>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _IpoPickerSheet(
        ipos: _ipos,
        selectedId: _selectedIpo?.id,
      ),
    );
    if (picked == null || !mounted) return;
    _selectIpo(picked);
  }

  Future<void> _showAccountUnitsPicker(
    Ipo ipo,
    List<Account> selectedAccounts,
  ) async {
    if (_applyBlocking || selectedAccounts.isEmpty) return;
    final picked = await showModalBottomSheet<Account>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _AccountUnitsPickerSheet(
        ipo: ipo,
        accounts: selectedAccounts,
        kittaFor: (account) => _effectiveKitta(account, ipo),
        hasOverride: (account) => _hasKittaOverride(account, ipo),
      ),
    );
    if (picked == null || !mounted) return;
    await _editAccountKitta(picked, ipo);
  }

  ({String text, bool isWarning}) _accountsSummary(List<Account> accounts) {
    final withProblem = <({Account account, String reason})>[];
    final byChoice = <Account>[];

    for (final account in accounts) {
      final issue = _accountIssueFor(account);
      if (issue != null) {
        withProblem.add((
          account: account,
          reason: _formatIssueReason(issue.label),
        ));
      } else if (!_selectedAccounts.contains(account.id)) {
        byChoice.add(account);
      }
    }

    final totalLeftOut = withProblem.length + byChoice.length;
    if (totalLeftOut == 0) {
      return (text: 'All accounts are included', isWarning: false);
    }

    final isWarning = withProblem.isNotEmpty;
    if (totalLeftOut == 1) {
      if (withProblem.isNotEmpty) {
        final item = withProblem.first;
        return (
          text: '${item.account.name} is left out, ${item.reason}',
          isWarning: true,
        );
      }
      return (text: '${byChoice.first.name} is left out', isWarning: false);
    }

    final entries = <String>[
      for (final item in withProblem) '${item.account.name} ${item.reason}',
      for (final account in byChoice) '${account.name} not selected',
    ];
    final shown = entries.take(2).join(', ');
    final remaining = entries.length - 2;
    final summary = remaining > 0
        ? '$totalLeftOut left out: $shown and $remaining more'
        : '$totalLeftOut left out: $shown';
    return (text: summary, isWarning: isWarning);
  }

  List<_RunEntry> _buildRunEntries(List<Account> accounts, Ipo? selectedIpo) {
    final entries = <_RunEntry>[];
    final includedIds = <String>{};

    for (final account in accounts) {
      final result = _results[account.id];
      final isActive = _activeAccountId == account.id;
      final isSelectedPending =
          (_applying || _paused) &&
          _isEligible(account) &&
          _selectedAccounts.contains(account.id) &&
          result == null;
      if (result != null || isActive || isSelectedPending) {
        includedIds.add(account.id);
        entries.add(
          _RunEntry(
            account: account,
            name: account.name,
            maskedBoid: account.maskedBoid,
            kitta: selectedIpo == null
                ? null
                : _effectiveKitta(account, selectedIpo),
            result: result,
            active: isActive,
            canRetry:
                result != null &&
                !result.success &&
                _isEligible(account) &&
                !_applyBlocking,
          ),
        );
      }
    }

    for (final entry in _results.entries) {
      if (includedIds.contains(entry.key)) continue;
      entries.add(
        _RunEntry(
          account: null,
          name: 'Removed account',
          maskedBoid: null,
          kitta: null,
          result: entry.value,
          active: false,
          canRetry: false,
        ),
      );
    }

    return entries;
  }

  Widget _buildPageHeader(BuildContext context, {required bool showRefresh}) {
    return PageTitle(
      title: 'Bulk apply',
      trailing: showRefresh
          ? IconButton(
              icon: Icon(
                Icons.refresh_rounded,
                size: 20,
                color: context.appInkMuted,
              ),
              onPressed: _loadIpos,
              tooltip: 'Refresh open issues',
              style: IconButton.styleFrom(
                minimumSize: const Size(44, 44),
                fixedSize: const Size(44, 44),
                padding: EdgeInsets.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
            )
          : null,
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final accounts = _accounts;
    final selectedIpo = _selectedIpo;
    final selectedAccounts = accounts
        .where((a) => _selectedAccounts.contains(a.id) && _isEligible(a))
        .toList();

    final totalInvestment = selectedIpo == null
        ? 0.0
        : selectedAccounts.fold<double>(
            0,
            (sum, account) =>
                sum +
                _effectiveKitta(account, selectedIpo) * selectedIpo.sharePrice,
          );

    final showRefresh =
        accounts.isNotEmpty && !_applyBlocking && !(_loading && _ipos.isEmpty);

    return Scaffold(
      backgroundColor: context.appBg,
      appBar: AppHeader(storage: widget.storage),
      body: _loading && _ipos.isEmpty
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
                  child: _buildPageHeader(context, showRefresh: false),
                ),
                const Expanded(child: Center(child: AppSpinner(size: 28))),
              ],
            )
          : accounts.isEmpty
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
                  child: _buildPageHeader(context, showRefresh: false),
                ),
                Expanded(
                  child: Center(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.symmetric(horizontal: 20),
                      child: EmptyState(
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
                      ),
                    ),
                  ),
                ),
              ],
            )
          : _buildBody(
              context,
              accounts,
              selectedIpo,
              selectedAccounts,
              totalInvestment,
              showRefresh: showRefresh,
            ),
    );
  }

  Widget _buildBody(
    BuildContext context,
    List<Account> accounts,
    Ipo? selectedIpo,
    List<Account> selectedAccounts,
    double totalInvestment, {
    required bool showRefresh,
  }) {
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

    final showProgressSection = _applying || _paused || _results.isNotEmpty;
    final runEntries = showProgressSection
        ? _buildRunEntries(accounts, selectedIpo)
        : const <_RunEntry>[];
    final successCount = _results.values.where((r) => r.success).length;
    final failedCount = _results.values.where((r) => !r.success).length;

    final uniformUnits =
        selectedIpo != null &&
        selectedAccounts.isNotEmpty &&
        selectedAccounts.every(
          (a) =>
              _effectiveKitta(a, selectedIpo) ==
              _effectiveKitta(selectedAccounts.first, selectedIpo),
        );
    final perAccountAmount = uniformUnits
        ? _effectiveKitta(selectedAccounts.first, selectedIpo) *
              selectedIpo.sharePrice
        : null;

    final lowBalances = selectedIpo == null || _applyBlocking
        ? const <_LowBalance>[]
        : _lowBalances(selectedIpo, selectedAccounts);
    final lowBalanceIds = lowBalances.map((item) => item.account.id).toSet();

    final summary = _accountsSummary(accounts);
    final picks = accounts.map((account) {
      final issue = _accountIssueFor(account);
      final isSelected = issue == null && _selectedAccounts.contains(account.id);
      final hasOverride =
          selectedIpo != null && _hasKittaOverride(account, selectedIpo);
      return AccountPick(
        id: account.id,
        name: account.name,
        selected: isSelected,
        problem: issue?.label,
        note: issue == null && hasOverride
            ? '${_effectiveKitta(account, selectedIpo)} units'
            : null,
        warning: lowBalanceIds.contains(account.id) ? 'Low balance' : null,
      );
    }).toList();

    final content = <Widget>[
      _buildPageHeader(context, showRefresh: showRefresh),
      const SizedBox(height: 14),
      if (_journal != null) ...[
        _JournalBanner(
          journal: _journal!,
          pendingCount: _journalPending.length,
          missingCount: _journalMissing.length,
          open: _journal!.ipo.isOpenAt(DateTime.now()),
          onResume: _resumeJournal,
          onDiscard: _discardJournal,
        ),
        const SizedBox(height: 14),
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
            style: TextButton.styleFrom(
              foregroundColor: context.appWarning,
              minimumSize: const Size(44, 44),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: const Text('Retry'),
          ),
        ),
        const SizedBox(height: 14),
      ],
      if (showProgressSection) ...[
        if (_applying || _paused) ...[
          _ProgressCard(
            done: _progressDone,
            total: _progressTotal,
            paused: _paused,
            pauseRequested: _pauseRequested,
            activeName: activeAccount?.name,
          ),
          const SizedBox(height: 14),
        ],
        if (_results.isNotEmpty && !_applying) ...[
          _ApplySummary(
            success: successCount,
            failed: failedCount,
            onRetryFailed: _applyBlocking ? null : _retryFailed,
          ),
          const SizedBox(height: 14),
        ],
        if (runEntries.isNotEmpty) ...[
          const SectionHeader(title: 'Applications'),
          const SizedBox(height: 10),
          _ApplicationsCard(
            entries: runEntries,
            paused: _paused,
            onRetry: _retryAccount,
          ),
          const SizedBox(height: 16),
        ],
      ],
      if (!hasIpos) ...[
        _buildEmptyIpos(context),
      ] else ...[
        if (selectedIpo != null) ...[
          _IpoAndUnitsCard(
            ipo: selectedIpo,
            hasMultipleIpos: _ipos.length > 1,
            kitta: _globalKitta(selectedIpo),
            overrideCount: overrideCount,
            enabled: !_applyBlocking,
            onPickIpo: _showIpoPickerSheet,
            onMinus: () => _adjustGlobalKitta(selectedIpo, -1),
            onPlus: () => _adjustGlobalKitta(selectedIpo, 1),
            onEdit: () => _editGlobalKitta(selectedIpo),
            onSelectQuick: (value) => _setGlobalKitta(selectedIpo, value),
          ),
          const SizedBox(height: 14),
        ],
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
                      minimumSize: const Size(44, 44),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 8,
                      ),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    child: const Text('Fix'),
                  ),
          ),
          const SizedBox(height: 14),
        ] else if (_apiAccount == null) ...[
          NoticeBanner(
            icon: Icons.key_off_rounded,
            color: context.appWarning,
            background: context.appWarningLight,
            message:
                'No account has MeroShare credentials saved yet. Add them in Accounts.',
          ),
          const SizedBox(height: 14),
        ],
        AccountsDropdownCard(
          selectedCount: selectedAccounts.length,
          totalCount: accounts.length,
          summary: summary.text,
          summaryIsWarning: summary.isWarning,
          expanded: _accountsExpanded,
          onToggleExpanded: () =>
              setState(() => _accountsExpanded = !_accountsExpanded),
          selectAllLabel: eligible.isEmpty
              ? null
              : (allEligibleSelected ? 'Deselect all' : 'Select all'),
          onSelectAll: _applyBlocking || eligible.isEmpty
              ? null
              : _toggleAllEligible,
          picks: picks,
          onToggleAccount: _applyBlocking ? null : _toggleAccount,
          footer: selectedIpo == null
              ? null
              : TextButton(
                  onPressed: _applyBlocking || selectedAccounts.isEmpty
                      ? null
                      : () => _showAccountUnitsPicker(
                          selectedIpo,
                          selectedAccounts,
                        ),
                  style: TextButton.styleFrom(
                    minimumSize: const Size(44, 44),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                  ),
                  child: const Text(
                    'Set different units for an account',
                    textAlign: TextAlign.center,
                  ),
                ),
        ),
        if (lowBalances.isNotEmpty) ...[
          const SizedBox(height: 14),
          NoticeBanner(
            icon: Icons.account_balance_wallet_outlined,
            color: context.appWarning,
            background: context.appWarningLight,
            title: _lowBalanceTitle(lowBalances.length),
            message: _lowBalanceMessage(lowBalances),
            // Updates the first listed account; once it is fixed the banner
            // moves on to the next one.
            action: TextButton(
              onPressed: () => showBankBalanceSheet(
                context,
                storage: widget.storage,
                account: lowBalances.first.account,
              ),
              style: TextButton.styleFrom(
                foregroundColor: context.appWarning,
                minimumSize: const Size(44, 44),
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: const Text('Update'),
            ),
          ),
        ],
        const SizedBox(height: 16),
      ],
    ];

    return Column(
      children: [
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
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
            perAccountAmount: perAccountAmount,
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

String _formatIssueReason(String label) {
  if (label.isEmpty || label.startsWith('DEMAT')) return label;
  return '${label[0].toLowerCase()}${label.substring(1)}';
}

({String text, bool urgent, bool closed}) _ipoCloseStatus(
  Ipo ipo,
  DateTime now,
) {
  if (!ipo.datesConfirmed) {
    return (text: 'Dates not announced', urgent: false, closed: false);
  }
  if (!ipo.isOpenAt(now)) {
    return (
      text: 'Closed ${_shortDateFormat.format(ipo.closeDate)}',
      urgent: false,
      closed: true,
    );
  }
  if (ipo.closingUrgentAt(now)) {
    final days = ipo.daysLeftAt(now);
    return (
      text: days <= 0 ? 'Closes today' : 'Closes tomorrow',
      urgent: true,
      closed: false,
    );
  }
  return (
    text: 'Closes ${_shortDateFormat.format(ipo.closeDate)}',
    urgent: false,
    closed: false,
  );
}

// ── Summary & progress ───────────────────────────────────────────────────────

class _ApplySummary extends StatelessWidget {
  final int success;
  final int failed;
  final VoidCallback? onRetryFailed;

  const _ApplySummary({
    required this.success,
    required this.failed,
    this.onRetryFailed,
  });

  @override
  Widget build(BuildContext context) {
    final allOk = failed == 0;
    final tint = allOk ? context.appSuccess : context.appWarning;
    final bg = allOk ? context.appSuccessLight : context.appWarningLight;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: tint.withValues(alpha: 0.25)),
      ),
      child: Row(
        children: [
          Icon(
            allOk
                ? Icons.check_circle_outline_rounded
                : Icons.warning_amber_rounded,
            size: 18,
            color: tint,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              allOk
                  ? '$success application${success == 1 ? '' : 's'} submitted'
                  : '$success succeeded • $failed failed',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: tint,
              ),
            ),
          ),
          if (!allOk && onRetryFailed != null) ...[
            const SizedBox(width: 8),
            TextButton(
              onPressed: onRetryFailed,
              style: TextButton.styleFrom(
                foregroundColor: context.appWarning,
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
                minimumSize: const Size(44, 44),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: const Text('Retry failed'),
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
    final pct = total <= 0 ? 0.0 : (done / total).clamp(0.0, 1.0).toDouble();
    final tint = paused ? context.appWarning : context.appAccent;

    return SurfaceCard(
      radius: 18,
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              if (paused)
                Icon(Icons.pause_circle_filled_rounded, size: 18, color: tint)
              else
                const AppSpinner(size: 16),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  paused
                      ? 'Paused • $done of $total complete'
                      : activeName != null
                      ? 'Applying for $activeName'
                      : 'Applying • $done of $total',
                  style: TextStyle(
                    fontSize: 14,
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
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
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
              backgroundColor: context.appSurfaceAlt,
              color: tint,
            ),
          ),
          if (!paused && pauseRequested) ...[
            const SizedBox(height: 8),
            Text(
              'Pausing after the current account finishes…',
              style: TextStyle(fontSize: 12, color: context.appInkMuted),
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
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: context.appSurfaceAlt,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: context.appAccent.withValues(alpha: 0.24)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 1),
                child: Icon(
                  Icons.history_rounded,
                  size: 18,
                  color: context.appAccent,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Unfinished run',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: context.appAccent,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      journal.ipo.companyName,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: context.appInk,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '$done of $total accounts complete • $pendingCount remaining',
                      style: TextStyle(
                        fontSize: 12,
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
                fontSize: 12,
                height: 1.35,
                fontWeight: FontWeight.w500,
                color: context.appWarning,
              ),
            ),
          ] else if (missingCount > 0) ...[
            const SizedBox(height: 8),
            Text(
              '$missingCount saved account${missingCount == 1 ? '' : 's'} no longer exist and will be skipped.',
              style: TextStyle(
                fontSize: 12,
                height: 1.35,
                fontWeight: FontWeight.w500,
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
                    minimumSize: const Size.fromHeight(46),
                    backgroundColor: context.appButton,
                    foregroundColor: context.appOnButton,
                    disabledBackgroundColor: context.appSurface,
                    disabledForegroundColor: context.appInkLight,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                  ),
                  child: Text(
                    open ? 'Resume saved run' : 'Issue closed',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              OutlinedButton(
                onPressed: onDiscard,
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(44, 46),
                  padding: const EdgeInsets.symmetric(horizontal: 16),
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

class _RunEntry {
  final Account? account;
  final String name;
  final String? maskedBoid;
  final int? kitta;
  final ApplyResult? result;
  final bool active;
  final bool canRetry;

  const _RunEntry({
    required this.account,
    required this.name,
    required this.maskedBoid,
    required this.kitta,
    required this.result,
    required this.active,
    required this.canRetry,
  });
}

class _ApplicationsCard extends StatelessWidget {
  final List<_RunEntry> entries;
  final bool paused;
  final void Function(Account account) onRetry;

  const _ApplicationsCard({
    required this.entries,
    required this.paused,
    required this.onRetry,
  });

  @override
  Widget build(BuildContext context) {
    return SurfaceCard(
      radius: 18,
      padding: EdgeInsets.zero,
      child: Column(
        children: [
          for (var i = 0; i < entries.length; i++) ...[
            if (i > 0)
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 16),
                child: FlatDivider(),
              ),
            _ApplicationRunRow(
              entry: entries[i],
              paused: paused,
              onRetry: onRetry,
            ),
          ],
        ],
      ),
    );
  }
}

class _ApplicationRunRow extends StatelessWidget {
  final _RunEntry entry;
  final bool paused;
  final void Function(Account account) onRetry;

  const _ApplicationRunRow({
    required this.entry,
    required this.paused,
    required this.onRetry,
  });

  @override
  Widget build(BuildContext context) {
    final result = entry.result;
    final failed = result != null && !result.success;
    final failureMessage = (result?.message ?? '').trim().isEmpty
        ? 'Application failed'
        : result!.message!.trim();
    final metaParts = <String>[
      if (entry.maskedBoid != null && entry.maskedBoid!.isNotEmpty)
        entry.maskedBoid!,
      if (entry.kitta != null) '${entry.kitta} units',
    ];
    final subtitle = metaParts.join(' • ');

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      entry.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: context.appInk,
                      ),
                    ),
                    if (subtitle.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          color: context.appInkMuted,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 10),
              _buildStatus(context),
            ],
          ),
          if (failed) ...[
            const SizedBox(height: 6),
            Text(
              failureMessage,
              style: TextStyle(
                fontSize: 12,
                height: 1.35,
                color: context.appError,
              ),
            ),
            if (entry.canRetry && entry.account != null) ...[
              const SizedBox(height: 2),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  onPressed: () => onRetry(entry.account!),
                  style: TextButton.styleFrom(
                    foregroundColor: context.appAccent,
                    alignment: Alignment.centerLeft,
                    padding: const EdgeInsets.fromLTRB(0, 8, 8, 8),
                    minimumSize: const Size(44, 44),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: const Text('Retry'),
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }

  Widget _buildStatus(BuildContext context) {
    if (entry.active) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const AppSpinner(size: 14),
          const SizedBox(width: 6),
          Text(
            'Applying',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: context.appAccent,
            ),
          ),
        ],
      );
    }
    if (entry.result != null) {
      return StatusBadge(
        label: entry.result!.success ? 'Applied' : 'Failed',
        type: entry.result!.success ? StatusType.success : StatusType.error,
      );
    }
    if (paused) {
      return Text(
        'Paused',
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: context.appWarning,
        ),
      );
    }
    return Text(
      'Waiting',
      style: TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.w600,
        color: context.appInkMuted,
      ),
    );
  }
}

// ── IPO & units card ─────────────────────────────────────────────────────────

class _IpoAndUnitsCard extends StatelessWidget {
  final Ipo ipo;
  final bool hasMultipleIpos;
  final int kitta;
  final int overrideCount;
  final bool enabled;
  final VoidCallback onPickIpo;
  final VoidCallback onMinus;
  final VoidCallback onPlus;
  final VoidCallback onEdit;
  final ValueChanged<int> onSelectQuick;

  const _IpoAndUnitsCard({
    required this.ipo,
    required this.hasMultipleIpos,
    required this.kitta,
    required this.overrideCount,
    required this.enabled,
    required this.onPickIpo,
    required this.onMinus,
    required this.onPlus,
    required this.onEdit,
    required this.onSelectQuick,
  });

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final closeStatus = _ipoCloseStatus(ipo, now);
    final closeColor = closeStatus.closed
        ? context.appError
        : closeStatus.urgent
        ? context.appWarning
        : context.appInkMuted;
    final minimum = ipo.minShares > 0 ? ipo.minShares : 1;
    final quickBase = ipo.minShares > 0 ? ipo.minShares : 10;
    final quickChoices = [
      quickBase,
      quickBase * 2,
      quickBase * 5,
      quickBase * 10,
    ];
    final canPickIpo = hasMultipleIpos && enabled;

    final labelBlock = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          'Units per account',
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w600,
            color: context.appInk,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          'Minimum $minimum',
          style: TextStyle(
            fontSize: 12,
            color: context.appInkMuted,
          ),
        ),
      ],
    );

    final stepper = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _StepButton(
          icon: Icons.remove_rounded,
          tooltip: 'Decrease units',
          onTap: enabled && kitta > minimum ? onMinus : null,
        ),
        const SizedBox(width: 4),
        Semantics(
          button: true,
          enabled: enabled,
          label: '$kitta units, tap to edit',
          child: InkWell(
            onTap: enabled ? onEdit : null,
            borderRadius: BorderRadius.circular(10),
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                minWidth: 44,
                maxWidth: 76,
                minHeight: 44,
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 6,
                ),
                child: Center(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      '$kitta',
                      maxLines: 1,
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                        color: context.appInk,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(width: 4),
        _StepButton(
          icon: Icons.add_rounded,
          tooltip: 'Increase units',
          onTap: enabled ? onPlus : null,
        ),
      ],
    );

    return SurfaceCard(
      radius: 18,
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            button: hasMultipleIpos,
            enabled: canPickIpo,
            child: InkWell(
              onTap: canPickIpo ? onPickIpo : null,
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(18),
              ),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 14, 14),
                child: Row(
                  children: [
                    SymbolTile(text: issueSymbol(ipo.symbol, ipo.companyName)),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            ipo.companyName,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                              height: 1.25,
                              color: context.appInk,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '${_money(ipo.sharePrice)} per unit • ${closeStatus.text}',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12,
                              height: 1.3,
                              color: closeColor,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (hasMultipleIpos) ...[
                      const SizedBox(width: 8),
                      Icon(
                        Icons.keyboard_arrow_down_rounded,
                        size: 22,
                        color: enabled
                            ? context.appInkLight
                            : context.appInkLight.withValues(alpha: 0.45),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 16),
            child: FlatDivider(),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                LayoutBuilder(
                  builder: (context, constraints) {
                    final textScale =
                        MediaQuery.textScalerOf(context).scale(14) / 14;
                    final stacked =
                        constraints.maxWidth < 300 || textScale > 1.25;
                    if (stacked) {
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          labelBlock,
                          const SizedBox(height: 10),
                          Align(
                            alignment: Alignment.centerRight,
                            child: stepper,
                          ),
                        ],
                      );
                    }
                    return Row(
                      children: [
                        Expanded(child: labelBlock),
                        const SizedBox(width: 10),
                        stepper,
                      ],
                    );
                  },
                ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    for (var i = 0; i < quickChoices.length; i++) ...[
                      if (i > 0) const SizedBox(width: 8),
                      Expanded(
                        child: _QuickChoiceButton(
                          value: quickChoices[i],
                          selected: kitta == quickChoices[i],
                          enabled: enabled,
                          onTap: () => onSelectQuick(quickChoices[i]),
                        ),
                      ),
                    ],
                  ],
                ),
                if (overrideCount > 0) ...[
                  const SizedBox(height: 10),
                  Text(
                    overrideCount == 1
                        ? '1 account uses its own units'
                        : '$overrideCount accounts use their own units',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                      color: context.appAccent,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _QuickChoiceButton extends StatelessWidget {
  final int value;
  final bool selected;
  final bool enabled;
  final VoidCallback onTap;

  const _QuickChoiceButton({
    required this.value,
    required this.selected,
    required this.enabled,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final br = BorderRadius.circular(12);
    return Semantics(
      button: true,
      selected: selected,
      enabled: enabled,
      label: '$value units',
      child: Container(
        constraints: const BoxConstraints(minHeight: 44),
        decoration: BoxDecoration(
          color: selected ? context.appSurfaceAlt : context.appSurface,
          borderRadius: br,
          border: Border.all(
            color: selected ? context.appSelected : context.appBorder,
          ),
        ),
        child: Material(
          color: Colors.transparent,
          borderRadius: br,
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: enabled ? onTap : null,
            borderRadius: br,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 10),
              child: Center(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    '$value',
                    maxLines: 1,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                      color: selected
                          ? context.appAccent
                          : enabled
                          ? context.appInk
                          : context.appInkLight,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _StepButton extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;

  const _StepButton({
    required this.icon,
    required this.tooltip,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;
    final br = BorderRadius.circular(13);
    return Tooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        enabled: enabled,
        label: tooltip,
        excludeSemantics: true,
        child: Material(
          color: context.appSurfaceAlt,
          borderRadius: br,
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            borderRadius: br,
            child: SizedBox(
              width: 44,
              height: 44,
              child: Icon(
                icon,
                size: 20,
                color: enabled ? context.appAccent : context.appInkLight,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ── IPO picker sheet ─────────────────────────────────────────────────────────

class _IpoPickerSheet extends StatelessWidget {
  final List<Ipo> ipos;
  final String? selectedId;

  const _IpoPickerSheet({required this.ipos, required this.selectedId});

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final maxHeight = ((media.size.height - media.padding.top) * 0.85)
        .clamp(220.0, media.size.height)
        .toDouble();
    final now = DateTime.now();

    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: maxHeight),
      child: Container(
        decoration: BoxDecoration(
          color: context.appSurface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
        ),
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const BottomSheetHandle(),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                child: Text(
                  'Choose an IPO',
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w600,
                    color: context.appInk,
                  ),
                ),
              ),
              const FlatDivider(),
              Flexible(
                child: ListView.separated(
                  shrinkWrap: true,
                  padding: const EdgeInsets.only(bottom: 12),
                  itemCount: ipos.length,
                  separatorBuilder: (_, _) => const FlatDivider(indent: 20),
                  itemBuilder: (context, index) {
                    final ipo = ipos[index];
                    final selected = ipo.id == selectedId;
                    final open = ipo.isOpenAt(now);
                    final closeStatus = _ipoCloseStatus(ipo, now);
                    final typeLabel = issueTypeLabel(ipo.type);
                    final meta = [
                      if (typeLabel.isNotEmpty) typeLabel,
                      _money(ipo.sharePrice),
                      closeStatus.text,
                    ].join(' • ');
                    final metaColor = closeStatus.closed
                        ? context.appError
                        : closeStatus.urgent
                        ? context.appWarning
                        : context.appInkMuted;

                    return Semantics(
                      button: true,
                      selected: selected,
                      enabled: open,
                      child: InkWell(
                        onTap: open ? () => Navigator.pop(context, ipo) : null,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(minHeight: 60),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 20,
                              vertical: 12,
                            ),
                            child: Row(
                              children: [
                                SymbolTile(
                                  text: issueSymbol(
                                    ipo.symbol,
                                    ipo.companyName,
                                  ),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text(
                                        ipo.companyName,
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 14,
                                          fontWeight: FontWeight.w600,
                                          color: open
                                              ? context.appInk
                                              : context.appInkMuted,
                                        ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        meta,
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 12,
                                          height: 1.3,
                                          color: metaColor,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                if (selected) ...[
                                  const SizedBox(width: 10),
                                  Icon(
                                    Icons.check_rounded,
                                    size: 20,
                                    color: context.appAccent,
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ── Per-account units picker sheet ───────────────────────────────────────────

class _AccountUnitsPickerSheet extends StatelessWidget {
  final Ipo ipo;
  final List<Account> accounts;
  final int Function(Account) kittaFor;
  final bool Function(Account) hasOverride;

  const _AccountUnitsPickerSheet({
    required this.ipo,
    required this.accounts,
    required this.kittaFor,
    required this.hasOverride,
  });

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final maxHeight = ((media.size.height - media.padding.top) * 0.85)
        .clamp(220.0, media.size.height)
        .toDouble();

    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: maxHeight),
      child: Container(
        decoration: BoxDecoration(
          color: context.appSurface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
        ),
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const BottomSheetHandle(),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Set different units',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w600,
                        color: context.appInk,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      ipo.companyName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        color: context.appInkMuted,
                      ),
                    ),
                  ],
                ),
              ),
              const FlatDivider(),
              Flexible(
                child: ListView.separated(
                  shrinkWrap: true,
                  padding: const EdgeInsets.only(bottom: 12),
                  itemCount: accounts.length,
                  separatorBuilder: (_, _) => const FlatDivider(indent: 20),
                  itemBuilder: (context, index) {
                    final account = accounts[index];
                    final units = kittaFor(account);
                    final custom = hasOverride(account);

                    return InkWell(
                      onTap: () => Navigator.pop(context, account),
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(minHeight: 56),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 20,
                            vertical: 12,
                          ),
                          child: Row(
                            children: [
                              AppAvatar(name: account.name, size: 36),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                      account.name,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 14,
                                        fontWeight: FontWeight.w600,
                                        color: context.appInk,
                                      ),
                                    ),
                                    const SizedBox(height: 1),
                                    Text(
                                      account.maskedBoid,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: context.appInkMuted,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 10),
                              Text(
                                '$units units',
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                  color: custom
                                      ? context.appAccent
                                      : context.appInkMuted,
                                ),
                              ),
                              const SizedBox(width: 4),
                              Icon(
                                Icons.chevron_right_rounded,
                                size: 20,
                                color: context.appInkLight,
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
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
  final double? perAccountAmount;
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
    required this.perAccountAmount,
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
                  minimumSize: const Size.fromHeight(50),
                ),
                child: Text(pauseRequested ? 'Pausing…' : 'Pause'),
              ),
            ),
            const SizedBox(width: 10),
            TextButton(
              onPressed: cancelRequested ? null : onCancel,
              style: TextButton.styleFrom(
                foregroundColor: context.appError,
                minimumSize: const Size(44, 50),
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
                  minimumSize: const Size.fromHeight(50),
                  backgroundColor: context.appButton,
                  foregroundColor: context.appOnButton,
                ),
                child: const Text('Resume applying'),
              ),
            ),
            const SizedBox(width: 10),
            OutlinedButton(
              onPressed: cancelRequested ? null : onCancel,
              style: OutlinedButton.styleFrom(
                minimumSize: const Size(44, 50),
                padding: const EdgeInsets.symmetric(horizontal: 16),
              ),
              child: const Text('Stop'),
            ),
          ],
        ),
      );
    }

    final summaryColumn = selectedCount == 0
        ? Text(
            'No accounts selected',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: context.appInkMuted,
            ),
          )
        : Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                perAccountAmount != null
                    ? '$selectedCount ${selectedCount == 1 ? 'account' : 'accounts'} × ${_money(perAccountAmount!)}'
                    : '$selectedCount ${selectedCount == 1 ? 'account' : 'accounts'}, different units',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  color: context.appInkMuted,
                ),
              ),
              const SizedBox(height: 2),
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(
                  '${_money(totalInvestment)} required',
                  maxLines: 1,
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w600,
                    color: context.appInk,
                  ),
                ),
              ),
            ],
          );

    final reviewButton = ElevatedButton(
      onPressed: canApply ? onApply : null,
      style: ElevatedButton.styleFrom(
        minimumSize: const Size(104, 50),
        padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 14),
        backgroundColor: context.appButton,
        foregroundColor: context.appOnButton,
        disabledBackgroundColor: context.appSurfaceAlt,
        disabledForegroundColor: context.appInkLight,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      ),
      child: const Text('Review'),
    );

    if (hasResults) {
      return BottomActionBar(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            summaryColumn,
            const SizedBox(height: 10),
            Row(
              children: [
                OutlinedButton(
                  onPressed: onClear,
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(44, 50),
                    padding: const EdgeInsets.symmetric(horizontal: 18),
                  ),
                  child: const Text('Clear'),
                ),
                const SizedBox(width: 10),
                Expanded(child: reviewButton),
              ],
            ),
          ],
        ),
      );
    }

    return BottomActionBar(
      child: Row(
        children: [
          Expanded(child: summaryColumn),
          const SizedBox(width: 12),
          reviewButton,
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
  final List<_LowBalance> lowBalances;

  const _ConfirmSheet({
    required this.ipo,
    required this.accounts,
    required this.kittaFor,
    required this.lowBalances,
  });

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final maxHeight = ((media.size.height - media.padding.top) * 0.9)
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
                            fontWeight: FontWeight.w600,
                            color: context.appInk,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'Applications are submitted one account at a time with a short pause between accounts.',
                          style: TextStyle(
                            fontSize: 13,
                            height: 1.4,
                            color: context.appInkMuted,
                          ),
                        ),
                        const SizedBox(height: 16),
                        Container(
                          padding: const EdgeInsets.all(16),
                          decoration: BoxDecoration(
                            color: context.appSurfaceAlt,
                            borderRadius: BorderRadius.circular(18),
                            border: Border.all(color: context.appBorder),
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
                              fontSize: 12,
                              fontWeight: FontWeight.w500,
                              color: context.appAccent,
                            ),
                          ),
                        ],
                        if (lowBalances.isNotEmpty) ...[
                          const SizedBox(height: 12),
                          NoticeBanner(
                            icon: Icons.account_balance_wallet_outlined,
                            color: context.appWarning,
                            background: context.appWarningLight,
                            title: _lowBalanceTitle(lowBalances.length),
                            message:
                                '${_lowBalanceMessage(lowBalances)}\n'
                                'The bank may reject these applications.',
                          ),
                        ],
                        const SizedBox(height: 18),
                        Row(
                          children: [
                            Expanded(
                              child: OutlinedButton(
                                onPressed: () => Navigator.pop(context, false),
                                style: OutlinedButton.styleFrom(
                                  minimumSize: const Size.fromHeight(50),
                                ),
                                child: const Text('Cancel'),
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: ElevatedButton(
                                onPressed: () => Navigator.pop(context, true),
                                style: ElevatedButton.styleFrom(
                                  minimumSize: const Size.fromHeight(50),
                                  backgroundColor: context.appButton,
                                  foregroundColor: context.appOnButton,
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
        Expanded(
          flex: 2,
          child: Text(
            label,
            style: TextStyle(fontSize: 13, color: context.appInkMuted),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          flex: 3,
          child: Text(
            value,
            textAlign: TextAlign.right,
            style: TextStyle(
              fontSize: bold ? 14 : 13,
              fontWeight: bold ? FontWeight.w700 : FontWeight.w600,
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
                              fontWeight: FontWeight.w600,
                              color: context.appInk,
                            ),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          const SizedBox(height: 3),
                          Text(
                            widget.subtitle,
                            style: TextStyle(
                              fontSize: 13,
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
                                  tooltip: 'Decrease units',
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
                                    fontSize: 24,
                                    fontWeight: FontWeight.w700,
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
                                  tooltip: 'Increase units',
                                  onTap: () => _bump(1),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          Text(
                            _valid
                                ? '${_money(_value * widget.sharePrice)} at ${_money(widget.sharePrice)} per unit'
                                : 'Enter a valid number of units to continue.',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w500,
                              color: _valid
                                  ? context.appInkMuted
                                  : context.appError,
                            ),
                          ),
                          if (widget.resetLabel != null) ...[
                            const SizedBox(height: 4),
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
                                minimumSize: const Size(44, 44),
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
                                    minimumSize: const Size.fromHeight(50),
                                  ),
                                  child: const Text('Cancel'),
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: ElevatedButton(
                                  onPressed: _valid ? _save : null,
                                  style: ElevatedButton.styleFrom(
                                    minimumSize: const Size.fromHeight(50),
                                    backgroundColor: context.appButton,
                                    foregroundColor: context.appOnButton,
                                    disabledBackgroundColor:
                                        context.appSurfaceAlt,
                                    disabledForegroundColor:
                                        context.appInkLight,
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

import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';

import '../models/account.dart';
import '../models/ipo.dart';
import '../models/portfolio.dart';
import '../services/ipo_api_service.dart';
import '../services/iporesult_service.dart';
import '../services/storage_service.dart';
import '../theme/app_theme.dart';
import '../widgets/shared_widgets.dart';

final DateFormat _resultDateFmt = DateFormat('MMM d, yyyy');

/// Cross-tab navigation request sent from Dashboard into [BulkResultScreen].
class ResultTabRequest {
  final int tabIndex;
  final String? guestIssueId;
  final String? issueSymbol;
  final String? companyName;

  const ResultTabRequest({
    required this.tabIndex,
    this.guestIssueId,
    this.issueSymbol,
    this.companyName,
  });
}

class BulkResultScreen extends StatefulWidget {
  final StorageService storage;
  final ValueNotifier<ResultTabRequest?>? tabRequest;
  final IpoApiService? apiService;
  final Duration? tier1Delay;

  const BulkResultScreen({
    super.key,
    required this.storage,
    this.tabRequest,
    this.apiService,
    this.tier1Delay,
  });

  @override
  State<BulkResultScreen> createState() => _BulkResultScreenState();
}

class _BulkResultScreenState extends State<BulkResultScreen>
    with AutomaticKeepAliveClientMixin {
  int _tab = 0;
  final GlobalKey<_GuestCheckPanelState> _guestKey =
      GlobalKey<_GuestCheckPanelState>();

  IpoApiService get _api => widget.apiService ?? IpoApiService.instance;

  // ── Tier 1: saved MeroShare accounts (no CAPTCHA) ──────────────────────────
  List<Ipo> _resultIpos = [];
  Ipo? _selectedIpo;
  final Set<String> _selectedAccountIds = {};
  final Map<String, Map<String, String>> _formIdsByAccount = {};
  final Set<String> _loadedFormIdsAccounts = {};
  bool _preferAllAccounts = true;
  Set<String> _loadedEligibleIds = {};
  Map<String, IpoResult> _results = {};
  bool _loadingTier1 = true;
  bool _tier1InFlight = false;
  bool _tier1Loaded = false;
  bool _checking = false;
  bool _adding = false;
  String? _tier1Error;
  int _doneCount = 0;
  ResultTabRequest? _pendingTier1Request;
  String? _pendingGuestIssueId;
  late int _lastResetEpoch;
  late int _lastAccountsRevision;
  late int _lastTradesRevision;

  @override
  bool get wantKeepAlive => true;

  List<Account> get _accounts => widget.storage.getAccounts();

  /// Only verified, credentialed MeroShare accounts can use Tier 1.
  List<Account> get _eligibleAccounts => _accounts
      .where((a) => a.isVerified && a.hasCredentials && a.isActive)
      .toList();

  @override
  void initState() {
    super.initState();
    _lastResetEpoch = widget.storage.dataResetEpoch;
    _lastAccountsRevision = widget.storage.accountsRevision;
    _lastTradesRevision = widget.storage.tradesRevision;
    widget.storage.addListener(_onStorageChanged);
    widget.tabRequest?.addListener(_handleTabRequest);
    _reconcileSelection();
    final initialRequest = widget.tabRequest?.value;
    if (initialRequest != null) {
      widget.tabRequest!.value = null;
      _tab = initialRequest.tabIndex.clamp(0, 1);
      if (_tab == 1) {
        _pendingGuestIssueId = initialRequest.guestIssueId;
      } else if (initialRequest.guestIssueId != null ||
          (initialRequest.issueSymbol?.isNotEmpty ?? false) ||
          (initialRequest.companyName?.isNotEmpty ?? false)) {
        _pendingTier1Request = initialRequest;
      }
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _loadTier1();
    });
  }

  @override
  void dispose() {
    widget.storage.removeListener(_onStorageChanged);
    widget.tabRequest?.removeListener(_handleTabRequest);
    super.dispose();
  }

  void _handleTabRequest() {
    final request = widget.tabRequest?.value;
    if (request == null) return;
    widget.tabRequest!.value = null;
    if (!mounted) return;
    final targetTab = request.tabIndex.clamp(0, 1);
    if (targetTab == 1) {
      setState(() {
        _pendingTier1Request = null;
        _pendingGuestIssueId = request.guestIssueId;
        _tab = 1;
      });
      return;
    }

    final hasTargetIssue = (request.guestIssueId?.isNotEmpty ?? false) ||
        (request.issueSymbol?.isNotEmpty ?? false) ||
        (request.companyName?.isNotEmpty ?? false);
    if (hasTargetIssue) {
      if (_tier1Loaded && !_loadingTier1) {
        _applyTier1Request(request);
      } else {
        setState(() {
          _pendingTier1Request = request;
          _tab = 0;
        });
        _onTabChanged(0);
      }
    } else {
      _onTabChanged(0);
    }
  }

  Ipo? _matchResultIpo(ResultTabRequest request) {
    final id = request.guestIssueId?.trim() ?? '';
    final sym = request.issueSymbol?.trim().toLowerCase() ?? '';
    final name = request.companyName?.trim().toLowerCase() ?? '';
    if (id.isNotEmpty) {
      for (final ipo in _resultIpos) {
        if (ipo.id == id) return ipo;
      }
    }
    if (sym.isNotEmpty) {
      for (final ipo in _resultIpos) {
        if (ipo.symbol.trim().toLowerCase() == sym) return ipo;
      }
    }
    if (name.isNotEmpty) {
      for (final ipo in _resultIpos) {
        if (ipo.companyName.trim().toLowerCase() == name) return ipo;
      }
    }
    return null;
  }

  void _applyTier1Request(ResultTabRequest request) {
    final match = _matchResultIpo(request);
    if (match != null) {
      setState(() {
        _pendingTier1Request = null;
        _pendingGuestIssueId = null;
        _tab = 0;
        _selectedIpo = match;
        _results.clear();
        _doneCount = 0;
      });
    } else if ((request.guestIssueId?.isNotEmpty ?? false)) {
      setState(() {
        _pendingTier1Request = null;
        _pendingGuestIssueId = request.guestIssueId;
        _tab = 1;
      });
    } else {
      setState(() {
        _pendingTier1Request = null;
        _tab = 0;
      });
    }
  }

  void _onStorageChanged() {
    if (!mounted) return;
    final resetEpoch = widget.storage.dataResetEpoch;
    if (resetEpoch != _lastResetEpoch) {
      _lastResetEpoch = resetEpoch;
      _lastAccountsRevision = widget.storage.accountsRevision;
      _lastTradesRevision = widget.storage.tradesRevision;
      setState(() {
        _resultIpos = [];
        _selectedIpo = null;
        _selectedAccountIds.clear();
        _formIdsByAccount.clear();
        _loadedFormIdsAccounts.clear();
        _loadedEligibleIds = {};
        _results = {};
        _tier1Error = null;
        _tier1Loaded = false;
        _loadingTier1 = false;
        _doneCount = 0;
        _checking = false;
        _adding = false;
        _pendingTier1Request = null;
        _pendingGuestIssueId = null;
      });
      return;
    }

    final accountsRev = widget.storage.accountsRevision;
    if (accountsRev != _lastAccountsRevision) {
      _lastAccountsRevision = accountsRev;
      _reconcileSelection();
      final eligibleIds = _eligibleAccounts.map((a) => a.id).toSet();
      final changed = eligibleIds.length != _loadedEligibleIds.length ||
          !eligibleIds.containsAll(_loadedEligibleIds);
      if (!_tier1InFlight && !_checking && changed) {
        if (eligibleIds.isEmpty) {
          setState(() {
            _resultIpos = [];
            _selectedIpo = null;
            _formIdsByAccount.clear();
            _loadedFormIdsAccounts.clear();
            _loadedEligibleIds = {};
            _results = {};
            _tier1Error = null;
            _tier1Loaded = true;
            _loadingTier1 = false;
            _doneCount = 0;
          });
        } else {
          _loadTier1();
        }
        return;
      }
      setState(() {});
      return;
    }

    final tradesRev = widget.storage.tradesRevision;
    if (tradesRev != _lastTradesRevision) {
      _lastTradesRevision = tradesRev;
      setState(() {});
    }
  }

  void _reconcileSelection() {
    final ids = _eligibleAccounts.map((a) => a.id).toSet();
    if (_preferAllAccounts) {
      _selectedAccountIds
        ..clear()
        ..addAll(ids);
    } else {
      _selectedAccountIds.retainAll(ids);
    }
  }

  // ── Tier 1 loading / checking ──────────────────────────────────────────────

  Future<void> _loadTier1() async {
    if (_tier1InFlight) return;
    _tier1InFlight = true;
    try {
      _reconcileSelection();
      final eligible = _eligibleAccounts;
      if (mounted) {
        setState(() {
          _loadingTier1 = true;
          _tier1Error = null;
          _results = {};
          _doneCount = 0;
          _resultIpos = [];
          _selectedIpo = null;
        });
      }
      if (eligible.isEmpty) {
        if (!mounted) return;
        setState(() {
          _loadingTier1 = false;
          _tier1Loaded = true;
          _loadedEligibleIds = {};
        });
        return;
      }

      final issueMap = <String, Ipo>{};
      final formIds = <String, Map<String, String>>{};
      final loadedAccounts = <String>{};
      final rng = Random();
      String? firstError;
      var successes = 0;
      for (var i = 0; i < eligible.length; i++) {
        final account = eligible[i];
        try {
          final records = await _api.fetchResultIssueRecords(account: account);
          successes++;
          loadedAccounts.add(account.id);
          final accountFormIds = formIds.putIfAbsent(
            account.id,
            () => <String, String>{},
          );
          for (final record in records) {
            final ipo = record.ipo;
            if (ipo.id.isEmpty) continue;
            issueMap.putIfAbsent(ipo.id, () => ipo);
            final formId = record.applicantFormId;
            if (formId != null && formId.isNotEmpty) {
              accountFormIds[ipo.id] = formId;
            }
          }
        } catch (e) {
          firstError ??= e is IpoApiException || e is WafChallengeException
              ? e.toString()
              : 'Could not load result issues right now.';
        }
        if (i < eligible.length - 1) {
          final delay = widget.tier1Delay ??
              Duration(milliseconds: 250 + rng.nextInt(151));
          if (delay > Duration.zero) {
            await Future<void>.delayed(delay);
            if (!mounted) return;
          }
        }
      }

      final ipos = issueMap.values.toList()
        ..sort((a, b) {
          final byDate = b.closeDate.compareTo(a.closeDate);
          if (byDate != 0) return byDate;
          return a.companyName.compareTo(b.companyName);
        });
      if (!mounted) return;
      setState(() {
        _loadingTier1 = false;
        _tier1Loaded = true;
        _loadedEligibleIds = eligible.map((a) => a.id).toSet();
        _formIdsByAccount
          ..clear()
          ..addAll(formIds);
        _loadedFormIdsAccounts
          ..clear()
          ..addAll(loadedAccounts);
        _resultIpos = ipos;
        _selectedIpo = ipos.isNotEmpty ? ipos.first : null;
        _tier1Error = successes == 0 && ipos.isEmpty
            ? (firstError ?? 'Could not load result issues right now.')
            : firstError;
      });
      final pending = _pendingTier1Request;
      if (pending != null) {
        _applyTier1Request(pending);
      }
    } finally {
      _tier1InFlight = false;
    }
  }

  void _toggleAccount(String id) {
    HapticFeedback.selectionClick();
    setState(() {
      _results.clear();
      _doneCount = 0;
      if (_selectedAccountIds.contains(id)) {
        _selectedAccountIds.remove(id);
      } else {
        _selectedAccountIds.add(id);
      }
      final eligible = _eligibleAccounts;
      _preferAllAccounts = _selectedAccountIds.isNotEmpty &&
          eligible.every((a) => _selectedAccountIds.contains(a.id));
    });
  }

  void _toggleAll() {
    HapticFeedback.selectionClick();
    final eligible = _eligibleAccounts;
    setState(() {
      _results.clear();
      _doneCount = 0;
      if (eligible.isNotEmpty &&
          eligible.every((a) => _selectedAccountIds.contains(a.id))) {
        _selectedAccountIds.clear();
        _preferAllAccounts = false;
      } else {
        _selectedAccountIds
          ..clear()
          ..addAll(eligible.map((a) => a.id));
        _preferAllAccounts = true;
      }
    });
  }

  Future<void> _checkResults() async {
    final ipo = _selectedIpo;
    if (ipo == null || _checking) return;
    final accounts = _eligibleAccounts
        .where((a) => _selectedAccountIds.contains(a.id))
        .toList();
    if (accounts.isEmpty) return;

    HapticFeedback.mediumImpact();
    setState(() {
      _checking = true;
      _results = {};
      _doneCount = 0;
    });

    final rng = Random();
    for (var i = 0; i < accounts.length; i++) {
      final account = accounts[i];
      final cachedFormId = _formIdsByAccount[account.id]?[ipo.id];
      final IpoResult result;
      var skippedNetwork = false;
      if (cachedFormId == null && _loadedFormIdsAccounts.contains(account.id)) {
        skippedNetwork = true;
        result = IpoResult(
          accountId: account.id,
          ipoId: ipo.id,
          isAllotted: false,
          status: 'not_applied',
        );
      } else {
        result = await _api.checkResult(
          account: account,
          ipo: ipo,
          applicantFormId: cachedFormId,
        );
      }
      if (!mounted) return;
      setState(() {
        _results[account.id] = result;
        _doneCount++;
      });
      if (!skippedNetwork && i < accounts.length - 1) {
        final delay = widget.tier1Delay ??
            Duration(milliseconds: 600 + rng.nextInt(300));
        if (delay > Duration.zero) {
          await Future<void>.delayed(delay);
          if (!mounted) return;
        }
      }
    }
    if (!mounted) return;
    final anyAllotted = _results.values.any((r) => r.isAllotted);
    setState(() => _checking = false);
    if (anyAllotted) {
      HapticFeedback.heavyImpact();
    } else {
      HapticFeedback.lightImpact();
    }
    if (_results.isNotEmpty) _showResultPopup();
  }

  int get _allottedCount =>
      _results.values.where((r) => r.isAllotted).length;
  int get _notAllottedCount =>
      _results.values.where((r) => r.status == 'not_allotted').length;
  int get _notAppliedCount =>
      _results.values.where((r) => r.notApplied).length;
  int get _errorCount => _results.values.where((r) => r.hasError).length;
  int get _totalShares => _results.values.fold(
    0,
    (sum, r) => sum + (r.isAllotted ? (r.allottedShares ?? 0) : 0),
  );

  int get _pendingPortfolioCount {
    final ipo = _selectedIpo;
    if (ipo == null) return 0;
    final existingKeys = widget.storage
        .getTrades()
        .map((t) => '${t.accountId}|${t.ipoId}')
        .toSet();
    var count = 0;
    for (final result in _results.values) {
      if (!result.isAllotted) continue;
      if ((result.allottedShares ?? 0) <= 0) continue;
      if (existingKeys.contains('${result.accountId}|${ipo.id}')) continue;
      count++;
    }
    return count;
  }

  Future<void> _addAllottedToPortfolio() async {
    final ipo = _selectedIpo;
    if (ipo == null || _adding) return;
    final existingKeys = widget.storage
        .getTrades()
        .map((t) => '${t.accountId}|${t.ipoId}')
        .toSet();
    final allottedResults = _results.values
        .where((r) => r.isAllotted)
        .toList();
    if (allottedResults.isEmpty) return;

    HapticFeedback.selectionClick();
    setState(() => _adding = true);
    var added = 0;
    var skipped = 0;
    for (final result in allottedResults) {
      final shares = result.allottedShares ?? 0;
      if (shares <= 0) {
        skipped++;
        continue;
      }
      final account = widget.storage.getAccount(result.accountId);
      if (account == null) {
        skipped++;
        continue;
      }
      final key = '${account.id}|${ipo.id}';
      if (existingKeys.contains(key)) {
        skipped++;
        continue;
      }
      final trade = AllotedTrade(
        id: const Uuid().v4(),
        accountId: account.id,
        accountName: account.name,
        ipoId: ipo.id,
        companyName: ipo.companyName,
        symbol: ipo.symbol,
        ipoType: ipo.type,
        sharesAllotted: shares,
        issuePrice: ipo.sharePrice,
        allotedDate: DateTime.now(),
      );
      await widget.storage.saveTrade(trade);
      existingKeys.add(key);
      added++;
    }
    if (!mounted) return;
    setState(() => _adding = false);
    if (added > 0) HapticFeedback.mediumImpact();
    final message = added == 0
        ? (skipped > 0
              ? 'No new trades added — allotted entries are already in Portfolio.'
              : 'No allotted trades to add.')
        : 'Added $added allotted trade${added == 1 ? '' : 's'} to Portfolio'
              '${skipped > 0 ? ' · $skipped skipped' : ''}.';
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  void _showResultPopup() {
    final ipo = _selectedIpo;
    if (ipo == null) return;
    final accounts = _eligibleAccounts
        .where((a) => _results.containsKey(a.id))
        .toList();
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => _ResultPopup(
        ipo: ipo,
        results: Map<String, IpoResult>.of(_results),
        accounts: accounts,
        allotted: _allottedCount,
        notAllotted: _notAllottedCount,
        notApplied: _notAppliedCount,
        errors: _errorCount,
        totalShares: _totalShares,
        pendingPortfolioCount: _pendingPortfolioCount,
        adding: _adding,
        onAddToPortfolio: () {
          Navigator.of(ctx).pop();
          _addAllottedToPortfolio();
        },
      ),
    );
  }

  void _onTabChanged(int index) {
    if (index == _tab) return;
    HapticFeedback.selectionClick();
    setState(() {
      _tab = index;
      if (index == 0) _reconcileSelection();
    });
    if (index == 0) {
      final eligibleIds = _eligibleAccounts.map((a) => a.id).toSet();
      final changed = eligibleIds.length != _loadedEligibleIds.length ||
          !eligibleIds.containsAll(_loadedEligibleIds);
      if (!_loadingTier1 &&
          !_checking &&
          eligibleIds.isNotEmpty &&
          (!_tier1Loaded || changed)) {
        _loadTier1();
      }
    }
  }

  void _onRefreshPressed() {
    if (_tab == 0) {
      if (!_loadingTier1 && !_checking) _loadTier1();
    } else {
      _guestKey.currentState?.refresh();
    }
  }

  // ── Build ──────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final canRefresh = _tab == 0
        ? !_loadingTier1 && !_checking
        : true;
    return Scaffold(
      backgroundColor: context.appBg,
      appBar: AppBar(
        title: const Text('Check Results'),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            icon: const Icon(Icons.refresh_rounded, size: 20),
            onPressed: canRefresh ? _onRefreshPressed : null,
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
            child: SegmentedTabs(
              labels: const ['Saved Accounts', 'BOID Guest'],
              selectedIndex: _tab,
              onChanged: _onTabChanged,
            ),
          ),
          Expanded(
            child: _tab == 0
                ? _buildTier1(context)
                : _GuestCheckPanel(
                    key: _guestKey,
                    pendingIssueId: _pendingGuestIssueId,
                    onPendingIssueConsumed: () {
                      if (mounted) {
                        setState(() => _pendingGuestIssueId = null);
                      }
                    },
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildTier1(BuildContext context) {
    final eligible = _eligibleAccounts;
    if (_loadingTier1) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const AppSpinner(size: 28),
            const SizedBox(height: 12),
            Text(
              'Loading result issues...',
              style: TextStyle(fontSize: 13, color: context.appInkMuted),
            ),
          ],
        ),
      );
    }
    if (eligible.isEmpty) {
      return EmptyState(
        icon: Icons.verified_user_outlined,
        title: 'No verified accounts',
        subtitle:
            'Add and verify a MeroShare account in the Accounts tab to check '
            'results without a CAPTCHA.',
        action: OutlinedButton.icon(
          onPressed: () => _onTabChanged(1),
          icon: const Icon(Icons.badge_outlined, size: 18),
          label: const Text('Use BOID Guest Check'),
        ),
      );
    }
    if (_tier1Error != null && _resultIpos.isEmpty) {
      return EmptyState(
        icon: Icons.wifi_off_rounded,
        title: 'Could not load results',
        subtitle: _tier1Error,
        action: ElevatedButton(
          onPressed: _loadTier1,
          child: const Text('Retry'),
        ),
      );
    }
    if (_resultIpos.isEmpty) {
      return EmptyState(
        icon: Icons.hourglass_empty_rounded,
        title: 'No published results yet',
        subtitle:
            'Result issues for your applied MeroShare accounts will appear '
            'here once published.',
        action: OutlinedButton.icon(
          onPressed: _loadTier1,
          icon: const Icon(Icons.refresh_rounded, size: 18),
          label: const Text('Refresh'),
        ),
      );
    }

    final allSelected = eligible.isNotEmpty &&
        eligible.every((a) => _selectedAccountIds.contains(a.id));
    final selectedCount = eligible
        .where((a) => _selectedAccountIds.contains(a.id))
        .length;
    final canCheck = selectedCount > 0 && _selectedIpo != null && !_checking;

    return Column(
      children: [
        if (_checking)
          _ProgressBar(done: _doneCount, total: selectedCount),
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 2, 16, 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (_tier1Error != null) ...[
                  NoticeBanner(
                    icon: Icons.cloud_off_rounded,
                    color: context.appWarning,
                    background: context.appWarningLight,
                    title: 'Some accounts could not be loaded',
                    message: _tier1Error!,
                    action: TextButton(
                      onPressed: _checking || _loadingTier1
                          ? null
                          : _loadTier1,
                      child: const Text('Retry'),
                    ),
                  ),
                  const SizedBox(height: 14),
                ],
                if (eligible.length < _accounts.length) ...[
                  const NoticeBanner(
                    icon: Icons.verified_user_outlined,
                    message:
                        'Only verified, credentialed MeroShare accounts are '
                        'included. Add or verify the rest in the Accounts tab.',
                  ),
                  const SizedBox(height: 14),
                ],
                const SectionHeader(title: 'Result Issue'),
                const SizedBox(height: 10),
                ..._resultIpos.asMap().entries.map(
                  (entry) => Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: _IpoResultSelector(
                      ipo: entry.value,
                      selected: _selectedIpo?.id == entry.value.id,
                      isLatest: entry.key == 0,
                      onTap: _checking
                          ? null
                          : () {
                              HapticFeedback.selectionClick();
                              setState(() {
                                _selectedIpo = entry.value;
                                _results.clear();
                                _doneCount = 0;
                              });
                            },
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                SectionHeader(
                  title: 'Saved Accounts',
                  trailing: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: _checking ? null : _toggleAll,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 2,
                        vertical: 2,
                      ),
                      child: Text(
                        allSelected ? 'Deselect All' : 'Select All',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: _checking
                              ? context.appInkLight
                              : context.appAccent,
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                _ResultTable(
                  accounts: eligible,
                  selected: _selectedAccountIds,
                  results: _results,
                  checking: _checking,
                  onToggle: _checking ? null : _toggleAccount,
                ),
                if (_results.isNotEmpty) ...[
                  const SizedBox(height: 18),
                  _ResultSummaryCard(
                    allotted: _allottedCount,
                    notAllotted: _notAllottedCount,
                    notApplied: _notAppliedCount,
                    errors: _errorCount,
                    totalShares: _totalShares,
                    pendingPortfolioCount: _pendingPortfolioCount,
                    adding: _adding,
                    onAddToPortfolio: _addAllottedToPortfolio,
                  ),
                ],
              ],
            ),
          ),
        ),
        BottomActionBar(
          child: SizedBox(
            width: double.infinity,
            child: ElevatedButton(
              onPressed: canCheck ? _checkResults : null,
              style: ElevatedButton.styleFrom(
                minimumSize: const Size.fromHeight(48),
                disabledBackgroundColor: context.appSurfaceAlt,
                disabledForegroundColor: context.appInkLight,
              ),
              child: _checking
                  ? Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        AppSpinner(size: 16, color: context.appInkMuted),
                        const SizedBox(width: 10),
                        const Text('Checking...'),
                      ],
                    )
                  : Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          Icons.fact_check_outlined,
                          size: 18,
                          color: canCheck
                              ? Colors.white
                              : context.appInkLight,
                        ),
                        const SizedBox(width: 8),
                        Flexible(
                          child: Text(
                            selectedCount == 0
                                ? 'Select accounts'
                                : 'Check Results  ·  $selectedCount '
                                      'account${selectedCount == 1 ? '' : 's'}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
            ),
          ),
        ),
      ],
    );
  }
}

// ── Result table ─────────────────────────────────────────────────────────────

class _ResultTable extends StatelessWidget {
  final List<Account> accounts;
  final Set<String> selected;
  final Map<String, IpoResult> results;
  final bool checking;
  final void Function(String)? onToggle;

  const _ResultTable({
    required this.accounts,
    required this.selected,
    required this.results,
    required this.checking,
    required this.onToggle,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: context.appSurface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: context.appBorder),
      ),
      child: Column(
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: context.appSurfaceAlt,
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(13),
              ),
            ),
            child: Row(
              children: [
                const SizedBox(width: 28),
                Expanded(
                  flex: 3,
                  child: Text(
                    'APPLICANT',
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0.8,
                      color: context.appInkMuted,
                    ),
                  ),
                ),
                Expanded(
                  flex: 2,
                  child: Text(
                    'BOID',
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0.8,
                      color: context.appInkMuted,
                    ),
                  ),
                ),
                SizedBox(
                  width: 112,
                  child: Text(
                    'RESULT',
                    textAlign: TextAlign.right,
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0.8,
                      color: context.appInkMuted,
                    ),
                  ),
                ),
              ],
            ),
          ),
          ...accounts.asMap().entries.map((e) {
            final a = e.value;
            final isSelected = selected.contains(a.id);
            final result = results[a.id];
            final isChecking =
                checking &&
                !results.containsKey(a.id) &&
                selected.contains(a.id);
            return Column(
              children: [
                const FlatDivider(),
                _ResultRow(
                  account: a,
                  selected: isSelected,
                  result: result,
                  checking: isChecking,
                  onTap: onToggle != null ? () => onToggle!(a.id) : null,
                ),
              ],
            );
          }),
        ],
      ),
    );
  }
}

class _ResultRow extends StatelessWidget {
  final Account account;
  final bool selected;
  final IpoResult? result;
  final bool checking;
  final VoidCallback? onTap;

  const _ResultRow({
    required this.account,
    required this.selected,
    this.result,
    required this.checking,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final rowBg = result != null && result!.isAllotted
        ? context.appSuccess.withValues(alpha: 0.04)
        : Colors.transparent;

    Widget statusWidget;
    if (checking) {
      statusWidget = const AppSpinner(size: 14);
    } else if (result == null) {
      statusWidget = Text(
        '—',
        style: TextStyle(color: context.appInkLight, fontSize: 13),
      );
    } else {
      statusWidget = _ResultBadge(result: result!);
    }

    final errorMessage = result != null &&
            result!.hasError &&
            (result!.message?.trim().isNotEmpty ?? false)
        ? result!.message!.trim()
        : null;

    return Material(
      color: rowBg,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  AnimatedContainer(
                    duration: const Duration(milliseconds: 180),
                    width: 18,
                    height: 18,
                    decoration: BoxDecoration(
                      color: selected ? context.appAccent : Colors.transparent,
                      borderRadius: BorderRadius.circular(4),
                      border: Border.all(
                        color: selected
                            ? context.appAccent
                            : context.appBorder,
                        width: 1.5,
                      ),
                    ),
                    child: selected
                        ? const Icon(Icons.check, size: 11, color: Colors.white)
                        : null,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    flex: 3,
                    child: Text(
                      account.name,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: context.appInk,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  Expanded(
                    flex: 2,
                    child: Text(
                      account.maskedBoid,
                      style: TextStyle(
                        fontSize: 11,
                        color: context.appInkMuted,
                        fontFamily: 'monospace',
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  SizedBox(
                    width: 112,
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerRight,
                        child: statusWidget,
                      ),
                    ),
                  ),
                ],
              ),
              if (errorMessage != null)
                Padding(
                  padding: const EdgeInsets.only(left: 28, top: 6),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        Icons.error_outline_rounded,
                        size: 13,
                        color: context.appError,
                      ),
                      const SizedBox(width: 5),
                      Expanded(
                        child: Text(
                          errorMessage,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11,
                            height: 1.3,
                            color: context.appError,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ResultBadge extends StatelessWidget {
  final IpoResult result;
  const _ResultBadge({required this.result});

  @override
  Widget build(BuildContext context) {
    if (result.hasError) {
      return const StatusBadge(
        label: 'Error',
        type: StatusType.error,
        icon: Icons.error_outline_rounded,
      );
    }
    if (result.notApplied) {
      return const StatusBadge(
        label: 'Not applied',
        type: StatusType.neutral,
        icon: Icons.remove_circle_outline_rounded,
      );
    }
    if (result.isAllotted) {
      final shares = result.allottedShares ?? 0;
      return StatusBadge(
        label: shares > 0 ? '$shares shares' : 'Allotted',
        type: StatusType.success,
        icon: Icons.check_circle_rounded,
      );
    }
    return const StatusBadge(
      label: 'Not allotted',
      type: StatusType.neutral,
    );
  }
}

// ── Summary card ─────────────────────────────────────────────────────────────

class _ResultSummaryCard extends StatelessWidget {
  final int allotted;
  final int notAllotted;
  final int notApplied;
  final int errors;
  final int totalShares;
  final int pendingPortfolioCount;
  final bool adding;
  final VoidCallback onAddToPortfolio;

  const _ResultSummaryCard({
    required this.allotted,
    required this.notAllotted,
    required this.notApplied,
    required this.errors,
    required this.totalShares,
    required this.pendingPortfolioCount,
    required this.adding,
    required this.onAddToPortfolio,
  });

  @override
  Widget build(BuildContext context) {
    final canAdd = pendingPortfolioCount > 0 && !adding;
    return SurfaceCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.insights_rounded, size: 18, color: context.appAccent),
              const SizedBox(width: 8),
              Text(
                'Result Summary',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w800,
                  color: context.appInk,
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: _ResultStat(
                  label: 'Allotted',
                  value: '$allotted',
                  color: context.appSuccess,
                ),
              ),
              Expanded(
                child: _ResultStat(
                  label: 'Not allotted',
                  value: '$notAllotted',
                  color: context.appInkMuted,
                ),
              ),
              Expanded(
                child: _ResultStat(
                  label: 'Shares',
                  value: '$totalShares',
                  color: context.appAccent,
                ),
              ),
              Expanded(
                child: _ResultStat(
                  label: 'Errors',
                  value: '$errors',
                  color: errors > 0 ? context.appError : context.appInkMuted,
                ),
              ),
            ],
          ),
          if (notApplied > 0) ...[
            const SizedBox(height: 10),
            Text(
              '$notApplied account${notApplied == 1 ? '' : 's'} had no '
              'application for this issue.',
              style: TextStyle(fontSize: 12, color: context.appInkMuted),
            ),
          ],
          if (allotted > 0) ...[
            const SizedBox(height: 14),
            const FlatDivider(),
            const SizedBox(height: 14),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                onPressed: canAdd ? onAddToPortfolio : null,
                style: ElevatedButton.styleFrom(
                  minimumSize: const Size.fromHeight(48),
                  disabledBackgroundColor: context.appSurfaceAlt,
                  disabledForegroundColor: context.appInkMuted,
                ),
                icon: adding
                    ? AppSpinner(size: 16, color: context.appInkMuted)
                    : Icon(
                        pendingPortfolioCount > 0
                            ? Icons.playlist_add_check_rounded
                            : Icons.check_circle_outline_rounded,
                        size: 18,
                      ),
                label: Text(
                  pendingPortfolioCount > 0
                      ? 'Add $pendingPortfolioCount allotted to Portfolio'
                      : 'Allotted trades already in Portfolio',
                ),
              ),
            ),
            if (pendingPortfolioCount == 0) ...[
              const SizedBox(height: 6),
              Text(
                'Existing entries in Portfolio are kept as-is to avoid '
                'duplicates.',
                style: TextStyle(fontSize: 11.5, color: context.appInkMuted),
              ),
            ],
          ],
        ],
      ),
    );
  }
}

class _ResultStat extends StatelessWidget {
  final String label;
  final String value;
  final Color color;
  const _ResultStat({
    required this.label,
    required this.value,
    required this.color,
  });

  @override
  Widget build(BuildContext context) => Column(
    children: [
      Text(
        value,
        style: TextStyle(
          fontSize: 21,
          fontWeight: FontWeight.w800,
          color: color,
          height: 1,
        ),
      ),
      const SizedBox(height: 5),
      Text(
        label,
        textAlign: TextAlign.center,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(fontSize: 11, color: context.appInkMuted),
      ),
    ],
  );
}

// ── Result popup ─────────────────────────────────────────────────────────────

class _ResultPopup extends StatelessWidget {
  final Ipo ipo;
  final Map<String, IpoResult> results;
  final List<Account> accounts;
  final int allotted;
  final int notAllotted;
  final int notApplied;
  final int errors;
  final int totalShares;
  final int pendingPortfolioCount;
  final bool adding;
  final VoidCallback onAddToPortfolio;

  const _ResultPopup({
    required this.ipo,
    required this.results,
    required this.accounts,
    required this.allotted,
    required this.notAllotted,
    required this.notApplied,
    required this.errors,
    required this.totalShares,
    required this.pendingPortfolioCount,
    required this.adding,
    required this.onAddToPortfolio,
  });

  @override
  Widget build(BuildContext context) {
    final hasAllotted = allotted > 0;
    final allErrors = results.isNotEmpty && errors == results.length;
    final allNotApplied =
        results.isNotEmpty && notApplied == results.length;
    final bottom = MediaQuery.of(context).padding.bottom;
    final headerBg = hasAllotted
        ? context.appSuccessLight
        : allErrors
            ? context.appErrorLight
            : context.appSurfaceAlt;
    final headerFg = hasAllotted
        ? context.appSuccess
        : allErrors
            ? context.appError
            : context.appInk;
    final title = hasAllotted
        ? 'Congratulations!'
        : allErrors
            ? 'Could not check results'
            : allNotApplied
                ? 'No applications found'
                : 'No allotment this time';

    final statWidgets = <Widget>[
      _ResultStat(
        label: 'Allotted',
        value: '$allotted',
        color: context.appSuccess,
      ),
      _ResultStat(
        label: 'Not allotted',
        value: '$notAllotted',
        color: context.appInkMuted,
      ),
      if (notApplied > 0)
        _ResultStat(
          label: 'Not applied',
          value: '$notApplied',
          color: context.appWarning,
        ),
      if (totalShares > 0)
        _ResultStat(
          label: 'Shares',
          value: '$totalShares',
          color: context.appAccent,
        ),
      if (errors > 0)
        _ResultStat(
          label: 'Errors',
          value: '$errors',
          color: context.appError,
        ),
    ];

    final rows = <Widget>[];
    for (final account in accounts) {
      final result = results[account.id];
      if (result == null) continue;
      if (rows.isNotEmpty) rows.add(const FlatDivider());
      final errorMessage = result.hasError &&
              (result.message?.trim().isNotEmpty ?? false)
          ? result.message!.trim()
          : null;
      rows.add(
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  AppAvatar(name: account.name, size: 32),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          account.name,
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: context.appInk,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        const SizedBox(height: 1),
                        Text(
                          account.maskedBoid,
                          style: TextStyle(
                            fontSize: 11,
                            color: context.appInkMuted,
                            fontFamily: 'monospace',
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  _ResultBadge(result: result),
                ],
              ),
              if (errorMessage != null)
                Padding(
                  padding: const EdgeInsets.only(left: 42, top: 6),
                  child: Text(
                    errorMessage,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11.5,
                      height: 1.3,
                      color: context.appError,
                    ),
                  ),
                ),
            ],
          ),
        ),
      );
    }

    return Container(
      margin: const EdgeInsets.only(top: 56),
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.9,
      ),
      decoration: BoxDecoration(
        color: context.appSurface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const BottomSheetHandle(),
          Flexible(
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 4, 20, 14),
                    child: Column(
                      children: [
                        if (hasAllotted)
                          const Text(
                            '🎉',
                            style: TextStyle(fontSize: 40),
                          )
                        else
                          Icon(
                            allErrors
                                ? Icons.cloud_off_rounded
                                : Icons.fact_check_outlined,
                            size: 38,
                            color: headerFg,
                          ),
                        const SizedBox(height: 8),
                        Text(
                          title,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.w800,
                            color: headerFg,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          ipo.companyName,
                          textAlign: TextAlign.center,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13,
                            height: 1.3,
                            color: headerFg,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 14,
                      ),
                      decoration: BoxDecoration(
                        color: headerBg,
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Row(
                        children: [
                          for (var i = 0; i < statWidgets.length; i++) ...[
                            if (i > 0)
                              Container(
                                width: 1,
                                height: 34,
                                color: context.appBorder,
                              ),
                            Expanded(child: statWidgets[i]),
                          ],
                        ],
                      ),
                    ),
                  ),
                  if (rows.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                        decoration: BoxDecoration(
                          color: context.appSurfaceAlt,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: context.appBorder),
                        ),
                        child: Column(children: rows),
                      ),
                    ),
                ],
              ),
            ),
          ),
          Container(
            padding: EdgeInsets.fromLTRB(16, 12, 16, 12 + bottom),
            decoration: BoxDecoration(
              color: context.appSurface,
              border: Border(
                top: BorderSide(color: context.appBorder, width: 0.7),
              ),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (hasAllotted) ...[
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton.icon(
                      onPressed: pendingPortfolioCount > 0 && !adding
                          ? onAddToPortfolio
                          : null,
                      style: ElevatedButton.styleFrom(
                        minimumSize: const Size.fromHeight(48),
                        disabledBackgroundColor: context.appSurfaceAlt,
                        disabledForegroundColor: context.appInkMuted,
                      ),
                      icon: adding
                          ? AppSpinner(size: 16, color: context.appInkMuted)
                          : Icon(
                              pendingPortfolioCount > 0
                                  ? Icons.playlist_add_check_rounded
                                  : Icons.check_circle_outline_rounded,
                              size: 18,
                            ),
                      label: Text(
                        pendingPortfolioCount > 0
                            ? 'Add $pendingPortfolioCount allotted to Portfolio'
                            : 'Already in Portfolio',
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                ],
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton(
                    onPressed: () => Navigator.of(context).pop(),
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size.fromHeight(46),
                    ),
                    child: const Text('Done'),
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

// ── Issue selector ───────────────────────────────────────────────────────────

class _IpoResultSelector extends StatelessWidget {
  final Ipo ipo;
  final bool selected;
  final bool isLatest;
  final VoidCallback? onTap;

  const _IpoResultSelector({
    required this.ipo,
    required this.selected,
    required this.isLatest,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final fmt = _resultDateFmt;
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: const EdgeInsets.all(13),
        decoration: BoxDecoration(
          color: selected ? context.appAccentLight : context.appSurface,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: selected ? context.appAccent : context.appBorder,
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
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          ipo.companyName,
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: selected
                                ? context.appAccent
                                : context.appInk,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (isLatest) ...[
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: context.appSuccess,
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: const Text(
                            'LATEST',
                            style: TextStyle(
                              fontSize: 9,
                              fontWeight: FontWeight.w800,
                              color: Colors.white,
                              letterSpacing: 0.5,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '${ipo.symbol} · Closed ${fmt.format(ipo.closeDate)}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      color: selected
                          ? context.appAccent
                          : context.appInkMuted,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            TagChip(
              label: ipo.type,
              color: selected ? context.appAccent : context.appInkMuted,
              bgColor: selected
                  ? context.appAccent.withValues(alpha: 0.15)
                  : context.appSurfaceAlt,
            ),
          ],
        ),
      ),
    );
  }
}

// ── Progress bar ─────────────────────────────────────────────────────────────

class _ProgressBar extends StatelessWidget {
  final int done;
  final int total;
  const _ProgressBar({required this.done, required this.total});

  @override
  Widget build(BuildContext context) {
    final pct = total == 0 ? 0.0 : done / total;
    return Column(
      children: [
        LinearProgressIndicator(
          value: pct,
          backgroundColor: context.appBorder,
          color: context.appAccent,
          minHeight: 2,
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Row(
            children: [
              const AppSpinner(size: 12),
              const SizedBox(width: 8),
              Text(
                'Checking $done of $total...',
                style: TextStyle(fontSize: 12, color: context.appInkMuted),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

// ── Tier 2: BOID Guest Check Panel ───────────────────────────────────────────

class _GuestCheckPanel extends StatefulWidget {
  final String? pendingIssueId;
  final VoidCallback? onPendingIssueConsumed;
  const _GuestCheckPanel({
    super.key,
    this.pendingIssueId,
    this.onPendingIssueConsumed,
  });

  @override
  State<_GuestCheckPanel> createState() => _GuestCheckPanelState();
}

class _GuestCheckPanelState extends State<_GuestCheckPanel> {
  bool _loading = true;
  bool _inFlight = false;
  String? _error;
  GuestResultSession? _session;
  bool _publishedOnly = true;
  String? _highlightedIssueId;
  String? _handledPendingIssueId;

  IpoResultService get _service => IpoResultService.instance;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _load();
    });
  }

  @override
  void didUpdateWidget(covariant _GuestCheckPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.pendingIssueId != null &&
        widget.pendingIssueId != oldWidget.pendingIssueId) {
      _handledPendingIssueId = null;
      _maybeOpenPendingIssue();
    }
  }

  void _maybeOpenPendingIssue() {
    final targetId = widget.pendingIssueId?.trim();
    final session = _session;
    if (targetId == null || targetId.isEmpty || session == null) return;
    if (_handledPendingIssueId == targetId) return;

    GuestIssue? match;
    for (final issue in session.issues) {
      if (issue.id == targetId) {
        match = issue;
        break;
      }
    }
    _handledPendingIssueId = targetId;
    widget.onPendingIssueConsumed?.call();
    if (match == null) return;
    final found = match;
    setState(() {
      _highlightedIssueId = found.id;
      if (!found.resultAvailable) _publishedOnly = false;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _openCheckSheet(found);
    });
  }

  Future<void> refresh() => _load();

  Future<void> _load({bool silent = false}) async {
    if (_inFlight) return;
    _inFlight = true;
    try {
      if (!silent && mounted) {
        setState(() {
          _loading = true;
          _error = null;
        });
      }
      final session = await _service.fetchGuestIssues();
      if (!mounted) return;
      setState(() {
        _session = session;
        _loading = false;
        _error = null;
      });
      _maybeOpenPendingIssue();
    } catch (e) {
      if (!mounted) return;
      if (silent && _session != null) return;
      final message = e is IpoApiException || e is WafChallengeException
          ? e.toString()
          : 'Could not load published issues. Check your connection and retry.';
      setState(() {
        _loading = false;
        _error = message;
      });
    } finally {
      _inFlight = false;
    }
  }

  Future<void> _openCheckSheet(GuestIssue issue) async {
    final session = _session;
    HapticFeedback.selectionClick();
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _GuestCheckSheet(
        issue: issue,
        service: _service,
        initialCaptchaIdentifier: session?.captchaIdentifier ?? '',
        initialCaptchaData: session?.captchaData,
      ),
    );
    if (mounted) await _load(silent: true);
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const AppSpinner(size: 28),
            const SizedBox(height: 12),
            Text(
              'Loading published issues...',
              style: TextStyle(fontSize: 13, color: context.appInkMuted),
            ),
          ],
        ),
      );
    }
    if (_error != null && _session == null) {
      return EmptyState(
        icon: Icons.wifi_off_rounded,
        title: 'Could not load issues',
        subtitle: _error,
        action: ElevatedButton(
          onPressed: refresh,
          child: const Text('Retry'),
        ),
      );
    }
    final all = _session?.issues ?? const <GuestIssue>[];
    if (all.isEmpty) {
      return EmptyState(
        icon: Icons.hourglass_empty_rounded,
        title: 'No issues published',
        subtitle:
            'Published IPO/FPO results from CDSC will appear here for '
            'manual BOID checks.',
        action: OutlinedButton.icon(
          onPressed: refresh,
          icon: const Icon(Icons.refresh_rounded, size: 18),
          label: const Text('Refresh'),
        ),
      );
    }

    final published = all.where((i) => i.resultAvailable).toList();
    final showAll = !_publishedOnly || published.isEmpty;
    final visible = (showAll ? all : published).toList()
      ..sort((a, b) {
        if (a.resultAvailable != b.resultAvailable) {
          return a.resultAvailable ? -1 : 1;
        }
        return a.name.compareTo(b.name);
      });
    final canToggle = published.isNotEmpty && published.length != all.length;

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 2, 16, 28),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const NoticeBanner(
            icon: Icons.verified_user_outlined,
            title: 'Manual BOID check',
            message:
                'Enter your BOID and type the CAPTCHA manually. No saved '
                'MeroShare credentials are used here, and no CAPTCHA solving '
                'is attempted.',
          ),
          if (_error != null) ...[
            const SizedBox(height: 12),
            NoticeBanner(
              icon: Icons.cloud_off_rounded,
              color: context.appWarning,
              background: context.appWarningLight,
              title: 'Refresh failed',
              message: _error!,
              action: TextButton(
                onPressed: refresh,
                child: const Text('Retry'),
              ),
            ),
          ],
          const SizedBox(height: 18),
          SectionHeader(
            title: 'Published Issues',
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (canToggle)
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () {
                      HapticFeedback.selectionClick();
                      setState(() => _publishedOnly = !_publishedOnly);
                    },
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 4,
                      ),
                      child: Text(
                        _publishedOnly
                            ? 'Show all (${all.length})'
                            : 'Published (${published.length})',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: context.appAccent,
                        ),
                      ),
                    ),
                  ),
                IconButton(
                  tooltip: 'Refresh issues',
                  visualDensity: VisualDensity.compact,
                  constraints: const BoxConstraints(
                    minWidth: 32,
                    minHeight: 32,
                  ),
                  padding: EdgeInsets.zero,
                  onPressed: refresh,
                  icon: Icon(
                    Icons.refresh_rounded,
                    size: 18,
                    color: context.appInkMuted,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          ...visible.map(
            (issue) => Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: _GuestIssueCard(
                issue: issue,
                highlighted: _highlightedIssueId == issue.id,
                onTap: () => _openCheckSheet(issue),
              ),
            ),
          ),
          const SizedBox(height: 6),
          Center(
            child: Text(
              'Tap an issue to open the manual CAPTCHA check sheet.',
              style: TextStyle(fontSize: 11, color: context.appInkMuted),
            ),
          ),
        ],
      ),
    );
  }
}

class _GuestIssueCard extends StatelessWidget {
  final GuestIssue issue;
  final bool highlighted;
  final VoidCallback onTap;
  const _GuestIssueCard({
    required this.issue,
    this.highlighted = false,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: highlighted
          ? BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: context.appAccent, width: 1.5),
            )
          : null,
      child: SurfaceCard(
      onTap: onTap,
      padding: const EdgeInsets.all(13),
      child: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: context.appAccentLight,
              borderRadius: BorderRadius.circular(11),
            ),
            child: Icon(
              Icons.receipt_long_rounded,
              size: 18,
              color: context.appAccent,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  issue.name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    height: 1.25,
                    color: context.appInk,
                  ),
                ),
                const SizedBox(height: 4),
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        issue.scrip.isNotEmpty
                            ? issue.scrip
                            : 'Issue ${issue.id}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          letterSpacing: 0.3,
                          fontFamily: 'monospace',
                          color: context.appInkMuted,
                        ),
                      ),
                    ),
                    if (issue.resultAvailable) ...[
                      const SizedBox(width: 8),
                      TagChip(
                        label: 'Published',
                        color: context.appSuccess,
                        bgColor: context.appSuccessLight,
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Icon(
            Icons.chevron_right_rounded,
            size: 20,
            color: context.appInkLight,
          ),
        ],
      ),
      ),
    );
  }
}

// ── Tier 2: Manual CAPTCHA check sheet ───────────────────────────────────────

class _GuestCheckSheet extends StatefulWidget {
  final GuestIssue issue;
  final IpoResultService service;
  final String initialCaptchaIdentifier;
  final String? initialCaptchaData;

  const _GuestCheckSheet({
    required this.issue,
    required this.service,
    required this.initialCaptchaIdentifier,
    required this.initialCaptchaData,
  });

  @override
  State<_GuestCheckSheet> createState() => _GuestCheckSheetState();
}

class _GuestCheckSheetState extends State<_GuestCheckSheet> {
  final TextEditingController _boidController = TextEditingController();
  final TextEditingController _captchaController = TextEditingController();

  late String _captchaIdentifier;
  String? _captchaData;
  bool _reloadingCaptcha = false;
  bool _submitting = false;
  String? _formError;
  String? _reloadError;
  String? _submitError;
  GuestResult? _result;

  @override
  void initState() {
    super.initState();
    _captchaIdentifier = widget.initialCaptchaIdentifier;
    _captchaData = widget.initialCaptchaData;
    if (_captchaData == null || _captchaData!.trim().isEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _reloadCaptcha();
      });
    }
  }

  @override
  void dispose() {
    _boidController.dispose();
    _captchaController.dispose();
    super.dispose();
  }

  Future<void> _reloadCaptcha({bool silent = false}) async {
    if (_reloadingCaptcha) return;
    setState(() {
      _reloadingCaptcha = true;
      if (!silent) _reloadError = null;
    });
    try {
      final fresh = await widget.service.reloadCaptcha(
        captchaIdentifier: _captchaIdentifier,
      );
      if (!mounted) return;
      setState(() {
        _reloadingCaptcha = false;
        _reloadError = null;
        if (fresh.captchaIdentifier.isNotEmpty) {
          _captchaIdentifier = fresh.captchaIdentifier;
        }
        if (fresh.captchaData != null &&
            fresh.captchaData!.trim().isNotEmpty) {
          _captchaData = fresh.captchaData;
        }
        _captchaController.clear();
      });
    } catch (e) {
      if (!mounted) return;
      final message = e is IpoApiException || e is WafChallengeException
          ? e.toString()
          : 'Could not load a fresh CAPTCHA. Please retry.';
      setState(() {
        _reloadingCaptcha = false;
        if (!silent) _reloadError = message;
      });
    }
  }

  Future<void> _submit() async {
    if (_submitting) return;
    final boid = _boidController.text.replaceAll(RegExp(r'\s+'), '').trim();
    final captcha = _captchaController.text.trim();
    String? validation;
    if (boid.isEmpty) {
      validation = 'Enter your BOID.';
    } else if (!RegExp(r'^\d{8,24}$').hasMatch(boid)) {
      validation = 'BOID must be 8 to 24 digits.';
    } else if (captcha.isEmpty) {
      validation = 'Enter the CAPTCHA shown in the image.';
    }
    if (validation != null) {
      setState(() {
        _formError = validation;
        _submitError = null;
      });
      return;
    }

    FocusScope.of(context).unfocus();
    HapticFeedback.selectionClick();
    setState(() {
      _submitting = true;
      _formError = null;
      _submitError = null;
      _result = null;
    });

    try {
      final result = await widget.service.checkGuestResult(
        companyShareId: widget.issue.id,
        boid: boid,
        userCaptcha: captcha,
        captchaIdentifier: _captchaIdentifier,
      );
      if (!mounted) return;
      setState(() {
        _result = result;
        _submitting = false;
      });
      if (result.isAllotted == true) {
        HapticFeedback.heavyImpact();
      } else {
        HapticFeedback.lightImpact();
      }
      final message =
          (result.message ?? result.rawMessage ?? '').toLowerCase();
      if (result.isAllotted == null && message.contains('captcha')) {
        await _reloadCaptcha(silent: true);
      }
    } catch (e) {
      if (!mounted) return;
      final message = e is IpoApiException || e is WafChallengeException
          ? e.toString()
          : 'Could not check result right now. Please retry.';
      setState(() {
        _submitting = false;
        _submitError = message;
      });
      HapticFeedback.lightImpact();
    }
  }

  @override
  Widget build(BuildContext context) {
    final mutedStyle = TextStyle(
      fontSize: 12,
      fontWeight: FontWeight.w700,
      color: context.appInkMuted,
      letterSpacing: 0.2,
    );

    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: Container(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.92,
        ),
        decoration: BoxDecoration(
          color: context.appSurface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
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
                        'BOID Guest Result Check',
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w800,
                          color: context.appInk,
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: 'Close',
                      onPressed: _submitting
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
                const SizedBox(height: 4),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: context.appSurfaceAlt,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: context.appBorder),
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 36,
                        height: 36,
                        decoration: BoxDecoration(
                          color: context.appAccentLight,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Icon(
                          Icons.receipt_long_rounded,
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
                              widget.issue.name,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                                height: 1.25,
                                color: context.appInk,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              widget.issue.scrip.isEmpty
                                  ? 'Issue ${widget.issue.id}'
                                  : '${widget.issue.scrip} · ID ${widget.issue.id}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11.5,
                                color: context.appInkMuted,
                                fontFamily: 'monospace',
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                Text('BOID', style: mutedStyle),
                const SizedBox(height: 6),
                TextField(
                  controller: _boidController,
                  enabled: !_submitting,
                  keyboardType: TextInputType.number,
                  textInputAction: TextInputAction.next,
                  maxLength: 24,
                  inputFormatters: [
                    FilteringTextInputFormatter.digitsOnly,
                    LengthLimitingTextInputFormatter(24),
                  ],
                  decoration: const InputDecoration(
                    hintText: 'Enter BOID',
                    helperText:
                        'Enter BOID as printed on your MeroShare / DEMAT',
                    counterText: '',
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Text('CAPTCHA', style: mutedStyle),
                    const Spacer(),
                    TextButton.icon(
                      onPressed: _submitting || _reloadingCaptcha
                          ? null
                          : _reloadCaptcha,
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                      ),
                      icon: const Icon(Icons.refresh_rounded, size: 15),
                      label: const Text('Reload'),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: _buildCaptchaPreview(context)),
                    const SizedBox(width: 8),
                    Container(
                      width: 48,
                      height: 76,
                      decoration: BoxDecoration(
                        color: context.appSurfaceAlt,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: context.appBorder),
                      ),
                      child: IconButton(
                        tooltip: 'Reload CAPTCHA',
                        onPressed: _submitting || _reloadingCaptcha
                            ? null
                            : _reloadCaptcha,
                        icon: _reloadingCaptcha
                            ? const AppSpinner(size: 18)
                            : Icon(
                                Icons.refresh_rounded,
                                size: 20,
                                color: context.appAccent,
                              ),
                      ),
                    ),
                  ],
                ),
                if (_reloadError != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    _reloadError!,
                    style: TextStyle(
                      fontSize: 12,
                      color: context.appError,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
                const SizedBox(height: 12),
                TextField(
                  controller: _captchaController,
                  enabled: !_submitting,
                  textInputAction: TextInputAction.done,
                  maxLength: 20,
                  onSubmitted: (_) => _submit(),
                  decoration: const InputDecoration(
                    hintText: 'Type the CAPTCHA shown above',
                    counterText: '',
                  ),
                ),
                if (_formError != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    _formError!,
                    style: TextStyle(
                      fontSize: 12,
                      color: context.appError,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
                if (_submitError != null) ...[
                  const SizedBox(height: 14),
                  NoticeBanner(
                    icon: Icons.error_outline_rounded,
                    color: context.appError,
                    background: context.appErrorLight,
                    title: 'Check failed',
                    message: _submitError!,
                  ),
                ],
                if (_result != null) ...[
                  const SizedBox(height: 14),
                  _GuestResultCard(result: _result!),
                ],
                const SizedBox(height: 18),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton(
                    onPressed: _submitting || _reloadingCaptcha
                        ? null
                        : _submit,
                    style: ElevatedButton.styleFrom(
                      minimumSize: const Size.fromHeight(50),
                      disabledBackgroundColor: context.appSurfaceAlt,
                      disabledForegroundColor: context.appInkMuted,
                    ),
                    child: _submitting
                        ? Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              AppSpinner(
                                size: 16,
                                color: context.appInkMuted,
                              ),
                              const SizedBox(width: 10),
                              const Text('Checking...'),
                            ],
                          )
                        : const Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(Icons.fact_check_outlined, size: 18),
                              SizedBox(width: 8),
                              Text('Check Result'),
                            ],
                          ),
                  ),
                ),
                const SizedBox(height: 8),
                Center(
                  child: Text(
                    'Your BOID and CAPTCHA are sent only to CDSC\'s public '
                    'result portal.',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 11,
                      color: context.appInkMuted,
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

  Widget _buildCaptchaPreview(BuildContext context) {
    final bytes = decodeCaptchaImage(_captchaData);
    Widget child;
    if (bytes != null) {
      child = Image.memory(
        bytes,
        key: ValueKey(_captchaData),
        fit: BoxFit.contain,
        gaplessPlayback: true,
        errorBuilder: (_, _, _) => _captchaFallback(
          'Could not display CAPTCHA',
        ),
      );
    } else if (_reloadingCaptcha) {
      child = const Center(child: AppSpinner(size: 20));
    } else {
      child = _captchaFallback(
        _captchaData != null && _captchaData!.trim().isNotEmpty
            ? 'CAPTCHA image unavailable'
            : 'Tap reload to load a CAPTCHA',
      );
    }
    return Container(
      height: 76,
      width: double.infinity,
      padding: const EdgeInsets.all(8),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: context.appBorder),
      ),
      child: child,
    );
  }

  Widget _captchaFallback(String message) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        const Icon(
          Icons.image_not_supported_outlined,
          size: 18,
          color: Color(0xFF77746C),
        ),
        const SizedBox(height: 4),
        Text(
          message,
          textAlign: TextAlign.center,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            fontSize: 10.5,
            fontWeight: FontWeight.w600,
            color: Color(0xFF77746C),
          ),
        ),
      ],
    );
  }
}

class _GuestResultCard extends StatelessWidget {
  final GuestResult result;
  const _GuestResultCard({required this.result});

  @override
  Widget build(BuildContext context) {
    final msg = result.displayMessage;
    final meaningfulMsg = msg != null &&
            msg.isNotEmpty &&
            !const {'success', 'ok', 'true', 'false'}.contains(msg.toLowerCase())
        ? msg
        : null;
    final bool? allotted = result.isAllotted;
    Color fg;
    Color bg;
    IconData icon;
    String title;
    String subtitle;

    if (allotted == true) {
      fg = context.appSuccess;
      bg = context.appSuccessLight;
      icon = Icons.check_circle_rounded;
      title = 'Allotted';
      final kitta = result.allottedKitta;
      subtitle = kitta != null && kitta > 0
          ? '$kitta shares allotted'
          : 'Your application was allotted';
    } else if (allotted == false) {
      fg = context.appInkMuted;
      bg = context.appSurfaceAlt;
      icon = Icons.cancel_outlined;
      title = 'Not allotted';
      subtitle = meaningfulMsg ?? 'No shares were allotted to this BOID.';
    } else {
      final errorish = meaningfulMsg != null &&
          RegExp(
            r'captcha|invalid|incorrect|wrong|expired|match',
            caseSensitive: false,
          ).hasMatch(meaningfulMsg);
      fg = errorish ? context.appError : context.appWarning;
      bg = errorish ? context.appErrorLight : context.appWarningLight;
      icon = Icons.error_outline_rounded;
      title = errorish ? 'Check not completed' : 'Status unavailable';
      subtitle = meaningfulMsg ??
          'Could not determine the allotment status. Verify your BOID and '
              'CAPTCHA, then try again.';
    }

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: fg.withValues(alpha: 0.25)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 22, color: fg),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w800,
                    color: fg,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  subtitle,
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.35,
                    fontWeight: FontWeight.w500,
                    color: fg,
                  ),
                ),
                if (meaningfulMsg != null && allotted == true) ...[
                  const SizedBox(height: 4),
                  Text(
                    meaningfulMsg,
                    style: TextStyle(
                      fontSize: 12,
                      color: context.appInkMuted,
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

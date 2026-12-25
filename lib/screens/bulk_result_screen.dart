import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';

import '../models/account.dart';
import '../models/ipo.dart';
import '../models/portfolio.dart';
import '../services/ipo_api_service.dart';
import '../services/storage_service.dart';
import '../theme/app_theme.dart';
import '../widgets/guest_result_panel.dart';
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
  final Widget Function(BuildContext)? guestWebViewBuilder;

  const BulkResultScreen({
    super.key,
    required this.storage,
    this.tabRequest,
    this.apiService,
    this.tier1Delay,
    this.guestWebViewBuilder,
  });

  @override
  State<BulkResultScreen> createState() => _BulkResultScreenState();
}

class _BulkResultScreenState extends State<BulkResultScreen>
    with AutomaticKeepAliveClientMixin {
  int _tab = 0;
  final GlobalKey<GuestResultPanelState> _guestKey =
      GlobalKey<GuestResultPanelState>();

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
  String? _pendingGuestIssueLabel;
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
        _pendingGuestIssueLabel = _labelForRequest(initialRequest);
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

  String? _labelForRequest(ResultTabRequest request) {
    final name = request.companyName?.trim() ?? '';
    if (name.isNotEmpty) return name;
    final symbol = request.issueSymbol?.trim() ?? '';
    if (symbol.isNotEmpty) return symbol;
    return null;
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
        _pendingGuestIssueLabel = _labelForRequest(request);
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
        _pendingGuestIssueLabel = null;
        _tab = 0;
        _selectedIpo = match;
        _results.clear();
        _doneCount = 0;
      });
    } else if ((request.guestIssueId?.isNotEmpty ?? false) ||
        _labelForRequest(request) != null) {
      setState(() {
        _pendingTier1Request = null;
        _pendingGuestIssueLabel = _labelForRequest(request);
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
        _pendingGuestIssueLabel = null;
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
      final skipActiveSearch =
          cachedFormId == null && _loadedFormIdsAccounts.contains(account.id);
      final result = await _api.checkResult(
        account: account,
        ipo: ipo,
        applicantFormId: cachedFormId,
        skipActiveSearch: skipActiveSearch,
      );
      if (!mounted) return;
      setState(() {
        _results[account.id] = result;
        _doneCount++;
      });
      if (i < accounts.length - 1) {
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
  int get _pendingResultCount =>
      _results.values.where((r) => r.isPending).length;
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
        pendingResults: _pendingResultCount,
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
                : GuestResultPanel(
                    key: _guestKey,
                    storage: widget.storage,
                    hasVerifiedAccounts: _eligibleAccounts.isNotEmpty,
                    onSwitchToSavedAccounts: () => _onTabChanged(0),
                    preferredIssueLabel: _pendingGuestIssueLabel,
                    onDismissPreferredIssue: () {
                      if (mounted) {
                        setState(() => _pendingGuestIssueLabel = null);
                      }
                    },
                    webViewBuilder: widget.guestWebViewBuilder,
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
                    pendingResults: _pendingResultCount,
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

    final errorMessage =
        result != null && (result!.message?.trim().isNotEmpty ?? false)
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
                        result!.hasError
                            ? Icons.error_outline_rounded
                            : Icons.info_outline_rounded,
                        size: 13,
                        color: result!.hasError
                            ? context.appError
                            : context.appInkMuted,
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
                            color: result!.hasError
                                ? context.appError
                                : context.appInkMuted,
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
    if (result.isPending) {
      return const StatusBadge(
        label: 'Pending',
        type: StatusType.neutral,
        icon: Icons.schedule_rounded,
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
  final int pendingResults;
  final int notApplied;
  final int errors;
  final int totalShares;
  final int pendingPortfolioCount;
  final bool adding;
  final VoidCallback onAddToPortfolio;

  const _ResultSummaryCard({
    required this.allotted,
    required this.notAllotted,
    required this.pendingResults,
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
          if (pendingResults > 0) ...[
            const SizedBox(height: 10),
            Text(
              '$pendingResults account${pendingResults == 1 ? ' has' : 's have'} '
              'no result yet.',
              style: TextStyle(fontSize: 12, color: context.appInkMuted),
            ),
          ],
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
  final int pendingResults;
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
    required this.pendingResults,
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
    final hasPending = pendingResults > 0;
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
            : hasPending
                ? (notAllotted == 0
                    ? 'Result not out yet'
                    : 'Some results are pending')
                : allNotApplied
                    ? 'No applications found'
                    : notAllotted == 0
                        ? 'No result found'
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
      if (pendingResults > 0)
        _ResultStat(
          label: 'Pending',
          value: '$pendingResults',
          color: context.appWarning,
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
      final errorMessage = (result.message?.trim().isNotEmpty ?? false)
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
                      color: result.hasError
                          ? context.appError
                          : context.appInkMuted,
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

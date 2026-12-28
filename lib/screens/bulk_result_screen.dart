import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';

import '../models/account.dart';
import '../models/ipo.dart';
import '../models/portfolio.dart';
import '../services/captcha_ocr_service.dart';
import '../services/cdsc_bulk_result_service.dart';
import '../services/ipo_api_service.dart';
import '../services/storage_service.dart';
import '../theme/app_theme.dart';
import '../widgets/app_header.dart';
import '../widgets/guest_result_panel.dart';
import '../widgets/shared_widgets.dart';

final DateFormat _resultDateFmt = DateFormat('d MMM');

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
  final CaptchaOcrEngine? captchaOcrEngine;
  final CdscPortalClient? cdscPortalClient;

  const BulkResultScreen({
    super.key,
    required this.storage,
    this.tabRequest,
    this.apiService,
    this.tier1Delay,
    this.guestWebViewBuilder,
    this.captchaOcrEngine,
    this.cdscPortalClient,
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
  bool _accountsExpanded = false;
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
        _accountsExpanded = false;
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
    final accounts = _sortedCheckedAccounts();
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

  // ── Display helpers ────────────────────────────────────────────────────────

  static int _resultSortRank(IpoResult r) {
    if (r.isAllotted) return 0;
    if (r.hasError) return 4;
    if (r.isPending) return 3;
    if (r.notApplied) return 2;
    return 1; // not_allotted
  }

  List<Account> _sortedCheckedAccounts() {
    final checked = _eligibleAccounts
        .where((a) => _results.containsKey(a.id))
        .toList();
    final indexById = <String, int>{
      for (var i = 0; i < checked.length; i++) checked[i].id: i,
    };
    checked.sort((a, b) {
      final ra = _results[a.id];
      final rb = _results[b.id];
      final rankA = ra == null ? 5 : _resultSortRank(ra);
      final rankB = rb == null ? 5 : _resultSortRank(rb);
      if (rankA != rankB) return rankA.compareTo(rankB);
      return (indexById[a.id] ?? 0).compareTo(indexById[b.id] ?? 0);
    });
    return checked;
  }

  static String? _accountProblem(Account account, Set<String> eligibleIds) {
    if (eligibleIds.contains(account.id)) return null;
    if (account.passwordExpired) return 'Password expired';
    if (!account.isVerified) return 'Needs verification';
    if (!account.hasCredentials) return 'No password saved';
    if (!account.isActive) return 'Inactive';
    return 'Unavailable';
  }

  String _heroBreakdownText() {
    final parts = <String>[
      if (_notAllottedCount > 0) '$_notAllottedCount not allotted',
      if (_errorCount > 0) '$_errorCount failed',
      if (_pendingResultCount > 0) '$_pendingResultCount pending',
      if (_notAppliedCount > 0) '$_notAppliedCount not applied',
    ];
    return parts.join(', ');
  }

  Future<void> _openIssuePicker() async {
    if (_checking || _resultIpos.length <= 1) return;
    HapticFeedback.selectionClick();
    final picked = await showModalBottomSheet<Ipo>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => _ChooseResultSheet(
        ipos: _resultIpos,
        selectedId: _selectedIpo?.id,
      ),
    );
    if (!mounted || picked == null) return;
    HapticFeedback.selectionClick();
    setState(() {
      _selectedIpo = picked;
      _results.clear();
      _doneCount = 0;
    });
  }

  // ── Build ──────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return Scaffold(
      backgroundColor: context.appBg,
      appBar: AppHeader(storage: widget.storage),
      body: _tab == 0 ? _buildTier1(context) : _buildGuestView(context),
    );
  }

  Widget _buildGuestView(BuildContext context) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(10, 4, 10, 8),
          child: Row(
            children: [
              IconButton(
                tooltip: 'Saved accounts',
                onPressed: () => _onTabChanged(0),
                constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
                icon: Icon(
                  Icons.arrow_back_rounded,
                  size: 22,
                  color: context.appInk,
                ),
              ),
              const SizedBox(width: 4),
              Expanded(
                child: Semantics(
                  header: true,
                  child: Text(
                    'Check a BOID',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 24,
                      fontWeight: FontWeight.w600,
                      letterSpacing: -0.4,
                      height: 1.2,
                      color: context.appInk,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 4),
              IconButton(
                tooltip: 'Refresh',
                onPressed: _onRefreshPressed,
                constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
                icon: Icon(
                  Icons.refresh_rounded,
                  size: 20,
                  color: context.appInk,
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: GuestResultPanel(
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
            captchaOcrEngine: widget.captchaOcrEngine,
            cdscPortalClient: widget.cdscPortalClient,
          ),
        ),
      ],
    );
  }

  Widget _buildSavedAccountsTitle(BuildContext context) {
    final canRefresh = !_loadingTier1 && !_checking;
    return PageTitle(
      title: 'IPO results',
      trailing: IconButton(
        tooltip: 'Refresh',
        onPressed: canRefresh ? _onRefreshPressed : null,
        style: IconButton.styleFrom(
          minimumSize: const Size(44, 44),
          fixedSize: const Size(44, 44),
          padding: EdgeInsets.zero,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        icon: Icon(
          Icons.refresh_rounded,
          size: 21,
          color: canRefresh ? context.appInkMuted : context.appInkLight,
        ),
      ),
    );
  }

  Widget _buildStateWithGuestButton(BuildContext context, Widget content) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
          child: _buildSavedAccountsTitle(context),
        ),
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) => SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  minHeight: max(0.0, constraints.maxHeight - 40),
                ),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    content,
                    const SizedBox(height: 16),
                    SoftButton(
                      label: 'Check another BOID',
                      onPressed: () => _onTabChanged(1),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildTier1(BuildContext context) {
    final allAccounts = _accounts;
    final eligible = _eligibleAccounts;
    if (_loadingTier1) {
      return _buildStateWithGuestButton(
        context,
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 32),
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
        ),
      );
    }
    if (eligible.isEmpty) {
      return _buildStateWithGuestButton(
        context,
        const EmptyState(
          icon: Icons.verified_user_outlined,
          title: 'No verified accounts',
          subtitle:
              'Add and verify a MeroShare account in the Accounts tab to check '
              'results without a CAPTCHA.',
        ),
      );
    }
    if (_tier1Error != null && _resultIpos.isEmpty) {
      return _buildStateWithGuestButton(
        context,
        EmptyState(
          icon: Icons.wifi_off_rounded,
          title: 'Could not load results',
          subtitle: _tier1Error,
          action: ElevatedButton(
            onPressed: _loadTier1,
            child: const Text('Retry'),
          ),
        ),
      );
    }
    if (_resultIpos.isEmpty) {
      return _buildStateWithGuestButton(
        context,
        EmptyState(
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
        ),
      );
    }

    final selectedIpo = _selectedIpo ?? _resultIpos.first;
    final eligibleIds = eligible.map((a) => a.id).toSet();
    final selectedEligible = eligible
        .where((a) => _selectedAccountIds.contains(a.id))
        .toList();
    final selectedCount = selectedEligible.length;
    final allSelected =
        eligible.isNotEmpty &&
        eligible.every((a) => _selectedAccountIds.contains(a.id));
    final canCheck = selectedCount > 0 && _selectedIpo != null && !_checking;
    final isBeforeChecking = _results.isEmpty && !_checking;

    final displayAccounts = _checking
        ? selectedEligible
        : _results.isNotEmpty
        ? _sortedCheckedAccounts()
        : selectedEligible;

    final String heroBigLine;
    final String heroSecondary;
    if (isBeforeChecking) {
      heroBigLine = 'Result is out';
      heroSecondary = 'Check your accounts below';
    } else if (_checking) {
      heroBigLine = '$_doneCount of ${selectedEligible.length} checked';
      heroSecondary = '';
    } else {
      heroBigLine = '$_allottedCount of ${displayAccounts.length} allotted';
      heroSecondary = _heroBreakdownText();
    }

    final excludedAccounts = allAccounts
        .where((a) => !eligibleIds.contains(a.id))
        .toList();
    final String dropdownSummary;
    final bool dropdownSummaryIsWarning;
    if (excludedAccounts.isEmpty) {
      dropdownSummary = selectedCount == allAccounts.length
          ? 'All accounts are included'
          : selectedCount == 0
          ? 'No accounts selected'
          : 'Tap to choose accounts';
      dropdownSummaryIsWarning = false;
    } else if (excludedAccounts.length == 1) {
      final excluded = excludedAccounts.first;
      final reason =
          (_accountProblem(excluded, eligibleIds) ?? 'unavailable')
              .toLowerCase();
      dropdownSummary = '${excluded.name} is left out, $reason';
      dropdownSummaryIsWarning = true;
    } else {
      dropdownSummary = '${excludedAccounts.length} accounts are left out';
      dropdownSummaryIsWarning = true;
    }

    final accountPicks = allAccounts.map((a) {
      final problem = _accountProblem(a, eligibleIds);
      return AccountPick(
        id: a.id,
        name: a.name,
        selected: problem == null && _selectedAccountIds.contains(a.id),
        problem: problem,
        note: problem == null && a.passwordExpired ? 'Password expired' : null,
      );
    }).toList();

    String? activeCheckingId;
    if (_checking) {
      for (final a in displayAccounts) {
        if (!_results.containsKey(a.id)) {
          activeCheckingId = a.id;
          break;
        }
      }
    }

    return Column(
      children: [
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildSavedAccountsTitle(context),
                const SizedBox(height: 14),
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
                _ResultHeroCard(
                  companyName: selectedIpo.companyName,
                  hasMultipleIssues: _resultIpos.length > 1,
                  checking: _checking,
                  onSelectIssue: !_checking && _resultIpos.length > 1
                      ? _openIssuePicker
                      : null,
                  bigLine: heroBigLine,
                  secondaryText: heroSecondary,
                  segmentAccounts: displayAccounts,
                  results: _results,
                ),
                if (!_checking && _results.isNotEmpty && _allottedCount > 0) ...[
                  const SizedBox(height: 12),
                  _AllottedPortfolioCard(
                    totalShares: _totalShares,
                    pendingPortfolioCount: _pendingPortfolioCount,
                    adding: _adding,
                    onAddToPortfolio: _addAllottedToPortfolio,
                  ),
                ],
                const SizedBox(height: 18),
                if (isBeforeChecking) ...[
                  AccountsDropdownCard(
                    selectedCount: selectedCount,
                    totalCount: allAccounts.length,
                    summary: dropdownSummary,
                    summaryIsWarning: dropdownSummaryIsWarning,
                    expanded: _accountsExpanded,
                    onToggleExpanded: () {
                      HapticFeedback.selectionClick();
                      setState(() => _accountsExpanded = !_accountsExpanded);
                    },
                    selectAllLabel: allSelected ? 'Deselect all' : 'Select all',
                    onSelectAll: _toggleAll,
                    picks: accountPicks,
                    onToggleAccount: _toggleAccount,
                  ),
                ] else ...[
                  SectionHeader(
                    title: 'Accounts',
                    trailing: _checking
                        ? null
                        : TextButton(
                            onPressed: canCheck ? _checkResults : null,
                            style: TextButton.styleFrom(
                              foregroundColor: context.appAccent,
                              minimumSize: const Size(44, 44),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 8,
                              ),
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Text('Check again'),
                                const SizedBox(width: 4),
                                Icon(
                                  Icons.refresh_rounded,
                                  size: 16,
                                  color: canCheck
                                      ? context.appAccent
                                      : context.appInkLight,
                                ),
                              ],
                            ),
                          ),
                  ),
                  const SizedBox(height: 8),
                  SurfaceCard(
                    radius: 18,
                    padding: EdgeInsets.zero,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (var i = 0; i < displayAccounts.length; i++) ...[
                          if (i > 0)
                            Divider(
                              height: 1,
                              thickness: 1,
                              indent: 16,
                              endIndent: 16,
                              color: context.appBorder,
                            ),
                          _CheckedAccountRow(
                            account: displayAccounts[i],
                            result: _results[displayAccounts[i].id],
                            isCheckingNow:
                                _checking &&
                                displayAccounts[i].id == activeCheckingId,
                            isWaiting:
                                _checking &&
                                !_results.containsKey(displayAccounts[i].id) &&
                                displayAccounts[i].id != activeCheckingId,
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (!_checking) ...[
                    const SizedBox(height: 8),
                    Center(
                      child: TextButton(
                        onPressed: () {
                          HapticFeedback.selectionClick();
                          setState(() {
                            _results.clear();
                            _doneCount = 0;
                            _accountsExpanded = true;
                          });
                        },
                        child: const Text('Change accounts'),
                      ),
                    ),
                  ],
                ],
                const SizedBox(height: 14),
                SoftButton(
                  label: 'Check another BOID',
                  onPressed: () => _onTabChanged(1),
                ),
              ],
            ),
          ),
        ),
        if (isBeforeChecking)
          BottomActionBar(
            child: SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                onPressed: canCheck ? _checkResults : null,
                style: ElevatedButton.styleFrom(
                  minimumSize: const Size.fromHeight(50),
                  disabledBackgroundColor: context.appSurfaceAlt,
                  disabledForegroundColor: context.appInkLight,
                ),
                child: Text(
                  selectedCount == 0
                      ? 'Select accounts'
                      : 'Check $selectedCount '
                            'account${selectedCount == 1 ? '' : 's'}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
          ),
      ],
    );
  }
}

// ── Result hero card ──────────────────────────────────────────────────────────

class _ResultHeroCard extends StatelessWidget {
  final String companyName;
  final bool hasMultipleIssues;
  final bool checking;
  final VoidCallback? onSelectIssue;
  final String bigLine;
  final String secondaryText;
  final List<Account> segmentAccounts;
  final Map<String, IpoResult> results;

  const _ResultHeroCard({
    required this.companyName,
    required this.hasMultipleIssues,
    required this.checking,
    required this.onSelectIssue,
    required this.bigLine,
    required this.secondaryText,
    required this.segmentAccounts,
    required this.results,
  });

  Color _segmentColor(BuildContext context, IpoResult? result) {
    if (result == null) return context.appHeroInk.withValues(alpha: 0.15);
    if (result.isAllotted) return context.appLime;
    if (result.hasError) return context.appHeroAmber;
    if (result.isPending) return context.appHeroInk.withValues(alpha: 0.60);
    return context.appHeroInk.withValues(alpha: 0.35);
  }

  @override
  Widget build(BuildContext context) {
    final gap = segmentAccounts.length > 30 ? 1.0 : 3.0;
    final barSemantics = secondaryText.isNotEmpty
        ? '$bigLine, $secondaryText'
        : bigLine;

    return HeroCard(
      radius: 18,
      padding: const EdgeInsets.all(16),
      onTap: onSelectIssue,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  companyName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    color: context.appHeroMuted,
                  ),
                ),
              ),
              if (hasMultipleIssues) ...[
                const SizedBox(width: 8),
                Icon(
                  Icons.keyboard_arrow_down_rounded,
                  size: 20,
                  color: checking
                      ? context.appHeroMuted.withValues(alpha: 0.45)
                      : context.appHeroMuted,
                ),
              ],
            ],
          ),
          const SizedBox(height: 6),
          SizedBox(
            width: double.infinity,
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.end,
              spacing: 10,
              runSpacing: 4,
              children: [
                Text(
                  bigLine,
                  style: TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.3,
                    height: 1.2,
                    color: context.appHeroInk,
                  ),
                ),
                if (secondaryText.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 2),
                    child: Text(
                      secondaryText,
                      style: TextStyle(
                        fontSize: 12.5,
                        height: 1.3,
                        color: context.appHeroMuted,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          if (segmentAccounts.isNotEmpty) ...[
            const SizedBox(height: 12),
            Semantics(
              label: barSemantics,
              excludeSemantics: true,
              child: Row(
                children: [
                  for (var i = 0; i < segmentAccounts.length; i++) ...[
                    if (i > 0) SizedBox(width: gap),
                    Expanded(
                      child: Container(
                        height: 6,
                        decoration: BoxDecoration(
                          color: _segmentColor(
                            context,
                            results[segmentAccounts[i].id],
                          ),
                          borderRadius: BorderRadius.circular(3),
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
    );
  }
}

// ── Allotted portfolio card ───────────────────────────────────────────────────

class _AllottedPortfolioCard extends StatelessWidget {
  final int totalShares;
  final int pendingPortfolioCount;
  final bool adding;
  final VoidCallback onAddToPortfolio;

  const _AllottedPortfolioCard({
    required this.totalShares,
    required this.pendingPortfolioCount,
    required this.adding,
    required this.onAddToPortfolio,
  });

  @override
  Widget build(BuildContext context) {
    final canAdd = pendingPortfolioCount > 0 && !adding;
    return SurfaceCard(
      radius: 18,
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (totalShares > 0) ...[
            Row(
              children: [
                Icon(
                  Icons.inventory_2_outlined,
                  size: 16,
                  color: context.appSuccess,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '$totalShares total '
                    '${totalShares == 1 ? 'share' : 'shares'} allotted',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: context.appInk,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
          ],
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
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
          if (pendingPortfolioCount == 0) ...[
            const SizedBox(height: 6),
            Text(
              'Existing entries in Portfolio are kept as-is to avoid '
              'duplicates.',
              style: TextStyle(
                fontSize: 12,
                height: 1.35,
                color: context.appInkMuted,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

// ── Compact checked account row ───────────────────────────────────────────────

String _shortMaskedBoid(Account account) {
  final raw = account.boid.trim().isNotEmpty ? account.boid : account.demat;
  final digits = raw.replaceAll(RegExp(r'\D'), '');
  if (digits.length >= 3) {
    return '••• ${digits.substring(digits.length - 3)}';
  }
  return '•••';
}

class _CheckedAccountRow extends StatelessWidget {
  final Account account;
  final IpoResult? result;
  final bool isCheckingNow;
  final bool isWaiting;

  const _CheckedAccountRow({
    required this.account,
    required this.result,
    required this.isCheckingNow,
    required this.isWaiting,
  });

  @override
  Widget build(BuildContext context) {
    final Widget trailing;
    if (result != null) {
      trailing = _ResultBadge(result: result!, account: account);
    } else if (isCheckingNow) {
      trailing = const Padding(
        padding: EdgeInsets.symmetric(horizontal: 6),
        child: AppSpinner(size: 16),
      );
    } else if (isWaiting) {
      trailing = const StatusBadge(label: 'Waiting', type: StatusType.neutral);
    } else {
      trailing = Text(
        '—',
        style: TextStyle(fontSize: 13, color: context.appInkLight),
      );
    }

    final message =
        result != null && (result!.message?.trim().isNotEmpty ?? false)
        ? result!.message!.trim()
        : null;

    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 44),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    account.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: context.appInk,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  _shortMaskedBoid(account),
                  maxLines: 1,
                  style: TextStyle(
                    fontSize: 12,
                    color: context.appInkMuted,
                  ),
                ),
                const SizedBox(width: 10),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 132),
                  child: trailing,
                ),
              ],
            ),
            if (message != null) ...[
              const SizedBox(height: 4),
              Text(
                message,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  height: 1.35,
                  color: result!.hasError
                      ? context.appError
                      : context.appInkMuted,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _ResultBadge extends StatelessWidget {
  final IpoResult result;
  final Account account;

  const _ResultBadge({required this.result, required this.account});

  @override
  Widget build(BuildContext context) {
    if (result.hasError) {
      final msgLower = (result.message ?? '').toLowerCase();
      final isPasswordIssue =
          account.passwordExpired || msgLower.contains('password');
      if (isPasswordIssue) {
        return const StatusBadge(
          label: 'Fix password',
          type: StatusType.warning,
        );
      }
      return const StatusBadge(
        label: 'Failed',
        type: StatusType.error,
      );
    }
    if (result.notApplied) {
      return const StatusBadge(
        label: 'Not applied',
        type: StatusType.neutral,
      );
    }
    if (result.isAllotted) {
      final shares = result.allottedShares ?? 0;
      return StatusBadge(
        label: shares > 0
            ? '$shares ${shares == 1 ? 'unit' : 'units'}'
            : 'Allotted',
        type: StatusType.success,
      );
    }
    if (result.isPending) {
      return const StatusBadge(
        label: 'Pending',
        type: StatusType.neutral,
      );
    }
    return const StatusBadge(
      label: 'Not allotted',
      type: StatusType.neutral,
    );
  }
}

// ── Choose a result sheet ─────────────────────────────────────────────────────

class _ChooseResultSheet extends StatelessWidget {
  final List<Ipo> ipos;
  final String? selectedId;

  const _ChooseResultSheet({
    required this.ipos,
    required this.selectedId,
  });

  @override
  Widget build(BuildContext context) {
    final bottom = MediaQuery.paddingOf(context).bottom;
    return Container(
      margin: const EdgeInsets.only(top: 72),
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.78,
      ),
      decoration: BoxDecoration(
        color: context.appSurface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const BottomSheetHandle(),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 10, 8),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    'Choose a result',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w600,
                      color: context.appInk,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'Close',
                  onPressed: () => Navigator.of(context).pop(),
                  constraints: const BoxConstraints(
                    minWidth: 44,
                    minHeight: 44,
                  ),
                  icon: Icon(
                    Icons.close_rounded,
                    size: 20,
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
              padding: EdgeInsets.fromLTRB(20, 12, 20, 16 + bottom),
              itemCount: ipos.length,
              separatorBuilder: (_, _) => const SizedBox(height: 8),
              itemBuilder: (context, index) {
                final ipo = ipos[index];
                final isSelected = ipo.id == selectedId;
                final isLatest = index == 0;
                final typeLabel = issueTypeLabel(ipo.type);
                final closedText = ipo.datesConfirmed
                    ? 'Closed ${_resultDateFmt.format(ipo.closeDate)}'
                    : '';
                final subtitle = closedText.isNotEmpty
                    ? (typeLabel.isNotEmpty
                          ? '$typeLabel • $closedText'
                          : closedText)
                    : typeLabel;
                return SurfaceCard(
                  radius: 16,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 12,
                  ),
                  borderColor: isSelected
                      ? context.appSelected
                      : context.appBorder,
                  onTap: () => Navigator.of(context).pop(ipo),
                  child: Row(
                    children: [
                      SymbolTile(
                        text: issueSymbol(ipo.symbol, ipo.companyName),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Row(
                              children: [
                                Flexible(
                                  child: Text(
                                    ipo.companyName,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w600,
                                      color: context.appInk,
                                    ),
                                  ),
                                ),
                                if (isLatest) ...[
                                  const SizedBox(width: 6),
                                  const StatusBadge(
                                    label: 'Latest',
                                    type: StatusType.success,
                                  ),
                                ],
                              ],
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
                      if (isSelected) ...[
                        const SizedBox(width: 8),
                        Icon(
                          Icons.check_rounded,
                          size: 20,
                          color: context.appAccent,
                        ),
                      ],
                    ],
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

// ── Result stat ───────────────────────────────────────────────────────────────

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
    mainAxisSize: MainAxisSize.min,
    children: [
      FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(
          value,
          style: TextStyle(
            fontSize: 20,
            fontWeight: FontWeight.w700,
            color: color,
            height: 1.05,
          ),
        ),
      ),
      const SizedBox(height: 4),
      Text(
        label,
        textAlign: TextAlign.center,
        maxLines: 2,
        style: TextStyle(fontSize: 11.5, color: context.appInkMuted),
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
    final allNotApplied = results.isNotEmpty && notApplied == results.length;
    final bottom = MediaQuery.paddingOf(context).bottom;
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
      _ResultStat(
        label: 'Shares',
        value: '$totalShares',
        color: context.appAccent,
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
      if (errors > 0)
        _ResultStat(
          label: 'Errors',
          value: '$errors',
          color: context.appError,
        ),
    ];

    final statRows = <List<Widget>>[
      for (var i = 0; i < statWidgets.length; i += 3)
        statWidgets.sublist(i, min(i + 3, statWidgets.length)),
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
        ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        account.name,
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
                      _shortMaskedBoid(account),
                      style: TextStyle(
                        fontSize: 12,
                        color: context.appInkMuted,
                      ),
                    ),
                    const SizedBox(width: 10),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 132),
                      child: _ResultBadge(result: result, account: account),
                    ),
                  ],
                ),
                if (errorMessage != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      errorMessage,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.35,
                        color: result.hasError
                            ? context.appError
                            : context.appInkMuted,
                      ),
                    ),
                  ),
              ],
            ),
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
        borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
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
                        Container(
                          width: 48,
                          height: 48,
                          decoration: BoxDecoration(
                            color: headerBg,
                            borderRadius: BorderRadius.circular(14),
                          ),
                          alignment: Alignment.center,
                          child: Icon(
                            hasAllotted
                                ? Icons.check_circle_outline_rounded
                                : allErrors
                                ? Icons.cloud_off_rounded
                                : Icons.fact_check_outlined,
                            size: 24,
                            color: headerFg,
                          ),
                        ),
                        const SizedBox(height: 10),
                        Text(
                          title,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.w600,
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
                            height: 1.35,
                            color: context.appInkMuted,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 14,
                      ),
                      decoration: BoxDecoration(
                        color: headerBg,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: context.appBorder),
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          for (var r = 0; r < statRows.length; r++) ...[
                            if (r > 0) const SizedBox(height: 12),
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                for (var i = 0; i < statRows[r].length; i++) ...[
                                  if (i > 0)
                                    Padding(
                                      padding: const EdgeInsets.only(top: 4),
                                      child: Container(
                                        width: 1,
                                        height: 32,
                                        color: context.appBorder,
                                      ),
                                    ),
                                  Expanded(
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 4,
                                      ),
                                      child: statRows[r][i],
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                  if (rows.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 14, 20, 8),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                        decoration: BoxDecoration(
                          color: context.appSurface,
                          borderRadius: BorderRadius.circular(18),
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
            padding: EdgeInsets.fromLTRB(20, 12, 20, 12 + bottom),
            decoration: BoxDecoration(
              color: context.appSurface,
              border: Border(
                top: BorderSide(color: context.appBorder),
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
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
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

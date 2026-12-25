import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import '../models/account.dart';
import '../models/ipo.dart';
import '../services/ipo_api_service.dart';
import '../services/storage_service.dart';
import '../services/headless_scraper.dart';
import '../theme/app_theme.dart';
import '../widgets/undecided_results.dart';
import '../widgets/shared_widgets.dart';

class BulkResultScreen extends StatefulWidget {
  final StorageService storage;
  const BulkResultScreen({super.key, required this.storage});

  @override
  State<BulkResultScreen> createState() => _BulkResultScreenState();
}

class _BulkResultScreenState extends State<BulkResultScreen>
    with AutomaticKeepAliveClientMixin {
  List<Ipo> _ipos = [];
  Ipo? _selectedIpo;
  final Set<String> _selectedAccounts = {};
  Map<String, IpoResult> _results = {};
  bool _loading = true;
  bool _checking = false;
  String? _error;
  int _doneCount = 0;

  @override
  bool get wantKeepAlive => true;

  List<Account> get _accounts => widget.storage.getAccounts();

  @override
  void initState() {
    super.initState();
    _loadIpos();
  }

  Future<void> _loadIpos() async {
    // Try scraper first (fresh data)
    try {
      final scrapedData = await HeadlessScraper.instance
          .scrapeResultsHeadless();
      final resultIpos = _convertScrapedDataToIpos(scrapedData);
      if (resultIpos.isNotEmpty) {
        setState(() {
          _ipos = resultIpos;
          _selectedIpo = resultIpos.first;
          _selectedAccounts.addAll(_accounts.map((a) => a.id));
          _loading = false;
        });
        return; // Use scraped data, skip API call
      }
    } catch (e) {
      print('Scraper failed: $e, falling back to API');
    }
  }

  List<Ipo> _convertScrapedDataToIpos(dynamic data) {
    try {
      if (data == null) return [];
      final Map<String, dynamic> obj = data as Map<String, dynamic>;
      final body = obj['body'] as Map<String, dynamic>?;
      final companyShareList = body?['companyShareList'] as List? ?? [];

      return companyShareList
          .map(
            (item) => Ipo(
              id: item['id'].toString(),
              companyName: item['name'] ?? '',
              symbol: item['scrip'] ?? '',
              type: 'IPO',
              openDate: DateTime.now(),
              closeDate: DateTime.now(),
              sharePrice: 100.0,
              minShares: 10,
              status: 'result_out',
              resultAvailable: item['isFileUploaded'] == true,
            ),
          )
          .toList();
    } catch (e) {
      print('Error converting scraped data: $e');
      return [];
    }
  }

  void _toggleAccount(String id) {
    HapticFeedback.selectionClick();
    setState(() {
      _results.clear();
      _selectedAccounts.contains(id)
          ? _selectedAccounts.remove(id)
          : _selectedAccounts.add(id);
    });
  }

  void _toggleAll() {
    HapticFeedback.selectionClick();
    setState(() {
      _results.clear();
      _selectedAccounts.length == _accounts.length
          ? _selectedAccounts.clear()
          : _selectedAccounts.addAll(_accounts.map((a) => a.id));
    });
  }

  Future<void> _checkResults() async {
    if (_selectedIpo == null || _selectedAccounts.isEmpty) return;
    HapticFeedback.mediumImpact();
    setState(() {
      _checking = true;
      _results = {};
      _doneCount = 0;
    });

    final accounts = _accounts
        .where((a) => _selectedAccounts.contains(a.id))
        .toList();
    for (final account in accounts) {
      final result = await IpoApiService.instance.checkResult(
        account: account,
        ipo: _selectedIpo!,
      );
      if (!mounted) return;
      setState(() {
        _results[account.id] = result;
        _doneCount++;
      });
    }

    final anyAllotted = _results.values.any((r) => r.isAllotted);
    anyAllotted ? HapticFeedback.heavyImpact() : HapticFeedback.lightImpact();
    if (mounted) setState(() => _checking = false);

    // Show result popup
    if (mounted && _results.isNotEmpty) _showResultPopup();
  }

  void _showResultPopup() {
    int count(IpoOutcome o) =>
        _results.values.where((r) => r.outcome == o).length;
    final totalShares = _results.values.fold(
      0,
      (s, r) => s + (r.allottedShares ?? 0),
    );
    final accounts = _accounts
        .where((a) => _selectedAccounts.contains(a.id))
        .toList();
    bool isDecided(IpoResult? r) =>
        r?.outcome == IpoOutcome.allotted ||
        r?.outcome == IpoOutcome.notAllotted;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => _ResultPopup(
        ipo: _selectedIpo!,
        results: _results,
        accounts: accounts.where((a) => isDecided(_results[a.id])).toList(),
        undecided: accounts.where((a) => !isDecided(_results[a.id])).toList(),
        allotted: count(IpoOutcome.allotted),
        notAllotted: count(IpoOutcome.notAllotted),
        totalShares: totalShares,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final accounts = _accounts;
    final allSelected =
        accounts.isNotEmpty && _selectedAccounts.length == accounts.length;

    return Scaffold(
      backgroundColor: context.appBg,
      appBar: AppBar(
        title: const Text('Check Results'),
        actions: [
          if (!_loading)
            IconButton(
              icon: const Icon(Icons.refresh_rounded, size: 20),
              onPressed: _loadIpos,
            ),
        ],
      ),
      body: _loading
          ? const Center(child: AppSpinner(size: 28))
          : _error != null && _ipos.isEmpty
          ? EmptyState(
              icon: Icons.wifi_off_rounded,
              title: 'Could not load',
              action: ElevatedButton(
                onPressed: _loadIpos,
                child: const Text('Retry'),
              ),
            )
          : _ipos.isEmpty
          ? const EmptyState(
              icon: Icons.hourglass_empty_rounded,
              title: 'No results yet',
              subtitle: 'Results appear here once published',
            )
          : accounts.isEmpty
          ? const EmptyState(
              icon: Icons.person_outline_rounded,
              title: 'No accounts added',
              subtitle: 'Add accounts in the Accounts tab',
            )
          : Column(
              children: [
                if (_checking)
                  _ProgressBar(
                    done: _doneCount,
                    total: _selectedAccounts.length,
                  ),
                Expanded(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // ── IPO selector ──────────────────────────
                        const SectionHeader(title: 'IPO'),
                        const SizedBox(height: 10),
                        ..._ipos.asMap().entries.map(
                          (e) => Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: _IpoResultSelector(
                              ipo: e.value,
                              selected: _selectedIpo?.id == e.value.id,
                              isLatest: e.key == 0,
                              onTap: _checking
                                  ? null
                                  : () => setState(() {
                                      _selectedIpo = e.value;
                                      _results.clear();
                                    }),
                            ),
                          ),
                        ),
                        const SizedBox(height: 20),

                        // ── Accounts ──────────────────────────────
                        SectionHeader(
                          title: 'Accounts',
                          trailing: GestureDetector(
                            onTap: _checking ? null : _toggleAll,
                            child: Text(
                              allSelected ? 'Deselect All' : 'Select All',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: _checking
                                    ? context.appInkLight
                                    : context.appAccent,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 10),

                        // ── CDSC-inspired result table ─────────────
                        _ResultTable(
                          accounts: accounts,
                          selected: _selectedAccounts,
                          results: _results,
                          checking: _checking,
                          onToggle: _checking ? null : _toggleAccount,
                        ),
                        const SizedBox(height: 100),
                      ],
                    ),
                  ),
                ),

                // ── Bottom bar ─────────────────────────────────
                _BottomBar(
                  selectedCount: _selectedAccounts.length,
                  selectedIpo: _selectedIpo,
                  checking: _checking,
                  onCheck: _checkResults,
                ),
              ],
            ),
    );
  }
}

// ── CDSC-inspired result table ────────────────────────────────────────────────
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
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: context.appBorder),
      ),
      child: Column(
        children: [
          // Table header — CDSC style
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: context.appSurfaceAlt,
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(11),
              ),
            ),
            child: Row(
              children: [
                const SizedBox(width: 32),
                Expanded(
                  flex: 3,
                  child: Text(
                    'APPLICANT',
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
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
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.8,
                      color: context.appInkMuted,
                    ),
                  ),
                ),
                SizedBox(
                  width: 80,
                  child: Text(
                    'RESULT',
                    textAlign: TextAlign.right,
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.8,
                      color: context.appInkMuted,
                    ),
                  ),
                ),
              ],
            ),
          ),
          // Rows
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
                FlatDivider(),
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
    Color? rowBg;
    if (result != null) {
      rowBg = result!.isAllotted
          ? context.appSuccess.withValues(alpha: 0.04)
          : Colors.transparent;
    }

    Widget statusWidget;
    if (checking) {
      statusWidget = const AppSpinner(size: 14);
    } else if (result == null) {
      statusWidget = Text(
        '—',
        style: TextStyle(color: context.appInkLight, fontSize: 13),
      );
    } else if (result!.outcome == IpoOutcome.allotted) {
      statusWidget = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(
              color: context.appSuccess,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 5),
          Text(
            '${result!.allottedShares ?? 0}',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: context.appSuccess,
            ),
          ),
        ],
      );
    } else {
      final (label, color) = switch (result!.outcome) {
        IpoOutcome.didNotApply => ('Did not apply', context.appInkMuted),
        IpoOutcome.pending => ('Result pending', context.appInkMuted),
        IpoOutcome.checkFailed => ('Check failed', context.appWarning),
        _ => ('Not allotted', context.appError),
      };
      statusWidget = Text(
        label,
        textAlign: TextAlign.right,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      );
    }

    return Material(
      color: rowBg ?? Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(
            children: [
              // Checkbox
              AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                width: 18,
                height: 18,
                decoration: BoxDecoration(
                  color: selected ? context.appAccent : Colors.transparent,
                  borderRadius: BorderRadius.circular(4),
                  border: Border.all(
                    color: selected ? context.appAccent : context.appBorder,
                    width: 1.5,
                  ),
                ),
                child: selected
                    ? const Icon(Icons.check, size: 11, color: Colors.white)
                    : null,
              ),
              const SizedBox(width: 10),
              // Name
              Expanded(
                flex: 3,
                child: Text(
                  account.name,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    color: context.appInk,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              // BOID (last 4)
              Expanded(
                flex: 2,
                child: Text(
                  account.maskedBoid,
                  style: TextStyle(
                    fontSize: 11,
                    color: context.appInkMuted,
                    fontFamily: 'monospace',
                  ),
                ),
              ),
              // Result
              SizedBox(
                width: 80,
                child: Align(
                  alignment: Alignment.centerRight,
                  child: statusWidget,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ── Result popup ──────────────────────────────────────────────────────────────
class _ResultPopup extends StatelessWidget {
  final Ipo ipo;
  final Map<String, IpoResult> results;
  /// Accounts with a real allotment decision; the rest are in [undecided].
  final List<Account> accounts;
  final List<Account> undecided;
  final int allotted, notAllotted, totalShares;

  const _ResultPopup({
    required this.ipo,
    required this.results,
    required this.accounts,
    required this.undecided,
    required this.allotted,
    required this.notAllotted,
    required this.totalShares,
  });

  @override
  Widget build(BuildContext context) {
    final hasWin = allotted > 0;
    final noWinTitle = notAllotted > 0
        ? 'Better Luck Next Time'
        : 'No Allotment Result';
    final bottom = MediaQuery.of(context).padding.bottom;

    return Container(
      margin: const EdgeInsets.only(top: 80),
      decoration: BoxDecoration(
        color: context.appSurface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
      ),
      child: SingleChildScrollView(
        child: Padding(
          padding: EdgeInsets.only(bottom: bottom),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // Handle
              Container(
                margin: const EdgeInsets.symmetric(vertical: 12),
                width: 38,
                height: 4,
                decoration: BoxDecoration(
                  color: context.appBorder,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),

              // Header with emoji & title
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(
                  color: hasWin
                      ? context.appSuccessLight
                      : context.appSurfaceAlt,
                  borderRadius: const BorderRadius.vertical(
                    top: Radius.circular(20),
                  ),
                ),
                child: Column(
                  children: [
                    Text(
                      hasWin ? '🎉' : '😔',
                      style: const TextStyle(fontSize: 44),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      hasWin ? 'Congratulations!' : noWinTitle,
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w800,
                        color: hasWin ? context.appSuccess : context.appInk,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      ipo.companyName,
                      style: TextStyle(
                        fontSize: 14,
                        color: hasWin
                            ? context.appSuccess
                            : context.appInkMuted,
                      ),
                      textAlign: TextAlign.center,
                    ),
                  ],
                ),
              ),

              // Summary stats
              Padding(
                padding: const EdgeInsets.all(20),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceAround,
                  children: [
                    _ResultStat(
                      label: 'Allotted',
                      value: '$allotted',
                      color: context.appSuccess,
                    ),
                    Container(width: 1, height: 40, color: context.appBorder),
                    _ResultStat(
                      label: 'Not Allotted',
                      value: '$notAllotted',
                      color: context.appInkMuted,
                    ),
                    if (totalShares > 0) ...[
                      Container(width: 1, height: 40, color: context.appBorder),
                      _ResultStat(
                        label: 'Total Shares',
                        value: '$totalShares',
                        color: context.appAccent,
                      ),
                    ],
                  ],
                ),
              ),
              UndecidedResults(accounts: undecided, results: results),

              // Per-account results
              if (accounts.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 12,
                    ),
                    decoration: BoxDecoration(
                      color: context.appSurfaceAlt,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Column(
                      children: accounts.map((a) {
                        final r = results[a.id];
                        if (r == null) return const SizedBox.shrink();

                        return Padding(
                          padding: const EdgeInsets.symmetric(vertical: 10),
                          child: Row(
                            children: [
                              AppAvatar(name: a.name, size: 32),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      a.name,
                                      style: TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w600,
                                        color: context.appInk,
                                      ),
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    Text(
                                      a.maskedBoid,
                                      style: TextStyle(
                                        fontSize: 11,
                                        color: context.appInkMuted,
                                        fontFamily: 'monospace',
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 6,
                                ),
                                decoration: BoxDecoration(
                                  color: r.isAllotted
                                      ? context.appSuccessLight
                                      : context.appErrorLight,
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Text(
                                  r.isAllotted
                                      ? '✓ ${r.allottedShares} shares'
                                      : '✗ Not allotted',
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: r.isAllotted
                                        ? context.appSuccess
                                        : context.appError,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        );
                      }).toList(),
                    ),
                  ),
                ),

              const SizedBox(height: 20),

              // Close button
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                child: SizedBox(
                  width: double.infinity,
                  child: ElevatedButton(
                    onPressed: () => Navigator.pop(context),
                    style: ElevatedButton.styleFrom(
                      minimumSize: const Size.fromHeight(48),
                    ),
                    child: const Text('Done'),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ResultStat extends StatelessWidget {
  final String label, value;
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
          fontSize: 22,
          fontWeight: FontWeight.w800,
          color: color,
          height: 1,
        ),
      ),
      const SizedBox(height: 4),
      Text(label, style: TextStyle(fontSize: 11, color: context.appInkMuted)),
    ],
  );
}

// ── IPO selector ──────────────────────────────────────────────────────────────
class _IpoResultSelector extends StatelessWidget {
  final Ipo ipo;
  final bool selected, isLatest;
  final VoidCallback? onTap;
  const _IpoResultSelector({
    required this.ipo,
    required this.selected,
    required this.isLatest,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final fmt = DateFormat('MMM d, yyyy');
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: const EdgeInsets.all(13),
        decoration: BoxDecoration(
          color: selected ? context.appAccentLight : context.appSurface,
          borderRadius: BorderRadius.circular(12),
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
                    style: TextStyle(
                      fontSize: 12,
                      color: selected ? context.appAccent : context.appInkMuted,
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

// ── Progress bar ──────────────────────────────────────────────────────────────
class _ProgressBar extends StatelessWidget {
  final int done, total;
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
              AppSpinner(size: 12),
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

// ── Bottom bar ────────────────────────────────────────────────────────────────
class _BottomBar extends StatelessWidget {
  final int selectedCount;
  final Ipo? selectedIpo;
  final bool checking;
  final VoidCallback onCheck;

  const _BottomBar({
    required this.selectedCount,
    required this.selectedIpo,
    required this.checking,
    required this.onCheck,
  });

  @override
  Widget build(BuildContext context) {
    final canCheck = selectedCount > 0 && selectedIpo != null && !checking;
    final bottom = MediaQuery.of(context).padding.bottom;

    return Container(
      decoration: BoxDecoration(
        color: context.appSurface,
        border: Border(top: BorderSide(color: context.appBorder, width: 0.5)),
      ),
      padding: EdgeInsets.fromLTRB(16, 12, 16, 12 + bottom),
      child: Row(
        children: [
          Expanded(
            child: ElevatedButton(
              onPressed: canCheck ? onCheck : null,
              style: ElevatedButton.styleFrom(
                minimumSize: const Size.fromHeight(48),
                backgroundColor: canCheck ? null : context.appSurfaceAlt,
                foregroundColor: canCheck ? null : context.appInkLight,
              ),
              child: checking
                  ? Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: const [
                        AppSpinner(size: 16),
                        SizedBox(width: 10),
                        Text('Checking...'),
                      ],
                    )
                  : Text(
                      selectedCount == 0
                          ? 'Select accounts'
                          : 'Check  ·  $selectedCount account${selectedCount > 1 ? 's' : ''}',
                    ),
            ),
          ),
        ],
      ),
    );
  }
}

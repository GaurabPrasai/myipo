import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';
import '../models/account.dart';
import '../models/portfolio.dart';
import '../services/holdings_sync.dart';
import '../services/ipo_api_service.dart';
import '../services/storage_service.dart';
import '../theme/app_theme.dart';
import '../utils/portfolio_math.dart';
import '../widgets/app_header.dart';
import '../widgets/holdings_panel.dart';
import '../widgets/shared_widgets.dart';
import 'share_calculator_screen.dart';

final NumberFormat _portfolioIntFmt = NumberFormat('#,##0', 'en_US');
final NumberFormat _portfolioPriceFmt = NumberFormat('#,##0.##', 'en_US');
final DateFormat _portfolioDateFmt = DateFormat('d MMM yyyy');

String _formatRs(double amount, {bool showPlus = false}) {
  final formatted = _portfolioPriceFmt.format(amount.abs());
  if (formatted == '0') return 'Rs 0';
  if (amount < 0) return '-Rs $formatted';
  if (showPlus && amount > 0) return '+Rs $formatted';
  return 'Rs $formatted';
}

String _formatSignedPct(double pct) {
  final rounded = double.parse(pct.toStringAsFixed(1));
  if (rounded == 0) return '0.0%';
  final sign = rounded > 0 ? '+' : '';
  return '$sign${rounded.toStringAsFixed(1)}%';
}

Future<DateTime?> _pickThemedDate(
  BuildContext context, {
  required DateTime initialDate,
  required DateTime firstDate,
  required DateTime lastDate,
}) {
  return showDatePicker(
    context: context,
    initialDate: initialDate,
    firstDate: firstDate,
    lastDate: lastDate,
    builder: (dialogContext, child) {
      final base = Theme.of(dialogContext);
      return Theme(
        data: base.copyWith(
          datePickerTheme: DatePickerThemeData(
            backgroundColor: dialogContext.appSurface,
            surfaceTintColor: Colors.transparent,
            headerBackgroundColor: dialogContext.appHero,
            headerForegroundColor: dialogContext.appHeroInk,
            dividerColor: dialogContext.appBorder,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(20),
              side: BorderSide(color: dialogContext.appBorder),
            ),
            cancelButtonStyle: TextButton.styleFrom(
              foregroundColor: dialogContext.appInkMuted,
            ),
            confirmButtonStyle: TextButton.styleFrom(
              foregroundColor: dialogContext.appAccent,
            ),
          ),
        ),
        child: child!,
      );
    },
  );
}

enum _TradeFilter { all, holding, sold }

class PortfolioScreen extends StatefulWidget {
  final StorageService storage;

  /// Overrides the shared MeroShare client in tests.
  final IpoApiService? api;
  const PortfolioScreen({super.key, required this.storage, this.api});

  @override
  State<PortfolioScreen> createState() => _PortfolioScreenState();
}

class _PortfolioScreenState extends State<PortfolioScreen> {
  List<AllotedTrade> _trades = [];
  _TradeFilter _filter = _TradeFilter.all;
  bool _newestFirst = true;
  int _tab = 0;

  /// Account whose shares both tabs show; null shows everyone's.
  String? _personId;
  late final HoldingsSync _holdingsSync;

  @override
  void initState() {
    super.initState();
    _holdingsSync = HoldingsSync(storage: widget.storage, api: widget.api);
    widget.storage.addListener(_onStorageChanged);
    _reload();
  }

  @override
  void dispose() {
    widget.storage.removeListener(_onStorageChanged);
    _holdingsSync.dispose();
    super.dispose();
  }

  void _onStorageChanged() {
    if (!mounted) return;
    _reload();
  }

  void _reload() {
    final raw = widget.storage.getTrades();
    // Sort newest allotment first while preserving stored order on ties so
    // undo restores items to their natural position without relying on index 0.
    final indexed = raw.asMap().entries.toList()
      ..sort((a, b) {
        final dateCmp = b.value.allotedDate.compareTo(a.value.allotedDate);
        if (dateCmp != 0) return dateCmp;
        return a.key.compareTo(b.key);
      });
    setState(() => _trades = indexed.map((e) => e.value).toList());
  }

  Future<void> _addTrade() async {
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (_) =>
          _TradeFormSheet(storage: widget.storage, onSaved: _reload),
    );
  }

  Future<void> _markSold(AllotedTrade trade) async {
    final messenger = ScaffoldMessenger.of(context);
    final saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (_) =>
          _SellSheet(trade: trade, storage: widget.storage, onSaved: _reload),
    );
    if (saved != true || !mounted) return;
    HapticFeedback.mediumImpact();
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          persist: false,
          content: Text('${trade.symbol} marked as sold'),
          action: SnackBarAction(
            label: 'Undo',
            onPressed: () async {
              await widget.storage.saveTrade(trade);
              if (mounted) _reload();
            },
          ),
        ),
      );
  }

  Future<void> _delete(AllotedTrade t) async {
    final messenger = ScaffoldMessenger.of(context);
    await widget.storage.deleteTrade(t.id);
    if (!mounted) return;
    _reload();
    HapticFeedback.mediumImpact();
    final symbol = t.symbol;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          persist: false,
          content: Text('$symbol removed'),
          action: SnackBarAction(
            label: 'Undo',
            onPressed: () async {
              await widget.storage.saveTrade(t);
              if (mounted) _reload();
            },
          ),
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final people = widget.storage
        .getAccounts()
        .where(
          (a) =>
              _trades.any((t) => t.accountId == a.id) ||
              (widget.storage.getHoldings(a.id)?.holdings.isNotEmpty ?? false),
        )
        .toList();
    final person = people.where((a) => a.id == _personId).firstOrNull;
    final trades = person == null
        ? _trades
        : _trades.where((t) => t.accountId == person.id).toList();
    final summary = summarizePortfolio(trades);
    final holdings = trades.where((t) => !t.sold).length;
    final soldCount = trades.where((t) => t.sold).length;
    final hasSold = summary.soldTradeCount > 0;
    final totalInvested =
        summary.realizedCostBasis + summary.unrealizedInvested;
    final bottomPad = MediaQuery.paddingOf(context).bottom;

    final filtered = switch (_filter) {
      _TradeFilter.all => trades,
      _TradeFilter.holding => trades.where((t) => !t.sold).toList(),
      _TradeFilter.sold => trades.where((t) => t.sold).toList(),
    };
    final visibleTrades = _newestFirst ? filtered : filtered.reversed.toList();

    final sectionTitle = switch (_filter) {
      _TradeFilter.all => 'All shares',
      _TradeFilter.holding => 'Holding',
      _TradeFilter.sold => 'Sold',
    };

    final emptyFilterMessage = switch (_filter) {
      _TradeFilter.sold => 'Nothing sold yet.',
      _TradeFilter.holding =>
        person == null
            ? 'You are not holding any shares.'
            : '${person.name} is not holding any shares.',
      _TradeFilter.all =>
        person == null ? '' : 'No trades recorded for ${person.name}.',
    };

    return Scaffold(
      backgroundColor: context.appBg,
      appBar: AppHeader(storage: widget.storage),
      body: CustomScrollView(
        slivers: [
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
            sliver: SliverList(
              delegate: SliverChildListDelegate([
                PageTitle(
                  title: 'Portfolio',
                  subtitle: "Shares you hold and profit you've made.",
                  trailing: IconButton(
                    tooltip: 'Share calculator',
                    onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => const ShareCalculatorScreen(),
                      ),
                    ),
                    icon: Icon(
                      Icons.calculate_outlined,
                      color: context.appAccent,
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                SegmentedTabs(
                  labels: const ['My trades', 'MeroShare'],
                  selectedIndex: _tab,
                  onChanged: (i) => setState(() => _tab = i),
                ),
                const SizedBox(height: 14),
                if (people.length > 1 &&
                    (_tab == 1 || _trades.isNotEmpty)) ...[
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        _FilterChip(
                          label: 'Everyone',
                          selected: person == null,
                          onTap: () => setState(() => _personId = null),
                        ),
                        for (final a in people) ...[
                          const SizedBox(width: 8),
                          _FilterChip(
                            label: a.name,
                            selected: person?.id == a.id,
                            onTap: () => setState(() => _personId = a.id),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 14),
                ],
                if (_tab == 1)
                  HoldingsPanel(
                    storage: widget.storage,
                    sync: _holdingsSync,
                    accountId: person?.id,
                  )
                else if (_trades.isEmpty)
                  _EmptyPortfolio(onAdd: _addTrade)
                else ...[
                  _PortfolioSummaryCard(
                    realizedProfit: summary.realizedProfit,
                    totalInvested: totalInvested,
                    realizedRoiPercent: summary.realizedRoiPercent,
                    hasSold: hasSold,
                  ),
                  const SizedBox(height: 14),
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        _FilterChip(
                          label: 'All ${trades.length}',
                          selected: _filter == _TradeFilter.all,
                          onTap: () =>
                              setState(() => _filter = _TradeFilter.all),
                        ),
                        const SizedBox(width: 8),
                        _FilterChip(
                          label: 'Holding $holdings',
                          selected: _filter == _TradeFilter.holding,
                          onTap: () =>
                              setState(() => _filter = _TradeFilter.holding),
                        ),
                        const SizedBox(width: 8),
                        _FilterChip(
                          label: 'Sold $soldCount',
                          selected: _filter == _TradeFilter.sold,
                          onTap: () =>
                              setState(() => _filter = _TradeFilter.sold),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 14),
                  SectionHeader(
                    title: sectionTitle,
                    trailing: TextButton(
                      onPressed: () =>
                          setState(() => _newestFirst = !_newestFirst),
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
                          Text(_newestFirst ? 'Newest first' : 'Oldest first'),
                          const SizedBox(width: 2),
                          Icon(
                            _newestFirst
                                ? Icons.keyboard_arrow_down_rounded
                                : Icons.keyboard_arrow_up_rounded,
                            size: 18,
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  if (visibleTrades.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 20),
                      child: Text(
                        emptyFilterMessage,
                        style: TextStyle(
                          fontSize: 13,
                          color: context.appInkMuted,
                        ),
                      ),
                    )
                  else
                    ...visibleTrades.map(
                      (t) => Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: _TradeCard(
                          trade: t,
                          onMarkSold: () => _markSold(t),
                          onDelete: () => _delete(t),
                        ),
                      ),
                    ),
                  const SizedBox(height: 6),
                  _AddTradePromptCard(onAdd: _addTrade),
                ],
                SizedBox(height: 28 + bottomPad),
              ]),
            ),
          ),
        ],
      ),
    );
  }
}

// ── Portfolio summary card ────────────────────────────────────────────────────
class _PortfolioSummaryCard extends StatelessWidget {
  final double realizedProfit;
  final double totalInvested;
  final double realizedRoiPercent;
  final bool hasSold;

  const _PortfolioSummaryCard({
    required this.realizedProfit,
    required this.totalInvested,
    required this.realizedRoiPercent,
    required this.hasSold,
  });

  @override
  Widget build(BuildContext context) {
    final profitColor = realizedProfit > 0
        ? context.appSuccess
        : realizedProfit < 0
        ? context.appError
        : context.appInk;
    final roiColor = !hasSold
        ? context.appInkMuted
        : realizedRoiPercent > 0
        ? context.appSuccess
        : realizedRoiPercent < 0
        ? context.appError
        : context.appInk;

    return SurfaceCard(
      radius: 18,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 16),
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: _SummaryMetric(
                value: _formatRs(realizedProfit),
                valueColor: profitColor,
                label: 'Profit',
              ),
            ),
            VerticalDivider(width: 17, thickness: 1, color: context.appBorder),
            Expanded(
              child: _SummaryMetric(
                value: _formatRs(totalInvested),
                valueColor: context.appInk,
                label: 'Invested',
              ),
            ),
            VerticalDivider(width: 17, thickness: 1, color: context.appBorder),
            Expanded(
              child: _SummaryMetric(
                value: hasSold ? _formatSignedPct(realizedRoiPercent) : '—',
                valueColor: roiColor,
                label: 'Return on sold',
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SummaryMetric extends StatelessWidget {
  final String value;
  final Color valueColor;
  final String label;

  const _SummaryMetric({
    required this.value,
    required this.valueColor,
    required this.label,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisAlignment: MainAxisAlignment.center,
      mainAxisSize: MainAxisSize.min,
      children: [
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text(
            value,
            maxLines: 1,
            style: TextStyle(
              fontSize: 17,
              fontWeight: FontWeight.w600,
              color: valueColor,
              height: 1.2,
            ),
          ),
        ),
        const SizedBox(height: 4),
        Text(
          label,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 12,
            color: context.appInkMuted,
            height: 1.25,
          ),
        ),
      ],
    );
  }
}

// ── Filter chip ───────────────────────────────────────────────────────────────
class _FilterChip extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _FilterChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(13);
    return Semantics(
      button: true,
      selected: selected,
      child: Material(
        color: selected ? context.appButton : context.appSurface,
        borderRadius: radius,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          borderRadius: radius,
          child: Container(
            constraints: const BoxConstraints(minHeight: 44),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              borderRadius: radius,
              border: selected ? null : Border.all(color: context.appBorder),
            ),
            alignment: Alignment.center,
            child: Text(
              label,
              maxLines: 1,
              style: TextStyle(
                fontSize: 13,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                color: selected ? context.appOnButton : context.appInkMuted,
                height: 1.1,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ── Trade card ────────────────────────────────────────────────────────────────
class _TradeCard extends StatelessWidget {
  final AllotedTrade trade;
  final VoidCallback onMarkSold;
  final VoidCallback onDelete;

  const _TradeCard({
    required this.trade,
    required this.onMarkSold,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final soldPrice = trade.soldPrice;
    final rev = trade.revenue;
    final hasSale = trade.sold && soldPrice != null && rev != null;
    final unitsLabel =
        '${_portfolioIntFmt.format(trade.sharesAllotted)} '
        '${trade.sharesAllotted == 1 ? 'unit' : 'units'}';
    final accountName = trade.accountName.trim();
    final unitsPart = trade.sold ? 'Sold $unitsLabel' : unitsLabel;
    final subtitleText = accountName.isEmpty
        ? unitsPart
        : '$unitsPart • $accountName';

    final String rightValue;
    final Color rightValueColor;
    final String rightLabel;
    if (hasSale) {
      rightValue = _formatRs(rev, showPlus: true);
      rightValueColor = rev > 0
          ? context.appSuccess
          : rev < 0
          ? context.appError
          : context.appInk;
      rightLabel = rev < 0 ? 'Loss' : 'Profit';
    } else {
      rightValue = _formatRs(trade.investedAmount);
      rightValueColor = context.appInk;
      rightLabel = trade.sold ? 'Sold' : 'Holding';
    }

    final issuePriceText = _formatRs(trade.issuePrice);
    final dateText = _portfolioDateFmt.format(trade.allotedDate);
    final holdingInfo = '$issuePriceText per unit • $dateText';
    final soldInfo = hasSale
        ? 'Bought at $issuePriceText • Sold at ${_formatRs(soldPrice)} • ${_formatSignedPct(trade.returnPct ?? 0)}'
        : 'Bought at $issuePriceText • $dateText';

    return Dismissible(
      key: ValueKey('trade_${trade.id}'),
      direction: DismissDirection.endToStart,
      background: Container(
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: 18),
        decoration: BoxDecoration(
          color: context.appErrorLight,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: context.appError.withValues(alpha: 0.2),
          ),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            Text(
              'Delete',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: context.appError,
              ),
            ),
            const SizedBox(width: 6),
            Icon(
              Icons.delete_outline_rounded,
              color: context.appError,
              size: 20,
            ),
          ],
        ),
      ),
      onDismissed: (_) => onDelete(),
      child: SurfaceCard(
        radius: 16,
        padding: EdgeInsets.zero,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 14, 14, 12),
              child: Row(
                children: [
                  SymbolTile(
                    text: issueSymbol(trade.symbol, trade.companyName),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          trade.companyName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: context.appInk,
                            height: 1.25,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          subtitleText,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            color: context.appInkMuted,
                            height: 1.3,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 112),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerRight,
                          child: Text(
                            rightValue,
                            maxLines: 1,
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                              color: rightValueColor,
                              height: 1.25,
                            ),
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          rightLabel,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            color: context.appInkMuted,
                            height: 1.3,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 14),
              child: FlatDivider(),
            ),
            if (!trade.sold)
              _HoldingFooter(
                infoText: holdingInfo,
                onMarkSold: onMarkSold,
                onDelete: onDelete,
              )
            else
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 2, 4, 2),
                child: Row(
                  children: [
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        child: Text(
                          soldInfo,
                          style: TextStyle(
                            fontSize: 12,
                            color: context.appInkMuted,
                            height: 1.3,
                          ),
                        ),
                      ),
                    ),
                    _TradeOverflowMenu(onDelete: onDelete),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _HoldingFooter extends StatelessWidget {
  final String infoText;
  final VoidCallback onMarkSold;
  final VoidCallback onDelete;

  const _HoldingFooter({
    required this.infoText,
    required this.onMarkSold,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final markSoldButton = TextButton(
      onPressed: onMarkSold,
      style: TextButton.styleFrom(
        foregroundColor: context.appAccent,
        minimumSize: const Size(44, 44),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      child: const Text('Mark as sold'),
    );
    final overflowMenu = _TradeOverflowMenu(onDelete: onDelete);

    return LayoutBuilder(
      builder: (context, constraints) {
        final textScale = MediaQuery.textScalerOf(context).scale(1.0);
        final stacked = textScale > 1.25 && constraints.maxWidth < 300;
        if (stacked) {
          return Padding(
            padding: const EdgeInsets.fromLTRB(14, 8, 4, 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.only(right: 10),
                  child: Text(
                    infoText,
                    style: TextStyle(
                      fontSize: 12,
                      color: context.appInkMuted,
                      height: 1.3,
                    ),
                  ),
                ),
                const SizedBox(height: 2),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    Flexible(child: markSoldButton),
                    overflowMenu,
                  ],
                ),
              ],
            ),
          );
        }
        return Padding(
          padding: const EdgeInsets.fromLTRB(14, 2, 4, 2),
          child: Row(
            children: [
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Text(
                    infoText,
                    style: TextStyle(
                      fontSize: 12,
                      color: context.appInkMuted,
                      height: 1.3,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 4),
              markSoldButton,
              overflowMenu,
            ],
          ),
        );
      },
    );
  }
}

class _TradeOverflowMenu extends StatelessWidget {
  final VoidCallback onDelete;

  const _TradeOverflowMenu({required this.onDelete});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 44,
      height: 44,
      child: PopupMenuButton<String>(
        tooltip: 'More options',
        padding: EdgeInsets.zero,
        color: context.appSurface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: context.appBorder),
        ),
        icon: Icon(
          Icons.more_vert_rounded,
          size: 18,
          color: context.appInkMuted,
        ),
        onSelected: (value) {
          if (value == 'delete') onDelete();
        },
        itemBuilder: (menuContext) => [
          PopupMenuItem<String>(
            value: 'delete',
            child: Row(
              children: [
                Icon(
                  Icons.delete_outline_rounded,
                  size: 18,
                  color: menuContext.appError,
                ),
                const SizedBox(width: 8),
                Text(
                  'Delete',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    color: menuContext.appError,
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

// ── Bottom add trade soft card ────────────────────────────────────────────────
class _AddTradePromptCard extends StatelessWidget {
  final VoidCallback onAdd;

  const _AddTradePromptCard({required this.onAdd});

  @override
  Widget build(BuildContext context) {
    final textBlock = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          'Sold some shares?',
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w600,
            color: context.appInk,
            height: 1.25,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          'Record it to see your profit.',
          style: TextStyle(
            fontSize: 12,
            color: context.appInkMuted,
            height: 1.3,
          ),
        ),
      ],
    );

    final addButton = ElevatedButton.icon(
      onPressed: onAdd,
      icon: const Icon(Icons.add_rounded, size: 18),
      label: const Text('Add trade'),
      style: ElevatedButton.styleFrom(
        backgroundColor: context.appButton,
        foregroundColor: context.appOnButton,
        elevation: 0,
        shadowColor: Colors.transparent,
        minimumSize: const Size(44, 44),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
        ),
        textStyle: AppTheme.sans(fontSize: 13, fontWeight: FontWeight.w600),
      ),
    );

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: context.appSurfaceAlt,
        borderRadius: BorderRadius.circular(18),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final textScale = MediaQuery.textScalerOf(context).scale(1.0);
          final stacked =
              constraints.maxWidth < 280 ||
              (textScale > 1.15 && constraints.maxWidth < 340);
          if (stacked) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                textBlock,
                const SizedBox(height: 12),
                addButton,
              ],
            );
          }
          return Row(
            children: [
              Expanded(child: textBlock),
              const SizedBox(width: 12),
              addButton,
            ],
          );
        },
      ),
    );
  }
}

class _EmptyPortfolio extends StatelessWidget {
  final VoidCallback onAdd;
  const _EmptyPortfolio({required this.onAdd});

  @override
  Widget build(BuildContext context) {
    return SurfaceCard(
      radius: 18,
      child: EmptyState(
        icon: Icons.bar_chart_rounded,
        title: 'No trades recorded',
        subtitle: 'Add allotted IPOs to track your returns.',
        action: ElevatedButton.icon(
          onPressed: onAdd,
          icon: const Icon(Icons.add_rounded, size: 18),
          label: const Text('Add trade'),
        ),
      ),
    );
  }
}

// ── Add trade sheet ───────────────────────────────────────────────────────────
class _TradeFormSheet extends StatefulWidget {
  final StorageService storage;
  final VoidCallback onSaved;
  const _TradeFormSheet({required this.storage, required this.onSaved});

  @override
  State<_TradeFormSheet> createState() => _TradeFormSheetState();
}

class _TradeFormSheetState extends State<_TradeFormSheet> {
  final _formKey = GlobalKey<FormState>();
  final _companyKey = GlobalKey<FormFieldState<String>>();
  final _symbolKey = GlobalKey<FormFieldState<String>>();
  final _sharesKey = GlobalKey<FormFieldState<String>>();
  final _priceKey = GlobalKey<FormFieldState<String>>();
  final _dateKey = GlobalKey();
  final _company = TextEditingController();
  final _symbol = TextEditingController();
  final _shares = TextEditingController();
  final _price = TextEditingController();
  final _companyFocus = FocusNode();
  final _symbolFocus = FocusNode();
  final _sharesFocus = FocusNode();
  final _priceFocus = FocusNode();
  late final List<Account> _accounts;
  String _accountId = '';
  String _accountName = '';
  String _ipoType = 'IPO';
  DateTime? _date;
  bool _autoValidate = false;
  bool _dateError = false;
  bool _saving = false;
  String? _error;

  static const _typeLabels = <String, String>{
    'IPO': 'IPO',
    'FPO': 'FPO',
    'RIGHT': 'Right share',
    'DEBENTURE': 'Debenture',
    'MUTUAL_FUND': 'Mutual fund',
  };

  @override
  void initState() {
    super.initState();
    _accounts = widget.storage.getAccounts();
    if (_accounts.length == 1) {
      _accountId = _accounts.first.id;
      _accountName = _accounts.first.name;
    }
  }

  @override
  void dispose() {
    _company.dispose();
    _symbol.dispose();
    _shares.dispose();
    _price.dispose();
    _companyFocus.dispose();
    _symbolFocus.dispose();
    _sharesFocus.dispose();
    _priceFocus.dispose();
    super.dispose();
  }

  (BuildContext?, FocusNode?) _firstInvalidTarget(
    Set<FormFieldState<dynamic>> invalid,
  ) {
    final ordered = [
      (_companyKey, _companyFocus),
      (_symbolKey, _symbolFocus),
      (_sharesKey, _sharesFocus),
      (_priceKey, _priceFocus),
    ];
    for (final (key, focus) in ordered) {
      final state = key.currentState;
      if (state != null && invalid.contains(state)) {
        return (state.context, focus);
      }
    }
    if (invalid.isNotEmpty) {
      return (invalid.first.context, null);
    }
    return (_dateKey.currentContext, null);
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() {
      _autoValidate = true;
      _dateError = _date == null;
      _error = null;
    });
    final invalid = _formKey.currentState!.validateGranularly();
    final selectedDate = _date;
    if (invalid.isNotEmpty || selectedDate == null) {
      HapticFeedback.lightImpact();
      final (targetContext, targetFocus) = _firstInvalidTarget(invalid);
      if (targetFocus != null) {
        targetFocus.requestFocus();
      } else {
        FocusManager.instance.primaryFocus?.unfocus();
      }
      if (targetContext != null) {
        unawaited(
          Scrollable.ensureVisible(
            targetContext,
            alignment: 0.2,
            duration: const Duration(milliseconds: 250),
            curve: Curves.easeOut,
          ),
        );
      }
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    final trade = AllotedTrade(
      id: const Uuid().v4(),
      accountId: _accountId,
      accountName: _accountName,
      ipoId: const Uuid().v4(),
      companyName: _company.text.trim(),
      symbol: _symbol.text.trim().toUpperCase(),
      ipoType: _ipoType,
      sharesAllotted: int.parse(_shares.text.trim()),
      issuePrice: double.parse(_price.text.trim()),
      allotedDate: selectedDate,
    );
    var saved = false;
    try {
      await widget.storage.saveTrade(trade);
      saved = true;
    } catch (_) {
      if (mounted) {
        setState(() => _error = 'Could not save. Try again.');
      }
    } finally {
      if (mounted) {
        setState(() => _saving = false);
      }
    }
    if (!saved || !mounted) return;
    widget.onSaved();
    Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final vi = MediaQuery.viewInsetsOf(context).bottom;
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    final selectedDate = _date;
    final dateText = selectedDate == null
        ? 'Choose date'
        : _portfolioDateFmt.format(selectedDate);
    return Container(
      decoration: BoxDecoration(
        color: context.appSurface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
      ),
      padding: EdgeInsets.fromLTRB(
        20,
        0,
        20,
        20 + (vi > 0 ? vi : bottomInset),
      ),
      child: Form(
        key: _formKey,
        autovalidateMode: _autoValidate
            ? AutovalidateMode.onUserInteraction
            : AutovalidateMode.disabled,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const BottomSheetHandle(),
              Row(
                children: [
                  Container(
                    width: 38,
                    height: 38,
                    decoration: BoxDecoration(
                      color: context.appSurfaceAlt,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(
                      Icons.add_rounded,
                      size: 20,
                      color: context.appAccent,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Add Allotted Trade',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w600,
                        color: context.appInk,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 20),

              _SheetField(
                fieldKey: _companyKey,
                focusNode: _companyFocus,
                label: 'Company Name',
                ctrl: _company,
                cap: TextCapitalization.words,
                textInputAction: TextInputAction.next,
                validator: (v) =>
                    (v ?? '').trim().isEmpty ? 'Required' : null,
              ),
              const SizedBox(height: 14),

              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: _SheetField(
                      fieldKey: _symbolKey,
                      focusNode: _symbolFocus,
                      label: 'Symbol',
                      ctrl: _symbol,
                      hint: 'e.g. HPL',
                      cap: TextCapitalization.characters,
                      textInputAction: TextInputAction.next,
                      validator: (v) =>
                          (v ?? '').trim().isEmpty ? 'Required' : null,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const _FieldLabel(text: 'Type'),
                        const SizedBox(height: 6),
                        DropdownButtonFormField<String>(
                          initialValue: _ipoType,
                          isExpanded: true,
                          dropdownColor: context.appSurface,
                          borderRadius: BorderRadius.circular(14),
                          decoration: const InputDecoration(
                            contentPadding: EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 14,
                            ),
                          ),
                          items: _typeLabels.entries
                              .map(
                                (e) => DropdownMenuItem(
                                  value: e.key,
                                  child: Text(
                                    e.value,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 13,
                                      color: context.appInk,
                                    ),
                                  ),
                                ),
                              )
                              .toList(),
                          onChanged: (v) =>
                              setState(() => _ipoType = v ?? 'IPO'),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),

              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: _SheetField(
                      fieldKey: _sharesKey,
                      focusNode: _sharesFocus,
                      label: 'Shares',
                      ctrl: _shares,
                      type: TextInputType.number,
                      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                      textInputAction: TextInputAction.next,
                      validator: (v) {
                        final parsed = int.tryParse((v ?? '').trim());
                        if (parsed == null || parsed <= 0) {
                          return 'Enter a whole number above 0';
                        }
                        return null;
                      },
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: _SheetField(
                      fieldKey: _priceKey,
                      focusNode: _priceFocus,
                      label: 'Issue Price (Rs.)',
                      ctrl: _price,
                      type: const TextInputType.numberWithOptions(decimal: true),
                      inputFormatters: [
                        FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
                      ],
                      textInputAction: TextInputAction.next,
                      validator: (v) {
                        final parsed = double.tryParse((v ?? '').trim());
                        if (parsed == null || !parsed.isFinite || parsed <= 0) {
                          return 'Enter a price above 0';
                        }
                        return null;
                      },
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),

              if (_accounts.isNotEmpty) ...[
                // Account selector
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const _FieldLabel(text: 'Account (optional)'),
                    const SizedBox(height: 6),
                    DropdownButtonFormField<String>(
                      initialValue: _accountId,
                      isExpanded: true,
                      dropdownColor: context.appSurface,
                      borderRadius: BorderRadius.circular(14),
                      items: [
                        DropdownMenuItem(
                          value: '',
                          child: Text(
                            'No account',
                            style: TextStyle(
                              fontSize: 14,
                              color: context.appInkMuted,
                            ),
                          ),
                        ),
                        ..._accounts.map(
                          (a) => DropdownMenuItem(
                            value: a.id,
                            child: Text(
                              a.name,
                              style: TextStyle(
                                fontSize: 14,
                                color: context.appInk,
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ),
                      ],
                      onChanged: (v) {
                        if (v == null || v.isEmpty) {
                          setState(() {
                            _accountId = '';
                            _accountName = '';
                          });
                          return;
                        }
                        final a = _accounts.firstWhere((x) => x.id == v);
                        setState(() {
                          _accountId = a.id;
                          _accountName = a.name;
                        });
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 14),
              ],

              // Date picker
              Column(
                key: _dateKey,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const _FieldLabel(text: 'Allotment Date'),
                  const SizedBox(height: 6),
                  _DateSelectorTile(
                    dateText: dateText,
                    isPlaceholder: selectedDate == null,
                    errorText: (_dateError && selectedDate == null)
                        ? 'Choose the allotment date'
                        : null,
                    onTap: () async {
                      final now = DateTime.now();
                      final d = await _pickThemedDate(
                        context,
                        initialDate: _date ?? now,
                        firstDate: DateTime(2010),
                        lastDate: now,
                      );
                      if (d != null && mounted) {
                        setState(() {
                          _date = d;
                          _dateError = false;
                        });
                      }
                    },
                  ),
                ],
              ),
              const SizedBox(height: 24),

              if (_error != null) ...[
                Text(
                  _error!,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w500,
                    color: context.appError,
                  ),
                ),
                const SizedBox(height: 10),
              ],

              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  onPressed: _saving ? null : _save,
                  style: ElevatedButton.styleFrom(
                    minimumSize: const Size.fromHeight(50),
                  ),
                  child: _saving
                      ? AppSpinner(size: 18, color: context.appOnButton)
                      : const Text('Save Trade'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ── Sell sheet ────────────────────────────────────────────────────────────────
class _SellSheet extends StatefulWidget {
  final AllotedTrade trade;
  final StorageService storage;
  final VoidCallback onSaved;
  const _SellSheet({
    required this.trade,
    required this.storage,
    required this.onSaved,
  });

  @override
  State<_SellSheet> createState() => _SellSheetState();
}

class _SellSheetState extends State<_SellSheet> {
  final _priceCtrl = TextEditingController();
  DateTime _soldDate = DateTime.now();
  bool _saving = false;
  String? _priceError;
  String? _saveError;

  @override
  void dispose() {
    _priceCtrl.dispose();
    super.dispose();
  }

  double? _validPrice() {
    final parsed = double.tryParse(_priceCtrl.text.trim());
    if (parsed == null || !parsed.isFinite || parsed <= 0) return null;
    return parsed;
  }

  Future<void> _save() async {
    if (_saving) return;
    final parsed = _validPrice();
    if (parsed == null) {
      setState(() => _priceError = 'Enter a price above 0');
      return;
    }
    setState(() {
      _saving = true;
      _saveError = null;
    });
    final updated = widget.trade.copyWith(
      sold: true,
      soldPrice: parsed,
      soldDate: _soldDate,
    );
    var saved = false;
    try {
      await widget.storage.saveTrade(updated);
      saved = true;
    } catch (_) {
      if (mounted) {
        setState(() => _saveError = 'Could not save. Try again.');
      }
    } finally {
      if (mounted) {
        setState(() => _saving = false);
      }
    }
    if (!saved || !mounted) return;
    widget.onSaved();
    Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    final vi = MediaQuery.viewInsetsOf(context).bottom;
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    final parsed = _validPrice();
    final hasPreview = parsed != null;
    final effectivePrice = parsed ?? widget.trade.issuePrice;
    final rev =
        (effectivePrice - widget.trade.issuePrice) *
        widget.trade.sharesAllotted;
    final pct = widget.trade.issuePrice <= 0
        ? 0.0
        : ((effectivePrice - widget.trade.issuePrice) /
                  widget.trade.issuePrice) *
              100;
    final isPos = rev >= 0;
    final symbol = widget.trade.symbol;
    final unitsText =
        '${_portfolioIntFmt.format(widget.trade.sharesAllotted)} '
        '${widget.trade.sharesAllotted == 1 ? 'unit' : 'units'}';
    final issueText = _formatRs(widget.trade.issuePrice);
    final soldDateText = _portfolioDateFmt.format(_soldDate);
    final revText = _formatRs(rev, showPlus: true);
    final pctText = '${_formatSignedPct(pct)} return';

    return Container(
      decoration: BoxDecoration(
        color: context.appSurface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
      ),
      padding: EdgeInsets.fromLTRB(
        20,
        0,
        20,
        20 + (vi > 0 ? vi : bottomInset),
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const BottomSheetHandle(),
            Row(
              children: [
                Container(
                  width: 38,
                  height: 38,
                  decoration: BoxDecoration(
                    color: context.appSuccessLight,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(
                    Icons.sell_outlined,
                    size: 19,
                    color: context.appSuccess,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Mark as sold',
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w600,
                          color: context.appInk,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '$symbol • $unitsText • Issue $issueText',
                        style: TextStyle(
                          fontSize: 13,
                          color: context.appInkMuted,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 20),

            const _FieldLabel(text: 'Sold Price (Rs. per share)'),
            const SizedBox(height: 6),
            TextField(
              controller: _priceCtrl,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              inputFormatters: [
                FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
              ],
              onChanged: (_) => setState(() {
                if (_priceError != null && _validPrice() != null) {
                  _priceError = null;
                }
              }),
              style: TextStyle(fontSize: 14, color: context.appInk),
              decoration: InputDecoration(
                hintText: 'e.g. 350',
                errorText: _priceError,
              ),
            ),
            const SizedBox(height: 12),

            // Live preview
            if (hasPreview) ...[
              AnimatedContainer(
                duration: const Duration(milliseconds: 250),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: isPos
                      ? context.appSuccessLight
                      : context.appErrorLight,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: (isPos ? context.appSuccess : context.appError)
                        .withValues(alpha: 0.2),
                  ),
                ),
                child: Row(
                  children: [
                    Icon(
                      isPos
                          ? Icons.arrow_upward_rounded
                          : Icons.arrow_downward_rounded,
                      size: 16,
                      color: isPos ? context.appSuccess : context.appError,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '$revText • $pctText',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: isPos ? context.appSuccess : context.appError,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
            ],

            // Sell date
            const _FieldLabel(text: 'Sold Date'),
            const SizedBox(height: 6),
            _DateSelectorTile(
              dateText: soldDateText,
              onTap: () async {
                final now = DateTime.now();
                final first = widget.trade.allotedDate.isAfter(now)
                    ? now
                    : widget.trade.allotedDate;
                final initial = _soldDate.isBefore(first)
                    ? first
                    : (_soldDate.isAfter(now) ? now : _soldDate);
                final d = await _pickThemedDate(
                  context,
                  initialDate: initial,
                  firstDate: first,
                  lastDate: now,
                );
                if (d != null && mounted) {
                  setState(() => _soldDate = d);
                }
              },
            ),
            const SizedBox(height: 24),

            if (_saveError != null) ...[
              Text(
                _saveError!,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w500,
                  color: context.appError,
                ),
              ),
              const SizedBox(height: 10),
            ],

            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                onPressed: _saving ? null : _save,
                style: ElevatedButton.styleFrom(
                  minimumSize: const Size.fromHeight(50),
                ),
                child: _saving
                    ? AppSpinner(size: 18, color: context.appOnButton)
                    : const Text('Save'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _DateSelectorTile extends StatelessWidget {
  final String dateText;
  final bool isPlaceholder;
  final String? errorText;
  final VoidCallback onTap;
  const _DateSelectorTile({
    required this.dateText,
    this.isPlaceholder = false,
    this.errorText,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(14);
    final err = errorText;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          button: true,
          child: Material(
            color: context.appSurface,
            borderRadius: radius,
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: onTap,
              borderRadius: radius,
              child: Container(
                constraints: const BoxConstraints(minHeight: 48),
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 14,
                ),
                decoration: BoxDecoration(
                  borderRadius: radius,
                  border: Border.all(
                    color: err != null
                        ? context.appError
                        : context.appControlOutline,
                  ),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.calendar_today_outlined,
                      size: 16,
                      color: context.appInkMuted,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        dateText,
                        style: TextStyle(
                          fontSize: 14,
                          color: isPlaceholder
                              ? context.appInkMuted
                              : context.appInk,
                        ),
                      ),
                    ),
                    Icon(
                      Icons.chevron_right_rounded,
                      size: 18,
                      color: context.appInkLight,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        if (err != null) ...[
          const SizedBox(height: 6),
          Padding(
            padding: const EdgeInsets.only(left: 12),
            child: Text(
              err,
              style: TextStyle(fontSize: 12, color: context.appError),
            ),
          ),
        ],
      ],
    );
  }
}

class _FieldLabel extends StatelessWidget {
  final String text;
  const _FieldLabel({required this.text});

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      style: TextStyle(
        fontSize: 12.5,
        fontWeight: FontWeight.w600,
        color: context.appInk,
      ),
    );
  }
}

class _SheetField extends StatelessWidget {
  final Key? fieldKey;
  final FocusNode? focusNode;
  final String label;
  final TextEditingController ctrl;
  final String? hint;
  final TextInputType? type;
  final TextCapitalization cap;
  final List<TextInputFormatter>? inputFormatters;
  final TextInputAction? textInputAction;
  final String? Function(String?)? validator;
  const _SheetField({
    this.fieldKey,
    this.focusNode,
    required this.label,
    required this.ctrl,
    this.hint,
    this.type,
    this.cap = TextCapitalization.none,
    this.inputFormatters,
    this.textInputAction,
    this.validator,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _FieldLabel(text: label),
        const SizedBox(height: 6),
        TextFormField(
          key: fieldKey,
          focusNode: focusNode,
          controller: ctrl,
          keyboardType: type,
          textCapitalization: cap,
          inputFormatters: inputFormatters,
          textInputAction: textInputAction,
          style: TextStyle(fontSize: 14, color: context.appInk),
          validator: validator,
          decoration: InputDecoration(
            hintText: hint,
            errorMaxLines: 2,
          ),
        ),
      ],
    );
  }
}

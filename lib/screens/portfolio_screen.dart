import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';
import '../models/portfolio.dart';
import '../services/storage_service.dart';
import '../theme/app_theme.dart';
import '../utils/portfolio_math.dart';
import '../widgets/shared_widgets.dart';

final NumberFormat _portfolioIntFmt = NumberFormat('#,##0', 'en_US');
final DateFormat _portfolioDateFmt = DateFormat('MMM d, yyyy');

class PortfolioScreen extends StatefulWidget {
  final StorageService storage;
  const PortfolioScreen({super.key, required this.storage});

  @override
  State<PortfolioScreen> createState() => _PortfolioScreenState();
}

class _PortfolioScreenState extends State<PortfolioScreen> {
  List<AllotedTrade> _trades = [];

  @override
  void initState() {
    super.initState();
    widget.storage.addListener(_onStorageChanged);
    _reload();
  }

  @override
  void dispose() {
    widget.storage.removeListener(_onStorageChanged);
    super.dispose();
  }

  void _onStorageChanged() {
    if (!mounted) return;
    _reload();
  }

  void _reload() => setState(() => _trades = widget.storage.getTrades());

  Future<void> _addTrade() async {
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) =>
          _TradeFormSheet(storage: widget.storage, onSaved: _reload),
    );
  }

  Future<void> _markSold(AllotedTrade trade) async {
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) =>
          _SellSheet(trade: trade, storage: widget.storage, onSaved: _reload),
    );
  }

  Future<void> _delete(AllotedTrade t) async {
    await widget.storage.deleteTrade(t.id);
    if (!mounted) return;
    _reload();
    HapticFeedback.mediumImpact();
    final symbol = t.symbol;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('$symbol removed'),
        action: SnackBarAction(
          label: 'Undo',
          textColor: Colors.white,
          onPressed: () async {
            await widget.storage.saveTrade(t);
            if (mounted) _reload();
          },
        ),
      ),
    );
  }

  double get _avgReturn {
    final sold = _trades.where((t) => t.sold && t.returnPct != null).toList();
    if (sold.isEmpty) return 0;
    return sold.fold(0.0, (s, t) => s + t.returnPct!) / sold.length;
  }

  @override
  Widget build(BuildContext context) {
    final fmt = _portfolioIntFmt;
    final summary = summarizePortfolio(_trades);
    final holdings = summary.totalTradeCount - summary.soldTradeCount;
    final hasSold = summary.soldTradeCount > 0;
    final avgReturn = _avgReturn;

    return Scaffold(
      backgroundColor: context.appBg,
      appBar: AppBar(
        title: const Text('Portfolio'),
        leading: IconButton(
          icon: Icon(Icons.arrow_back_rounded, color: context.appInk),
          onPressed: () => Navigator.pop(context),
        ),
        actions: [
          TextButton.icon(
            onPressed: _addTrade,
            icon: const Icon(Icons.add_rounded, size: 18),
            label: const Text('Add'),
            style: TextButton.styleFrom(foregroundColor: context.appAccent),
          ),
        ],
      ),
      body: CustomScrollView(
        slivers: [
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            sliver: SliverList(
              delegate: SliverChildListDelegate([
                // ── Hero realized P&L ────────────────────────────────────
                _PortfolioHeroCard(
                  realizedProfit: summary.realizedProfit,
                  roiPercent: summary.realizedRoiPercent,
                  soldCount: summary.soldTradeCount,
                  totalCount: summary.totalTradeCount,
                  fmt: fmt,
                ),
                const SizedBox(height: 12),

                // ── Metric tiles ─────────────────────────────────────────
                Row(
                  children: [
                    Expanded(
                      child: _SummaryCard(
                        label: 'Invested',
                        value: 'Rs. ${fmt.format(summary.unrealizedInvested)}',
                        sub: '$holdings holding',
                        icon: Icons.account_balance_wallet_outlined,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: _SummaryCard(
                        label: 'Total Allotted',
                        value: '${summary.totalTradeCount} IPOs',
                        sub: 'across all accounts',
                        icon: Icons.checklist_rounded,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: _SummaryCard(
                        label: 'Avg Return',
                        value: hasSold ? '${avgReturn.toStringAsFixed(1)}%' : '—',
                        valueColor: hasSold
                            ? (avgReturn >= 0
                                  ? context.appSuccess
                                  : context.appError)
                            : null,
                        sub: 'on sold IPOs',
                        icon: Icons.percent_rounded,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: _SummaryCard(
                        label: 'Sold',
                        value: '${summary.soldTradeCount}',
                        sub: 'closed trades',
                        icon: Icons.task_alt_rounded,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 24),

                if (_trades.isEmpty)
                  _EmptyPortfolio(onAdd: _addTrade)
                else ...[
                  SectionHeader(
                    title: 'Trade History',
                    trailing: Text(
                      '${_trades.length} records',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                        color: context.appInkMuted,
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  ..._trades.map(
                    (t) => Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: _TradeCard(
                        trade: t,
                        onMarkSold: () => _markSold(t),
                        onDelete: () => _delete(t),
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 80),
              ]),
            ),
          ),
        ],
      ),
    );
  }
}

// ── Hero realized P&L card ────────────────────────────────────────────────────
class _PortfolioHeroCard extends StatelessWidget {
  final double realizedProfit;
  final double roiPercent;
  final int soldCount;
  final int totalCount;
  final NumberFormat fmt;
  const _PortfolioHeroCard({
    required this.realizedProfit,
    required this.roiPercent,
    required this.soldCount,
    required this.totalCount,
    required this.fmt,
  });

  @override
  Widget build(BuildContext context) {
    final holdings = totalCount - soldCount;
    final hasSold = soldCount > 0;
    final profitColor = realizedProfit > 0
        ? context.appSuccess
        : realizedProfit < 0
        ? context.appError
        : context.appInk;
    final roiType = roiPercent > 0
        ? StatusType.success
        : roiPercent < 0
        ? StatusType.error
        : StatusType.neutral;
    final profitText =
        '${realizedProfit < 0 ? '-' : ''}Rs. ${fmt.format(realizedProfit.abs())}';

    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            context.appAccent.withValues(alpha: context.isDark ? 0.22 : 0.12),
            context.appSurface,
          ],
        ),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: context.appBorder),
        boxShadow: context.appCardShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                'REALIZED P&L',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 1.15,
                  color: context.appInkMuted,
                ),
              ),
              const Spacer(),
              Icon(
                Icons.trending_up_rounded,
                size: 16,
                color: context.appAccent,
              ),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            profitText,
            style: TextStyle(
              fontSize: 28,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.6,
              color: profitColor,
              height: 1.1,
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              if (hasSold)
                StatusBadge(
                  label:
                      '${roiPercent >= 0 ? '+' : ''}${roiPercent.toStringAsFixed(1)}% ROI',
                  type: roiType,
                  icon: roiPercent < 0
                      ? Icons.trending_down_rounded
                      : Icons.trending_up_rounded,
                )
              else
                const StatusBadge(
                  label: 'No realized returns yet',
                  type: StatusType.neutral,
                ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  '$soldCount sold · $holdings holding · $totalCount total',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    color: context.appInkMuted,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// ── Summary card ──────────────────────────────────────────────────────────────
class _SummaryCard extends StatelessWidget {
  final String label;
  final String value;
  final String sub;
  final IconData icon;
  final Color? valueColor;
  const _SummaryCard({
    required this.label,
    required this.value,
    required this.sub,
    required this.icon,
    this.valueColor,
  });

  @override
  Widget build(BuildContext context) {
    final tint = valueColor ?? context.appAccent;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: context.appSurface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: context.appBorder),
        boxShadow: context.appCardShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 28,
                height: 28,
                decoration: BoxDecoration(
                  color: tint.withValues(alpha: 0.11),
                  borderRadius: BorderRadius.circular(9),
                ),
                child: Icon(icon, size: 15, color: tint),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  label,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: context.appInkMuted,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            value,
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w800,
              color: valueColor ?? context.appInk,
              height: 1.1,
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 3),
          Text(
            sub,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w500,
              color: context.appInkMuted,
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ],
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
    final fmt = _portfolioIntFmt;
    final dateFmt = _portfolioDateFmt;
    final rev = trade.revenue;
    final returnPct = trade.returnPct;
    final isPos = (rev ?? 0) >= 0;
    final accent = trade.sold ? context.appSuccess : context.appAccent;
    final tintBg = trade.sold
        ? context.appSuccessLight
        : context.appAccentLight;
    final rawSymbol = trade.symbol.trim();
    final badgeText =
        (rawSymbol.length > 4 ? rawSymbol.substring(0, 4) : rawSymbol)
            .toUpperCase();
    final companyName = trade.companyName;
    final accountName = trade.accountName;
    final dateText = dateFmt.format(trade.allotedDate);
    final shares = '${trade.sharesAllotted}';
    final issuePrice = 'Rs. ${fmt.format(trade.issuePrice)}';
    final soldPrice = trade.soldPrice;
    final hasSale = trade.sold && soldPrice != null && rev != null;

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
                fontWeight: FontWeight.w700,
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
          children: [
            // Top row
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 14, 14, 12),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: 44,
                    height: 44,
                    alignment: Alignment.center,
                    padding: const EdgeInsets.all(4),
                    decoration: BoxDecoration(
                      color: tintBg,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: accent.withValues(alpha: 0.14),
                      ),
                    ),
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        badgeText,
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w800,
                          color: accent,
                          letterSpacing: 0.3,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          companyName,
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                            color: context.appInk,
                            height: 1.25,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        const SizedBox(height: 3),
                        Text(
                          '$accountName · $dateText',
                          style: TextStyle(
                            fontSize: 12,
                            color: context.appInkMuted,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  StatusBadge(
                    label: trade.sold ? 'Sold' : 'Holding',
                    type: trade.sold ? StatusType.success : StatusType.info,
                    icon: trade.sold
                        ? Icons.check_circle_rounded
                        : Icons.schedule_rounded,
                  ),
                ],
              ),
            ),
            // Divider
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14),
              child: const FlatDivider(),
            ),
            // Bottom row: numbers
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(
                    child: Wrap(
                      spacing: 16,
                      runSpacing: 8,
                      children: [
                        _Stat(label: 'Shares', value: shares),
                        _Stat(label: 'Issue Price', value: issuePrice),
                        if (hasSale)
                          _Stat(
                            label: 'Sold At',
                            value: 'Rs. ${fmt.format(soldPrice)}',
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  if (hasSale)
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Text(
                          '${isPos ? '+' : '-'}Rs. ${fmt.format(rev.abs())}',
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w800,
                            color: isPos
                                ? context.appSuccess
                                : context.appError,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '${returnPct?.toStringAsFixed(1) ?? '0.0'}% return',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: isPos
                                ? context.appSuccess
                                : context.appError,
                          ),
                        ),
                      ],
                    )
                  else
                    TextButton(
                      onPressed: onMarkSold,
                      style: TextButton.styleFrom(
                        foregroundColor: context.appAccent,
                        backgroundColor: context.appAccentLight,
                        textStyle: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                        ),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 8,
                        ),
                        minimumSize: Size.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                      child: const Text('Mark as Sold'),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Stat extends StatelessWidget {
  final String label;
  final String value;
  const _Stat({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          value,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w700,
            color: context.appInk,
          ),
        ),
        const SizedBox(height: 1),
        Text(
          label,
          style: TextStyle(
            fontSize: 10.5,
            fontWeight: FontWeight.w500,
            color: context.appInkMuted,
          ),
        ),
      ],
    );
  }
}

class _EmptyPortfolio extends StatelessWidget {
  final VoidCallback onAdd;
  const _EmptyPortfolio({required this.onAdd});

  @override
  Widget build(BuildContext context) {
    return SurfaceCard(
      radius: 20,
      child: EmptyState(
        icon: Icons.bar_chart_rounded,
        title: 'No trades recorded',
        subtitle: 'Add allotted IPOs to track your returns.',
        action: ElevatedButton.icon(
          onPressed: onAdd,
          icon: const Icon(Icons.add_rounded, size: 18),
          label: const Text('Add Trade'),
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
  final _company = TextEditingController();
  final _symbol = TextEditingController();
  final _shares = TextEditingController();
  final _price = TextEditingController();
  String _accountId = '';
  String _accountName = '';
  String _ipoType = 'IPO';
  DateTime _date = DateTime.now();
  bool _saving = false;

  static const _types = ['IPO', 'FPO', 'RIGHT', 'DEBENTURE', 'MUTUAL_FUND'];

  @override
  void dispose() {
    _company.dispose();
    _symbol.dispose();
    _shares.dispose();
    _price.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) {
      return;
    }
    if (_accountId.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Select an account')),
      );
      return;
    }
    setState(() => _saving = true);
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
      allotedDate: _date,
    );
    await widget.storage.saveTrade(trade);
    if (!mounted) return;
    widget.onSaved();
    Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final accounts = widget.storage.getAccounts();
    final vi = MediaQuery.of(context).viewInsets.bottom;
    final bottomInset = MediaQuery.of(context).padding.bottom;
    final dateText = DateFormat('MMM d, yyyy').format(_date);
    return Container(
      decoration: BoxDecoration(
        color: context.appSurface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      ),
      padding: EdgeInsets.fromLTRB(
        20,
        0,
        20,
        20 + (vi > 0 ? vi : bottomInset),
      ),
      child: Form(
        key: _formKey,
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
                      color: context.appAccentLight,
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
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Add Allotted Trade',
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w700,
                            color: context.appInk,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'Track an IPO, FPO or right share allotment',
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
              const SizedBox(height: 20),

              _SheetField(
                label: 'Company Name',
                ctrl: _company,
                hint: 'e.g. Himalayan Power Partner Ltd.',
                cap: TextCapitalization.words,
                validator: (v) => (v ?? '').isEmpty ? 'Required' : null,
              ),
              const SizedBox(height: 14),

              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: _SheetField(
                      label: 'Symbol',
                      ctrl: _symbol,
                      hint: 'e.g. HPL',
                      validator: (v) => (v ?? '').isEmpty ? 'Required' : null,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _FieldLabel(text: 'Type'),
                        const SizedBox(height: 6),
                        DropdownButtonFormField<String>(
                          initialValue: _ipoType,
                          isExpanded: true,
                          decoration: const InputDecoration(
                            contentPadding: EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 14,
                            ),
                          ),
                          items: _types
                              .map(
                                (t) => DropdownMenuItem(
                                  value: t,
                                  child: Text(
                                    t,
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
                      label: 'Shares',
                      ctrl: _shares,
                      hint: '10',
                      type: TextInputType.number,
                      validator: (v) {
                        if ((v ?? '').isEmpty) return 'Required';
                        if (int.tryParse(v!) == null) return 'Invalid';
                        return null;
                      },
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: _SheetField(
                      label: 'Issue Price (Rs.)',
                      ctrl: _price,
                      hint: '100',
                      type: TextInputType.number,
                      validator: (v) {
                        if ((v ?? '').isEmpty) return 'Required';
                        if (double.tryParse(v!) == null) return 'Invalid';
                        return null;
                      },
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),

              // Account selector
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const _FieldLabel(text: 'Account'),
                  const SizedBox(height: 6),
                  DropdownButtonFormField<String>(
                    initialValue: _accountId.isEmpty ? null : _accountId,
                    isExpanded: true,
                    decoration: InputDecoration(
                      hintText: 'Select account',
                      helperText: accounts.isEmpty
                          ? 'Add an account first in the Accounts tab'
                          : null,
                    ),
                    items: accounts
                        .map(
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
                        )
                        .toList(),
                    onChanged: (v) {
                      if (v == null) return;
                      final a = accounts.firstWhere((x) => x.id == v);
                      setState(() {
                        _accountId = a.id;
                        _accountName = a.name;
                      });
                    },
                  ),
                ],
              ),
              const SizedBox(height: 14),

              // Date picker
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const _FieldLabel(text: 'Allotment Date'),
                  const SizedBox(height: 6),
                  GestureDetector(
                    onTap: () async {
                      final d = await showDatePicker(
                        context: context,
                        initialDate: _date,
                        firstDate: DateTime(2010),
                        lastDate: DateTime.now(),
                      );
                      if (d != null && mounted) {
                        setState(() => _date = d);
                      }
                    },
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 14,
                      ),
                      decoration: BoxDecoration(
                        color: context.appSurfaceAlt,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: context.appBorder),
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
                                color: context.appInk,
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
                ],
              ),
              const SizedBox(height: 24),

              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  onPressed: _saving ? null : _save,
                  style: ElevatedButton.styleFrom(
                    minimumSize: const Size.fromHeight(50),
                  ),
                  child: _saving
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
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

  @override
  void dispose() {
    _priceCtrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final parsed = double.tryParse(_priceCtrl.text.trim());
    if (parsed == null) return;
    setState(() => _saving = true);
    final updated = widget.trade.copyWith(
      sold: true,
      soldPrice: parsed,
      soldDate: _soldDate,
    );
    await widget.storage.saveTrade(updated);
    if (!mounted) return;
    widget.onSaved();
    Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final vi = MediaQuery.of(context).viewInsets.bottom;
    final bottomInset = MediaQuery.of(context).padding.bottom;
    final parsed = double.tryParse(_priceCtrl.text.trim());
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
    final sharesText = '${widget.trade.sharesAllotted}';
    final issueText = widget.trade.issuePrice.toStringAsFixed(0);
    final soldDateText = DateFormat('MMM d, yyyy').format(_soldDate);
    final revText =
        '${isPos ? '+' : '-'}Rs. ${NumberFormat('#,##0').format(rev.abs())}';
    final pctText = '${pct >= 0 ? '+' : ''}${pct.toStringAsFixed(1)}% return';

    return Container(
      decoration: BoxDecoration(
        color: context.appSurface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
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
                        'Mark as Sold',
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                          color: context.appInk,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '$symbol · $sharesText shares · issue Rs. $issueText',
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
              keyboardType: TextInputType.number,
              onChanged: (_) => setState(() {}),
              style: TextStyle(fontSize: 14, color: context.appInk),
              decoration: const InputDecoration(hintText: 'e.g. 350'),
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
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: (isPos
                            ? context.appSuccess
                            : context.appError)
                        .withValues(alpha: 0.16),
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
                        '$revText · $pctText',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: isPos
                              ? context.appSuccess
                              : context.appError,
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
            GestureDetector(
              onTap: () async {
                final d = await showDatePicker(
                  context: context,
                  initialDate: _soldDate,
                  firstDate: widget.trade.allotedDate,
                  lastDate: DateTime.now(),
                );
                if (d != null && mounted) {
                  setState(() => _soldDate = d);
                }
              },
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 14,
                ),
                decoration: BoxDecoration(
                  color: context.appSurfaceAlt,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: context.appBorder),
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
                        soldDateText,
                        style: TextStyle(
                          fontSize: 14,
                          color: context.appInk,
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
            const SizedBox(height: 24),

            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                onPressed: _saving ? null : _save,
                style: ElevatedButton.styleFrom(
                  minimumSize: const Size.fromHeight(50),
                ),
                child: _saving
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Text('Save'),
              ),
            ),
          ],
        ),
      ),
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
  final String label;
  final TextEditingController ctrl;
  final String? hint;
  final TextInputType? type;
  final TextCapitalization cap;
  final String? Function(String?)? validator;
  const _SheetField({
    required this.label,
    required this.ctrl,
    this.hint,
    this.type,
    this.cap = TextCapitalization.none,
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
          controller: ctrl,
          keyboardType: type,
          textCapitalization: cap,
          style: TextStyle(fontSize: 14, color: context.appInk),
          validator: validator,
          decoration: InputDecoration(hintText: hint),
        ),
      ],
    );
  }
}

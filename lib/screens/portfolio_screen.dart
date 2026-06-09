import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';
import '../models/portfolio.dart';
import '../services/storage_service.dart';
import '../theme/app_theme.dart';
import '../widgets/shared_widgets.dart';

class PortfolioScreen extends StatefulWidget {
  final StorageService storage;
  const PortfolioScreen({super.key, required this.storage});

  @override
  State<PortfolioScreen> createState() => _PortfolioScreenState();
}

class _PortfolioScreenState extends State<PortfolioScreen> {
  List<AllotedTrade> _trades = [];

  @override
  void initState() { super.initState(); _reload(); }
  void _reload() => setState(() => _trades = widget.storage.getTrades());

  double get _totalInvested => _trades.fold(0, (s, t) => s + t.investedAmount);
  double get _totalRevenue  => _trades.where((t) => t.sold).fold(0.0, (s, t) => s + (t.revenue ?? 0));
  double get _unrealized    => _trades.where((t) => !t.sold).fold(0, (s, t) => s + t.investedAmount);
  int    get _allotedCount  => _trades.length;
  int    get _soldCount     => _trades.where((t) => t.sold).length;

  Future<void> _addTrade() async {
    await showModalBottomSheet(
      context: context, isScrollControlled: true, backgroundColor: Colors.transparent,
      builder: (_) => _TradeFormSheet(storage: widget.storage, onSaved: _reload),
    );
  }

  Future<void> _markSold(AllotedTrade trade) async {
    await showModalBottomSheet(
      context: context, isScrollControlled: true, backgroundColor: Colors.transparent,
      builder: (_) => _SellSheet(trade: trade, storage: widget.storage, onSaved: _reload),
    );
  }

  Future<void> _delete(AllotedTrade t) async {
    await widget.storage.deleteTrade(t.id);
    _reload();
    if (mounted) {
      HapticFeedback.mediumImpact();
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('${t.symbol} removed'),
        action: SnackBarAction(label: 'Undo', textColor: Colors.white,
          onPressed: () async { await widget.storage.saveTrade(t); _reload(); }),
      ));
    }
  }

  @override
  Widget build(BuildContext context) {
    final fmt = NumberFormat('#,##0', 'en_US');
    final hasRevenue = _totalRevenue != 0;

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
            icon: const Icon(Icons.add, size: 18),
            label: const Text('Add'),
            style: TextButton.styleFrom(foregroundColor: context.appAccent),
          ),
        ],
      ),
      body: CustomScrollView(
        slivers: [
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            sliver: SliverList(delegate: SliverChildListDelegate([
              // ── Summary cards ───────────────────────────────────────────
              Row(children: [
                Expanded(child: _SummaryCard(
                  label: 'Total Revenue',
                  value: 'Rs. ${fmt.format(_totalRevenue.abs())}',
                  valueColor: _totalRevenue >= 0 ? context.appSuccess : context.appError,
                  sub: '${_soldCount} sold',
                  icon: Icons.trending_up_rounded,
                )),
                const SizedBox(width: 10),
                Expanded(child: _SummaryCard(
                  label: 'Invested',
                  value: 'Rs. ${fmt.format(_unrealized)}',
                  sub: '${_allotedCount - _soldCount} holding',
                  icon: Icons.account_balance_wallet_outlined,
                )),
              ]),
              const SizedBox(height: 10),
              Row(children: [
                Expanded(child: _SummaryCard(
                  label: 'Total Allotted',
                  value: '$_allotedCount IPOs',
                  sub: 'across all accounts',
                  icon: Icons.checklist_rounded,
                )),
                const SizedBox(width: 10),
                Expanded(child: _SummaryCard(
                  label: 'Avg Return',
                  value: _soldCount == 0 ? '—' : '${_avgReturn.toStringAsFixed(1)}%',
                  valueColor: _avgReturn >= 0 ? context.appSuccess : context.appError,
                  sub: 'on sold IPOs',
                  icon: Icons.percent_rounded,
                )),
              ]),
              const SizedBox(height: 24),

              if (_trades.isEmpty)
                _EmptyPortfolio(onAdd: _addTrade)
              else ...[
                SectionHeader(
                  title: 'Trade History',
                  trailing: Text('${_trades.length} records',
                    style: TextStyle(fontSize: 12, color: context.appInkMuted)),
                ),
                const SizedBox(height: 10),
                ..._trades.map((t) => Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: _TradeCard(
                    trade: t,
                    onMarkSold: () => _markSold(t),
                    onDelete: () => _delete(t),
                  ),
                )),
              ],
              const SizedBox(height: 80),
            ])),
          ),
        ],
      ),
    );
  }

  double get _avgReturn {
    final sold = _trades.where((t) => t.sold && t.returnPct != null).toList();
    if (sold.isEmpty) return 0;
    return sold.fold(0.0, (s, t) => s + t.returnPct!) / sold.length;
  }
}

// ── Summary card ──────────────────────────────────────────────────────────────
class _SummaryCard extends StatelessWidget {
  final String label;
  final String value;
  final String sub;
  final IconData icon;
  final Color? valueColor;
  const _SummaryCard({required this.label, required this.value, required this.sub, required this.icon, this.valueColor});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: context.appSurface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: context.appBorder),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(icon, size: 16, color: context.appInkMuted),
        const SizedBox(height: 8),
        Text(value, style: TextStyle(
          fontSize: 18, fontWeight: FontWeight.w800,
          color: valueColor ?? context.appInk, height: 1.1,
        ), maxLines: 1, overflow: TextOverflow.ellipsis),
        const SizedBox(height: 2),
        Text(label, style: TextStyle(fontSize: 11, color: context.appInkMuted)),
        Text(sub, style: TextStyle(fontSize: 10, color: context.appInkLight)),
      ]),
    );
  }
}

// ── Trade card ────────────────────────────────────────────────────────────────
class _TradeCard extends StatelessWidget {
  final AllotedTrade trade;
  final VoidCallback onMarkSold;
  final VoidCallback onDelete;
  const _TradeCard({required this.trade, required this.onMarkSold, required this.onDelete});

  @override
  Widget build(BuildContext context) {
    final fmt     = NumberFormat('#,##0', 'en_US');
    final dateFmt = DateFormat('MMM d, yyyy');
    final rev     = trade.revenue;
    final isPos   = (rev ?? 0) >= 0;

    return Dismissible(
      key: ValueKey('trade_${trade.id}'),
      direction: DismissDirection.endToStart,
      background: Container(
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: 20),
        decoration: BoxDecoration(
          color: context.appErrorLight,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: context.appError.withValues(alpha: 0.2)),
        ),
        child: Icon(Icons.delete_outline_rounded, color: context.appError, size: 20),
      ),
      onDismissed: (_) => onDelete(),
      child: Container(
        decoration: BoxDecoration(
          color: context.appSurface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: context.appBorder),
        ),
        child: Column(children: [
          // Top row
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 14, 14, 10),
            child: Row(children: [
              // Symbol badge
              Container(
                width: 44, height: 44,
                decoration: BoxDecoration(
                  color: trade.sold ? context.appSuccessLight : context.appAccentLight,
                  borderRadius: BorderRadius.circular(8),
                ),
                alignment: Alignment.center,
                child: Text(trade.symbol.length > 4 ? trade.symbol.substring(0, 4) : trade.symbol,
                  style: TextStyle(fontSize: 10, fontWeight: FontWeight.w800,
                    color: trade.sold ? context.appSuccess : context.appAccent, letterSpacing: 0.3)),
              ),
              const SizedBox(width: 12),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(trade.companyName, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: context.appInk),
                  maxLines: 1, overflow: TextOverflow.ellipsis),
                const SizedBox(height: 2),
                Text('${trade.accountName}  ·  ${dateFmt.format(trade.allotedDate)}',
                  style: TextStyle(fontSize: 12, color: context.appInkMuted)),
              ])),
              // Status pill
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: trade.sold ? context.appSuccessLight : context.appAccentLight,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(trade.sold ? 'Sold' : 'Holding',
                  style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700,
                    color: trade.sold ? context.appSuccess : context.appAccent)),
              ),
            ]),
          ),
          FlatDivider(indent: 14),
          // Bottom row: numbers
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
            child: Row(children: [
              _Stat(label: 'Shares', value: '${trade.sharesAllotted}'),
              const SizedBox(width: 16),
              _Stat(label: 'Issue Price', value: 'Rs. ${fmt.format(trade.issuePrice)}'),
              if (trade.sold && trade.soldPrice != null) ...[
                const SizedBox(width: 16),
                _Stat(label: 'Sold At', value: 'Rs. ${fmt.format(trade.soldPrice!)}'),
                const Spacer(),
                // Revenue
                Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                  Text(
                    '${isPos ? '+' : ''}Rs. ${fmt.format(rev!.abs())}',
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800,
                      color: isPos ? context.appSuccess : context.appError),
                  ),
                  Text('${trade.returnPct!.toStringAsFixed(1)}% return',
                    style: TextStyle(fontSize: 11,
                      color: isPos ? context.appSuccess : context.appError)),
                ]),
              ] else ...[
                const Spacer(),
                TextButton(
                  onPressed: onMarkSold,
                  style: TextButton.styleFrom(
                    foregroundColor: context.appAccent,
                    textStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                    minimumSize: Size.zero, tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: const Text('Mark as Sold'),
                ),
              ],
            ]),
          ),
        ]),
      ),
    );
  }
}

class _Stat extends StatelessWidget {
  final String label;
  final String value;
  const _Stat({required this.label, required this.value});
  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
    Text(value, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: context.appInk)),
    Text(label, style: TextStyle(fontSize: 10, color: context.appInkMuted)),
  ]);
}

class _EmptyPortfolio extends StatelessWidget {
  final VoidCallback onAdd;
  const _EmptyPortfolio({required this.onAdd});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 40),
      child: Column(children: [
        Container(
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(color: context.appSurfaceAlt, shape: BoxShape.circle),
          child: Icon(Icons.bar_chart_rounded, size: 32, color: context.appInkLight),
        ),
        const SizedBox(height: 16),
        Text('No trades recorded', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: context.appInk)),
        const SizedBox(height: 6),
        Text('Add allotted IPOs to track your returns', style: TextStyle(fontSize: 14, color: context.appInkMuted), textAlign: TextAlign.center),
        const SizedBox(height: 20),
        ElevatedButton.icon(onPressed: onAdd, icon: const Icon(Icons.add, size: 18), label: const Text('Add Trade')),
      ]),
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
  final _symbol  = TextEditingController();
  final _shares  = TextEditingController();
  final _price   = TextEditingController();
  String _accountId = '', _accountName = '', _ipoType = 'IPO';
  DateTime _date = DateTime.now();
  bool _saving = false;

  static const _types = ['IPO', 'FPO', 'RIGHT', 'DEBENTURE', 'MUTUAL_FUND'];

  @override
  void dispose() { _company.dispose(); _symbol.dispose(); _shares.dispose(); _price.dispose(); super.dispose(); }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    if (_accountId.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Select an account')));
      return;
    }
    setState(() => _saving = true);
    final trade = AllotedTrade(
      id: const Uuid().v4(),
      accountId: _accountId, accountName: _accountName,
      ipoId: const Uuid().v4(),
      companyName: _company.text.trim(), symbol: _symbol.text.trim().toUpperCase(),
      ipoType: _ipoType,
      sharesAllotted: int.parse(_shares.text.trim()),
      issuePrice: double.parse(_price.text.trim()),
      allotedDate: _date,
    );
    await widget.storage.saveTrade(trade);
    widget.onSaved();
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final accounts = widget.storage.getAccounts();
    final vi = MediaQuery.of(context).viewInsets.bottom;
    return Container(
      decoration: BoxDecoration(color: context.appSurface, borderRadius: const BorderRadius.vertical(top: Radius.circular(20))),
      padding: EdgeInsets.fromLTRB(24, 0, 24, 24 + vi),
      child: Form(key: _formKey, child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        Center(child: Container(margin: const EdgeInsets.symmetric(vertical: 12), width: 36, height: 4,
          decoration: BoxDecoration(color: context.appBorder, borderRadius: BorderRadius.circular(2)))),
        Text('Add Allotted Trade', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: context.appInk)),
        const SizedBox(height: 20),

        _SheetField(label: 'Company Name', ctrl: _company, hint: 'e.g. Himalayan Power Partner Ltd.', cap: TextCapitalization.words,
          validator: (v) => (v ?? '').isEmpty ? 'Required' : null),
        const SizedBox(height: 12),

        Row(children: [
          Expanded(child: _SheetField(label: 'Symbol', ctrl: _symbol, hint: 'e.g. HPL',
            validator: (v) => (v ?? '').isEmpty ? 'Required' : null)),
          const SizedBox(width: 12),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Type', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500, color: context.appInk)),
            const SizedBox(height: 6),
            DropdownButtonFormField<String>(
              value: _ipoType,
              decoration: InputDecoration(contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide(color: context.appBorder)),
                enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide(color: context.appBorder)),
                filled: true, fillColor: context.appSurfaceAlt),
              items: _types.map((t) => DropdownMenuItem(value: t, child: Text(t, style: TextStyle(fontSize: 13, color: context.appInk)))).toList(),
              onChanged: (v) => setState(() => _ipoType = v ?? 'IPO'),
            ),
          ])),
        ]),
        const SizedBox(height: 12),

        Row(children: [
          Expanded(child: _SheetField(label: 'Shares', ctrl: _shares, hint: '10', type: TextInputType.number,
            validator: (v) { if ((v ?? '').isEmpty) return 'Required'; if (int.tryParse(v!) == null) return 'Invalid'; return null; })),
          const SizedBox(width: 12),
          Expanded(child: _SheetField(label: 'Issue Price (Rs.)', ctrl: _price, hint: '100', type: TextInputType.number,
            validator: (v) { if ((v ?? '').isEmpty) return 'Required'; if (double.tryParse(v!) == null) return 'Invalid'; return null; })),
        ]),
        const SizedBox(height: 12),

        // Account selector
        Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Account', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500, color: context.appInk)),
          const SizedBox(height: 6),
          DropdownButtonFormField<String>(
            value: _accountId.isEmpty ? null : _accountId,
            decoration: InputDecoration(hintText: 'Select account',
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide(color: context.appBorder)),
              enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide(color: context.appBorder)),
              filled: true, fillColor: context.appSurfaceAlt,
              contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13)),
            items: accounts.map((a) => DropdownMenuItem(value: a.id,
              child: Text(a.name, style: TextStyle(fontSize: 14, color: context.appInk), overflow: TextOverflow.ellipsis))).toList(),
            onChanged: (v) { final a = accounts.firstWhere((x) => x.id == v); setState(() { _accountId = a.id; _accountName = a.name; }); },
          ),
        ]),
        const SizedBox(height: 12),

        // Date picker
        Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Allotment Date', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500, color: context.appInk)),
          const SizedBox(height: 6),
          GestureDetector(
            onTap: () async {
              final d = await showDatePicker(context: context, initialDate: _date,
                firstDate: DateTime(2010), lastDate: DateTime.now());
              if (d != null) setState(() => _date = d);
            },
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
              decoration: BoxDecoration(color: context.appSurfaceAlt,
                borderRadius: BorderRadius.circular(10), border: Border.all(color: context.appBorder)),
              child: Row(children: [
                Icon(Icons.calendar_today_outlined, size: 16, color: context.appInkMuted),
                const SizedBox(width: 8),
                Text(DateFormat('MMM d, yyyy').format(_date), style: TextStyle(fontSize: 14, color: context.appInk)),
              ]),
            ),
          ),
        ]),
        const SizedBox(height: 24),

        SizedBox(width: double.infinity, child: ElevatedButton(
          onPressed: _saving ? null : _save,
          style: ElevatedButton.styleFrom(minimumSize: const Size.fromHeight(48)),
          child: _saving ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
              : const Text('Save Trade'),
        )),
      ]))),
    );
  }
}

// ── Sell sheet ────────────────────────────────────────────────────────────────
class _SellSheet extends StatefulWidget {
  final AllotedTrade trade;
  final StorageService storage;
  final VoidCallback onSaved;
  const _SellSheet({required this.trade, required this.storage, required this.onSaved});

  @override
  State<_SellSheet> createState() => _SellSheetState();
}

class _SellSheetState extends State<_SellSheet> {
  final _priceCtrl = TextEditingController();
  DateTime _soldDate = DateTime.now();
  bool _saving = false;

  @override
  void dispose() { _priceCtrl.dispose(); super.dispose(); }

  double get _preview {
    final p = double.tryParse(_priceCtrl.text.trim()) ?? 0;
    return (p - widget.trade.issuePrice) * widget.trade.sharesAllotted;
  }

  Future<void> _save() async {
    if (_priceCtrl.text.trim().isEmpty || double.tryParse(_priceCtrl.text.trim()) == null) return;
    setState(() => _saving = true);
    final updated = widget.trade.copyWith(
      sold: true, soldPrice: double.parse(_priceCtrl.text.trim()), soldDate: _soldDate);
    await widget.storage.saveTrade(updated);
    widget.onSaved();
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final vi = MediaQuery.of(context).viewInsets.bottom;
    final rev = _preview;
    final isPos = rev >= 0;
    return Container(
      decoration: BoxDecoration(color: context.appSurface, borderRadius: const BorderRadius.vertical(top: Radius.circular(20))),
      padding: EdgeInsets.fromLTRB(24, 0, 24, 24 + vi),
      child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        Center(child: Container(margin: const EdgeInsets.symmetric(vertical: 12), width: 36, height: 4,
          decoration: BoxDecoration(color: context.appBorder, borderRadius: BorderRadius.circular(2)))),
        Text('Mark as Sold', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: context.appInk)),
        const SizedBox(height: 4),
        Text('${widget.trade.symbol} · ${widget.trade.sharesAllotted} shares · issue Rs. ${widget.trade.issuePrice.toStringAsFixed(0)}',
          style: TextStyle(fontSize: 13, color: context.appInkMuted)),
        const SizedBox(height: 20),

        Text('Sold Price (Rs. per share)', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500, color: context.appInk)),
        const SizedBox(height: 6),
        TextField(
          controller: _priceCtrl, keyboardType: TextInputType.number,
          onChanged: (_) => setState(() {}),
          style: TextStyle(fontSize: 14, color: context.appInk),
          decoration: InputDecoration(hintText: 'e.g. 350',
            filled: true, fillColor: context.appSurfaceAlt,
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide(color: context.appBorder)),
            enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide(color: context.appBorder))),
        ),
        const SizedBox(height: 12),

        // Live preview
        if (_priceCtrl.text.isNotEmpty) AnimatedContainer(
          duration: const Duration(milliseconds: 250),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: isPos ? context.appSuccessLight : context.appErrorLight,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Row(children: [
            Icon(isPos ? Icons.arrow_upward_rounded : Icons.arrow_downward_rounded,
              size: 16, color: isPos ? context.appSuccess : context.appError),
            const SizedBox(width: 8),
            Text('${isPos ? '+' : ''}Rs. ${NumberFormat('#,##0').format(rev.abs())} · ${widget.trade.returnPct?.toStringAsFixed(1) ?? (((double.tryParse(_priceCtrl.text) ?? widget.trade.issuePrice) - widget.trade.issuePrice) / widget.trade.issuePrice * 100 >= 0 ? '+' : '')}${(((double.tryParse(_priceCtrl.text) ?? widget.trade.issuePrice) - widget.trade.issuePrice) / widget.trade.issuePrice * 100).toStringAsFixed(1)}% return',
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: isPos ? context.appSuccess : context.appError)),
          ]),
        ),
        const SizedBox(height: 12),

        // Sell date
        Text('Sold Date', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500, color: context.appInk)),
        const SizedBox(height: 6),
        GestureDetector(
          onTap: () async {
            final d = await showDatePicker(context: context, initialDate: _soldDate,
              firstDate: widget.trade.allotedDate, lastDate: DateTime.now());
            if (d != null) setState(() => _soldDate = d);
          },
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
            decoration: BoxDecoration(color: context.appSurfaceAlt,
              borderRadius: BorderRadius.circular(10), border: Border.all(color: context.appBorder)),
            child: Row(children: [
              Icon(Icons.calendar_today_outlined, size: 16, color: context.appInkMuted),
              const SizedBox(width: 8),
              Text(DateFormat('MMM d, yyyy').format(_soldDate), style: TextStyle(fontSize: 14, color: context.appInk)),
            ]),
          ),
        ),
        const SizedBox(height: 24),

        SizedBox(width: double.infinity, child: ElevatedButton(
          onPressed: _saving ? null : _save,
          style: ElevatedButton.styleFrom(minimumSize: const Size.fromHeight(48)),
          child: _saving ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
              : const Text('Save'),
        )),
      ])),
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
  const _SheetField({required this.label, required this.ctrl, this.hint, this.type, this.cap = TextCapitalization.none, this.validator});

  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
    Text(label, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500, color: context.appInk)),
    const SizedBox(height: 6),
    TextFormField(controller: ctrl, keyboardType: type, textCapitalization: cap,
      style: TextStyle(fontSize: 14, color: context.appInk), validator: validator,
      decoration: InputDecoration(hintText: hint)),
  ]);
}
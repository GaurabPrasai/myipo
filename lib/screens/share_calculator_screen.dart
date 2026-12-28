import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../theme/app_theme.dart';
import '../utils/share_tax.dart';
import '../widgets/shared_widgets.dart';

final NumberFormat _moneyFmt = NumberFormat('#,##0.00', 'en_US');
final NumberFormat _unitsFmt = NumberFormat('#,##0.##', 'en_US');
final NumberFormat _percentFmt = NumberFormat('0.##', 'en_US');
final DateFormat _dateFmt = DateFormat('d MMM yyyy');

String _rs(double v) =>
    v < 0 ? '-Rs ${_moneyFmt.format(-v)}' : 'Rs ${_moneyFmt.format(v)}';

String _fieldText(double? v) {
  if (v == null || v <= 0) return '';
  return v
      .toStringAsFixed(4)
      .replaceFirst(RegExp(r'0+$'), '')
      .replaceFirst(RegExp(r'\.$'), '');
}

double? _positive(String text) {
  final v = double.tryParse(text.trim());
  return v != null && v.isFinite && v > 0 ? v : null;
}

/// Works out the average cost (WACC) of shares and what a sale leaves after
/// charges and capital gains tax.
class ShareCalculatorScreen extends StatefulWidget {
  final String? symbol;
  final double? units;
  final double? wacc;
  final double? salePrice;

  /// Overrides today's date in tests.
  final DateTime? today;

  const ShareCalculatorScreen({
    super.key,
    this.symbol,
    this.units,
    this.wacc,
    this.salePrice,
    this.today,
  });

  @override
  State<ShareCalculatorScreen> createState() => _ShareCalculatorScreenState();
}

class _LotInput {
  PurchaseKind kind = PurchaseKind.market;
  final units = TextEditingController();
  final price = TextEditingController();

  PurchaseLot? get lot {
    final u = _positive(units.text);
    final p = _positive(price.text);
    if (u == null || p == null) return null;
    return PurchaseLot(kind: kind, units: u, price: p);
  }

  bool get isBlank => units.text.isEmpty && price.text.isEmpty;

  void dispose() {
    units.dispose();
    price.dispose();
  }
}

class _ShareCalculatorScreenState extends State<ShareCalculatorScreen> {
  late final _units = TextEditingController(text: _fieldText(widget.units));
  late final _wacc = TextEditingController(text: _fieldText(widget.wacc));
  late final _price = TextEditingController(text: _fieldText(widget.salePrice));
  late final DateTime _today = widget.today ?? DateTime.now();
  late DateTime _saleDate = _today;
  final List<_LotInput> _lots = [_LotInput()];
  int _tab = 0;
  bool _longTerm = false;

  @override
  void dispose() {
    _units.dispose();
    _wacc.dispose();
    _price.dispose();
    for (final lot in _lots) {
      lot.dispose();
    }
    super.dispose();
  }

  void _refresh() => setState(() {});

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _saleDate,
      firstDate: earliestSupportedSaleDate,
      lastDate: _today,
    );
    if (picked != null && mounted) setState(() => _saleDate = picked);
  }

  void _removeLot(_LotInput lot) {
    setState(() => _lots.remove(lot));
    // The fields still use the controllers until this frame is built.
    WidgetsBinding.instance.addPostFrameCallback((_) => lot.dispose());
  }

  void _useInSale(WaccResult result) {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _units.text = _fieldText(result.units);
      _wacc.text = _fieldText(result.wacc);
      _tab = 0;
    });
  }

  @override
  Widget build(BuildContext context) {
    final symbol = widget.symbol;
    return Scaffold(
      backgroundColor: context.appBg,
      appBar: AppBar(
        title: Text(
          symbol == null ? 'Share calculator' : 'Sell $symbol',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ),
      body: ListView(
        padding: EdgeInsets.fromLTRB(
          20,
          8,
          20,
          28 + MediaQuery.paddingOf(context).bottom,
        ),
        children: [
          SegmentedTabs(
            labels: const ['Sale and tax', 'Average cost'],
            selectedIndex: _tab,
            onChanged: (i) => setState(() => _tab = i),
          ),
          const SizedBox(height: 16),
          if (_tab == 0) ..._buildSale(context) else ..._buildWacc(context),
        ],
      ),
    );
  }

  List<Widget> _buildSale(BuildContext context) {
    final units = _positive(_units.text);
    final wacc = _positive(_wacc.text);
    final price = _positive(_price.text);
    final rates = cgtRatesOn(_saleDate);
    return [
      SurfaceCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _NumberField(
              label: 'Shares to sell',
              controller: _units,
              onChanged: _refresh,
            ),
            const SizedBox(height: 14),
            _NumberField(
              label: 'Average cost per share (Rs)',
              controller: _wacc,
              onChanged: _refresh,
            ),
            const SizedBox(height: 14),
            _NumberField(
              label: 'Sale price per share (Rs)',
              controller: _price,
              onChanged: _refresh,
            ),
            const SizedBox(height: 14),
            const _Label('How long you held them'),
            const SizedBox(height: 6),
            SegmentedTabs(
              labels: const ['Up to 365 days', 'Longer'],
              selectedIndex: _longTerm ? 1 : 0,
              onChanged: (i) => setState(() => _longTerm = i == 1),
            ),
            const SizedBox(height: 8),
            SettingsRow(
              icon: Icons.calendar_today_outlined,
              title: 'Sale date',
              subtitle: _dateFmt.format(_saleDate),
              onTap: _pickDate,
            ),
          ],
        ),
      ),
      const SizedBox(height: 14),
      if (units == null || wacc == null || price == null)
        Text(
          'Enter the shares, average cost and sale price to see the result.',
          style: TextStyle(fontSize: 13, color: context.appInkMuted),
        )
      else
        _SaleResultCard(
          estimate: estimateSale(
            units: units,
            wacc: wacc,
            salePrice: price,
            longTermHolding: _longTerm,
            saleDate: _saleDate,
          ),
          breakEven: breakEvenPrice(units: units, wacc: wacc),
        ),
      const SizedBox(height: 14),
      _Note(
        'Tax on this date is ${_percentFmt.format(rates.shortTerm * 100)}% of '
        'the gain for shares held up to 365 days and '
        '${_percentFmt.format(rates.longTerm * 100)}% for longer. '
        'This is an estimate for ordinary listed shares sold in one order by '
        'an individual living in Nepal. Your broker\'s bill is final.',
      ),
    ];
  }

  List<Widget> _buildWacc(BuildContext context) {
    final complete = _lots.every((l) => l.isBlank || l.lot != null);
    final lots = _lots.map((l) => l.lot).nonNulls.toList();
    final result = calculateWacc(lots);
    return [
      for (final (i, lot) in _lots.indexed) ...[
        _LotCard(
          key: ObjectKey(lot),
          number: i + 1,
          input: lot,
          onChanged: _refresh,
          onRemove: _lots.length > 1 ? () => _removeLot(lot) : null,
        ),
        const SizedBox(height: 10),
      ],
      SoftButton(
        label: 'Add another purchase',
        icon: Icons.add_rounded,
        onPressed: () => setState(() => _lots.add(_LotInput())),
      ),
      const SizedBox(height: 14),
      if (lots.isEmpty || !complete)
        Text(
          'Enter the shares and price of each purchase to see the average.',
          style: TextStyle(fontSize: 13, color: context.appInkMuted),
        )
      else ...[
        SurfaceCard(
          child: Column(
            children: [
              _ResultRow('Total shares', _unitsFmt.format(result.units)),
              _ResultRow('Total cost', _rs(result.totalCost)),
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 6),
                child: FlatDivider(),
              ),
              _ResultRow('Average cost', _rs(result.wacc), strong: true),
            ],
          ),
        ),
        const SizedBox(height: 10),
        SoftButton(
          label: 'Use in sale and tax',
          onPressed: () => _useInSale(result),
        ),
      ],
      const SizedBox(height: 14),
      const _Note(
        'Market purchases include broker commission, SEBON fee and the Rs 25 '
        'DP charge. IPO, FPO and right shares cost only what you paid. Bonus '
        'shares are normally counted at Rs 100.',
      ),
    ];
  }
}

class _SaleResultCard extends StatelessWidget {
  final SaleEstimate estimate;
  final double breakEven;
  const _SaleResultCard({required this.estimate, required this.breakEven});

  @override
  Widget build(BuildContext context) {
    final e = estimate;
    final isLoss = e.profit < 0;
    return SurfaceCard(
      child: Column(
        children: [
          _ResultRow('You receive', _rs(e.receivable), strong: true),
          _ResultRow(
            isLoss ? 'Loss' : 'Profit after tax',
            '${_rs(e.profit.abs())} '
                '(${_percentFmt.format(e.profitPercent.abs())}%)',
            strong: true,
            color: isLoss ? context.appError : context.appSuccess,
          ),
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 6),
            child: FlatDivider(),
          ),
          _ResultRow('Sale amount', _rs(e.amount)),
          _ResultRow('Broker commission', _rs(-e.commission)),
          _ResultRow('SEBON fee', _rs(-e.sebon)),
          _ResultRow('DP charge', _rs(-e.dp)),
          _ResultRow('Cost of these shares', _rs(e.cost)),
          _ResultRow('Gain before tax', _rs(e.gain)),
          _ResultRow(
            'Capital gains tax (${_percentFmt.format(e.taxRate * 100)}%)',
            e.tax == 0 ? 'None' : _rs(-e.tax),
          ),
          _ResultRow('Break-even price', _rs(breakEven)),
        ],
      ),
    );
  }
}

class _LotCard extends StatelessWidget {
  final int number;
  final _LotInput input;
  final VoidCallback onChanged;
  final VoidCallback? onRemove;

  const _LotCard({
    super.key,
    required this.number,
    required this.input,
    required this.onChanged,
    required this.onRemove,
  });

  static const _labels = {
    PurchaseKind.market: 'Bought on the market',
    PurchaseKind.issue: 'IPO, FPO or right share',
    PurchaseKind.bonus: 'Bonus share',
  };

  @override
  Widget build(BuildContext context) {
    return SurfaceCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 44),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    'Purchase $number',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: context.appInk,
                    ),
                  ),
                ),
                if (onRemove != null)
                  IconButton(
                    tooltip: 'Remove purchase $number',
                    onPressed: onRemove,
                    icon: Icon(
                      Icons.delete_outline_rounded,
                      size: 20,
                      color: context.appInkMuted,
                    ),
                  ),
              ],
            ),
          ),
          DropdownButtonFormField<PurchaseKind>(
            initialValue: input.kind,
            isExpanded: true,
            dropdownColor: context.appSurface,
            borderRadius: BorderRadius.circular(14),
            items: [
              for (final MapEntry(:key, :value) in _labels.entries)
                DropdownMenuItem(
                  value: key,
                  child: Text(
                    value,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 14, color: context.appInk),
                  ),
                ),
            ],
            onChanged: (kind) {
              if (kind == null) return;
              input.kind = kind;
              if (kind == PurchaseKind.bonus && input.price.text.isEmpty) {
                input.price.text = _fieldText(bonusShareCost);
              }
              onChanged();
            },
          ),
          const SizedBox(height: 12),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: _NumberField(
                  label: 'Shares',
                  controller: input.units,
                  onChanged: onChanged,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _NumberField(
                  label: 'Price (Rs)',
                  controller: input.price,
                  onChanged: onChanged,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _Label extends StatelessWidget {
  final String text;
  const _Label(this.text);

  @override
  Widget build(BuildContext context) => Text(
    text,
    style: TextStyle(
      fontSize: 12,
      fontWeight: FontWeight.w500,
      color: context.appInkMuted,
    ),
  );
}

class _NumberField extends StatelessWidget {
  final String label;
  final TextEditingController controller;
  final VoidCallback onChanged;

  const _NumberField({
    required this.label,
    required this.controller,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final invalid =
        controller.text.isNotEmpty && _positive(controller.text) == null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ExcludeSemantics(child: _Label(label)),
        const SizedBox(height: 6),
        Semantics(
          label: label,
          child: TextField(
            controller: controller,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            inputFormatters: [
              FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
              LengthLimitingTextInputFormatter(12),
            ],
            textInputAction: TextInputAction.next,
            style: TextStyle(fontSize: 14, color: context.appInk),
            decoration: InputDecoration(
              errorText: invalid ? 'Enter a number above 0' : null,
              errorMaxLines: 2,
            ),
            onChanged: (_) => onChanged(),
          ),
        ),
      ],
    );
  }
}

class _ResultRow extends StatelessWidget {
  final String label;
  final String value;
  final bool strong;
  final Color? color;

  const _ResultRow(this.label, this.value, {this.strong = false, this.color});

  @override
  Widget build(BuildContext context) {
    final weight = strong ? FontWeight.w600 : FontWeight.w400;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Text(
              label,
              style: TextStyle(
                fontSize: 13,
                fontWeight: weight,
                color: strong ? context.appInk : context.appInkMuted,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              value,
              textAlign: TextAlign.end,
              style: TextStyle(
                fontSize: strong ? 15 : 13,
                fontWeight: weight,
                color: color ?? context.appInk,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Note extends StatelessWidget {
  final String text;
  const _Note(this.text);

  @override
  Widget build(BuildContext context) => Text(
    text,
    style: TextStyle(fontSize: 12, height: 1.4, color: context.appInkMuted),
  );
}

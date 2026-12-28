import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../models/account.dart';
import '../models/holding.dart';
import '../screens/share_calculator_screen.dart';
import '../services/holdings_sync.dart';
import '../services/storage_service.dart';
import '../theme/app_theme.dart';
import 'shared_widgets.dart';

final NumberFormat _moneyFmt = NumberFormat('#,##0.##', 'en_US');
final DateFormat _syncedFmt = DateFormat('d MMM, h:mm a');

String _rs(double v, {bool plus = false}) {
  final text = _moneyFmt.format(v.abs());
  if (text == '0') return 'Rs 0';
  return '${v < 0
      ? '-'
      : plus
      ? '+'
      : ''}Rs $text';
}

/// Shares synced from MeroShare, grouped by account.
class HoldingsPanel extends StatelessWidget {
  final StorageService storage;
  final HoldingsSync sync;

  /// Shows only this account when set.
  final String? accountId;

  const HoldingsPanel({
    super.key,
    required this.storage,
    required this.sync,
    this.accountId,
  });

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([storage, sync]),
      builder: (context, _) => _build(context),
    );
  }

  Widget _build(BuildContext context) {
    final accounts = storage
        .getAccounts()
        .where((a) => accountId == null || a.id == accountId)
        .toList();
    final shown = accounts
        .where(
          (a) => HoldingsSync.canSync(a) || storage.getHoldings(a.id) != null,
        )
        .toList();
    if (shown.isEmpty) {
      return const SurfaceCard(
        child: EmptyState(
          icon: Icons.account_balance_wallet_outlined,
          title: 'No MeroShare account ready',
          subtitle:
              'Add and verify an account in the Accounts tab to see its shares here.',
        ),
      );
    }

    final all = [
      for (final a in shown) ...?storage.getHoldings(a.id)?.holdings,
    ];
    final summary = HoldingsSummary.of(all);
    final syncedOnce = shown.any((a) => storage.getHoldings(a.id) != null);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (summary.knownCost > 0) ...[
          _SummaryCard(summary: summary),
          const SizedBox(height: 12),
        ],
        SoftButton(
          label: sync.running
              ? 'Syncing ${_nameOf(storage.getAccounts(), sync.currentAccountId)}'
              : syncedOnce
              ? 'Sync again'
              : 'Sync from MeroShare',
          icon: Icons.sync_rounded,
          onPressed: sync.running || !accounts.any(HoldingsSync.canSync)
              ? null
              : () => sync.run(accountId: accountId),
        ),
        for (final account in shown) ...[
          const SizedBox(height: 18),
          _AccountSection(
            account: account,
            data: storage.getHoldings(account.id),
            error: sync.errorFor(account.id),
            storage: storage,
          ),
        ],
        if (all.isNotEmpty) ...[
          const SizedBox(height: 14),
          Text(
            'Prices are the last traded prices MeroShare showed at the time of '
            'the sync. Gains are before selling charges and tax. Tap a share '
            'to work those out.',
            style: TextStyle(
              fontSize: 12,
              height: 1.4,
              color: context.appInkMuted,
            ),
          ),
        ],
      ],
    );
  }

  static String _nameOf(List<Account> accounts, String? id) =>
      accounts.where((a) => a.id == id).firstOrNull?.name ?? 'accounts';
}

Color _signColor(BuildContext context, double v) => v > 0
    ? context.appSuccess
    : v < 0
    ? context.appError
    : context.appInkMuted;

/// Totals in the same three-column layout as the trades tab.
class _SummaryCard extends StatelessWidget {
  final HoldingsSummary summary;
  const _SummaryCard({required this.summary});

  @override
  Widget build(BuildContext context) {
    final s = summary;
    final color = _signColor(context, s.gain);
    final pct = s.gainPercent;
    final divider = VerticalDivider(
      width: 17,
      thickness: 1,
      color: context.appBorder,
    );
    return SurfaceCard(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _metric(context, _rs(s.gain), 'Gain if sold', color),
                divider,
                _metric(context, _rs(s.knownCost), 'Invested', context.appInk),
                divider,
                _metric(
                  context,
                  '${pct > 0 ? '+' : ''}${pct.toStringAsFixed(1)}%',
                  'Return',
                  color,
                ),
              ],
            ),
          ),
          if (s.withoutCost > 0) ...[
            const SizedBox(height: 10),
            Text(
              s.withoutCost == 1
                  ? '1 company is not counted: its cost or price is missing.'
                  : '${s.withoutCost} companies are not counted: their cost '
                        'or price is missing.',
              style: TextStyle(fontSize: 12, color: context.appInkMuted),
            ),
          ],
        ],
      ),
    );
  }

  Widget _metric(
    BuildContext context,
    String value,
    String label,
    Color color,
  ) => Expanded(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            value,
            style: TextStyle(
              fontSize: 17,
              fontWeight: FontWeight.w600,
              color: color,
            ),
          ),
        ),
        const SizedBox(height: 4),
        Text(label, style: TextStyle(fontSize: 12, color: context.appInkMuted)),
      ],
    ),
  );
}

class _AccountSection extends StatelessWidget {
  final Account account;
  final AccountHoldings? data;
  final String? error;
  final StorageService storage;

  const _AccountSection({
    required this.account,
    required this.data,
    required this.error,
    required this.storage,
  });

  @override
  Widget build(BuildContext context) {
    final data = this.data;
    final muted = TextStyle(fontSize: 12, color: context.appInkMuted);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          account.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w600,
            color: context.appInk,
          ),
        ),
        Text(
          data == null
              ? 'Not synced yet'
              : 'Synced ${_syncedFmt.format(data.syncedAt)}',
          style: muted,
        ),
        const SizedBox(height: 8),
        if (error != null) ...[
          NoticeBanner(
            message: error!,
            color: context.appError,
            background: context.appErrorLight,
          ),
          const SizedBox(height: 8),
        ],
        if (data != null && !data.waccLoaded && data.holdings.isNotEmpty) ...[
          NoticeBanner(
            message:
                'MeroShare did not send average costs this time. Sync again to retry.',
            color: context.appWarning,
            background: context.appWarningLight,
          ),
          const SizedBox(height: 8),
        ],
        if (data != null && data.holdings.isEmpty)
          Text('MeroShare reported no shares in this account.', style: muted),
        if (data != null)
          for (final h in data.holdings) ...[
            _HoldingCard(accountId: account.id, holding: h, storage: storage),
            const SizedBox(height: 8),
          ],
      ],
    );
  }
}

class _HoldingCard extends StatelessWidget {
  final String accountId;
  final Holding holding;
  final StorageService storage;

  const _HoldingCard({
    required this.accountId,
    required this.holding,
    required this.storage,
  });

  Future<void> _editCost(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    final result = await showDialog<({double? wacc})>(
      context: context,
      builder: (_) => _CostDialog(holding: holding),
    );
    if (result == null) return;
    try {
      await storage.setManualWacc(accountId, holding.symbol, result.wacc);
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(e.toString())));
    }
  }

  @override
  Widget build(BuildContext context) {
    final h = holding;
    final gain = h.gain;
    final muted = TextStyle(
      fontSize: 12,
      height: 1.35,
      color: context.appInkMuted,
    );
    return SurfaceCard(
      radius: 16,
      padding: const EdgeInsets.all(14),
      onTap: () => Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => ShareCalculatorScreen(
            symbol: h.symbol,
            units: h.units,
            wacc: h.wacc,
            salePrice: h.lastPrice,
          ),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      h.symbol,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: context.appInk,
                      ),
                    ),
                    if (h.companyName.isNotEmpty)
                      Text(
                        h.companyName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: muted,
                      ),
                    Text(
                      h.lastPrice > 0
                          ? '${_moneyFmt.format(h.units)} × ${_rs(h.lastPrice)}'
                          : '${_moneyFmt.format(h.units)} units',
                      style: muted,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(
                      h.lastPrice > 0 ? _rs(h.value) : 'No price',
                      textAlign: TextAlign.end,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: context.appInk,
                      ),
                    ),
                    if (gain != null)
                      Text(
                        _rs(gain, plus: true),
                        textAlign: TextAlign.end,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: _signColor(context, gain),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
          if (h.wacc != null) ...[
            const SizedBox(height: 4),
            Text(
              '${h.syncedWacc != null ? 'Average cost' : 'Your average cost'} '
              '${_rs(h.wacc!)}',
              style: muted,
            ),
          ],
          if (h.waccIsPartial)
            Text(
              'MeroShare has the cost of only '
              '${_moneyFmt.format(h.waccUnits)} of these shares.',
              style: muted,
            ),
          if (h.syncedWacc == null)
            TextButton(
              onPressed: () => _editCost(context),
              style: TextButton.styleFrom(
                foregroundColor: context.appAccent,
                minimumSize: const Size(44, 44),
                padding: EdgeInsets.zero,
              ),
              child: Text(
                h.manualWacc == null ? 'Add average cost' : 'Edit average cost',
              ),
            ),
        ],
      ),
    );
  }
}

class _CostDialog extends StatefulWidget {
  final Holding holding;
  const _CostDialog({required this.holding});

  @override
  State<_CostDialog> createState() => _CostDialogState();
}

class _CostDialogState extends State<_CostDialog> {
  late final _controller = TextEditingController(
    text: widget.holding.manualWacc?.toString() ?? '',
  );
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _save() {
    final value = double.tryParse(_controller.text.trim());
    if (value == null || !value.isFinite || value <= 0) {
      setState(() => _error = 'Enter a number above 0');
      return;
    }
    Navigator.pop(context, (wacc: value));
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: context.appSurface,
      title: Text('Average cost of ${widget.holding.symbol}'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'MeroShare has no cost for this share yet. If you confirm it '
              'later under My Purchase Source in MeroShare, that figure '
              'replaces yours.',
              style: TextStyle(fontSize: 13, color: context.appInkMuted),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _controller,
              autofocus: true,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              inputFormatters: [
                FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
                LengthLimitingTextInputFormatter(12),
              ],
              decoration: InputDecoration(
                labelText: 'Cost per share (Rs)',
                errorText: _error,
              ),
              onSubmitted: (_) => _save(),
            ),
          ],
        ),
      ),
      actions: [
        if (widget.holding.manualWacc != null)
          TextButton(
            onPressed: () => Navigator.pop(context, (wacc: null)),
            child: const Text('Remove'),
          ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        TextButton(onPressed: _save, child: const Text('Save')),
      ],
    );
  }
}

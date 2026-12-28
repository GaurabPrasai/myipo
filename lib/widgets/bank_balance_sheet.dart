import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../models/account.dart';
import '../models/bank_balance.dart';
import '../services/storage_service.dart';
import '../theme/app_theme.dart';
import 'shared_widgets.dart';

final NumberFormat _balanceFormat = NumberFormat('#,##0');
final DateFormat _balanceDateFormat = DateFormat('d MMM');

String _rs(num value) => 'Rs ${_balanceFormat.format(value)}';

/// One-line balance summary for an account card.
String bankBalanceLabel(BankBalance? balance) {
  if (balance == null) return 'Add bank balance';
  final date = _balanceDateFormat.format(balance.updatedAt);
  if (balance.held <= 0) {
    return 'Bank balance ${_rs(balance.amount)} · $date';
  }
  return '${_rs(balance.available)} left, ${_rs(balance.held)} held · $date';
}

/// Lets the user enter, change or remove the bank balance of [account].
Future<void> showBankBalanceSheet(
  BuildContext context, {
  required StorageService storage,
  required Account account,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    builder: (_) => _BankBalanceSheet(storage: storage, account: account),
  );
}

class _BankBalanceSheet extends StatefulWidget {
  final StorageService storage;
  final Account account;

  const _BankBalanceSheet({required this.storage, required this.account});

  @override
  State<_BankBalanceSheet> createState() => _BankBalanceSheetState();
}

class _BankBalanceSheetState extends State<_BankBalanceSheet> {
  late final TextEditingController _controller;
  late final BankBalance? _current;
  bool _saving = false;
  String? _error;

  int? get _value => int.tryParse(_controller.text);

  @override
  void initState() {
    super.initState();
    _current = widget.storage.getBankBalance(widget.account.id);
    final current = _current;
    _controller = TextEditingController(
      text: current == null ? '' : '${current.available.floor()}',
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _store(double? amount) async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      if (amount == null) {
        await widget.storage.deleteBankBalance(widget.account.id);
      } else {
        await widget.storage.saveBankBalance(
          widget.account.id,
          BankBalance(amount: amount, updatedAt: DateTime.now()),
        );
      }
      if (mounted) Navigator.pop(context);
    } on SecureStorageException catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = e.message;
      });
    }
  }

  void _save() {
    final value = _value;
    if (value != null) _store(value.toDouble());
  }

  @override
  Widget build(BuildContext context) {
    final bank = widget.account.bankName.trim();
    final held = _current?.held ?? 0;

    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: Container(
        decoration: BoxDecoration(
          color: context.appSurface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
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
                Text(
                  'Bank balance for ${widget.account.name}',
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w600,
                    color: context.appInk,
                  ),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                if (bank.isNotEmpty) ...[
                  const SizedBox(height: 3),
                  Text(
                    bank,
                    style: TextStyle(fontSize: 13, color: context.appInkMuted),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
                const SizedBox(height: 16),
                TextField(
                  key: const ValueKey('bank_balance_field'),
                  controller: _controller,
                  autofocus: true,
                  keyboardType: TextInputType.number,
                  inputFormatters: [
                    FilteringTextInputFormatter.digitsOnly,
                    LengthLimitingTextInputFormatter(10),
                  ],
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w600,
                    color: context.appInk,
                  ),
                  decoration: InputDecoration(
                    prefixText: 'Rs ',
                    hintText: '0',
                    errorText: _error,
                    errorMaxLines: 3,
                  ),
                  onChanged: (_) => setState(() {}),
                  onSubmitted: (_) => _save(),
                ),
                const SizedBox(height: 10),
                Text(
                  held > 0
                      ? '${_rs(held)} is counted as held by applications made in '
                            'this app. Saving a new balance clears that, so enter '
                            'what your bank shows as available now.'
                      : 'MeroShare does not share your bank balance, so enter the '
                            'available amount yourself. It is stored encrypted on '
                            'this device and only used to warn you before applying.',
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.4,
                    color: context.appInkMuted,
                  ),
                ),
                if (_current != null) ...[
                  const SizedBox(height: 4),
                  TextButton(
                    onPressed: _saving ? null : () => _store(null),
                    style: TextButton.styleFrom(
                      foregroundColor: context.appError,
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      minimumSize: const Size(44, 44),
                    ),
                    child: const Text('Remove balance'),
                  ),
                ],
                const SizedBox(height: 14),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: _saving
                            ? null
                            : () => Navigator.pop(context),
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size.fromHeight(50),
                        ),
                        child: const Text('Cancel'),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: ElevatedButton(
                        onPressed: _value == null || _saving ? null : _save,
                        style: ElevatedButton.styleFrom(
                          minimumSize: const Size.fromHeight(50),
                          backgroundColor: context.appButton,
                          foregroundColor: context.appOnButton,
                          disabledBackgroundColor: context.appSurfaceAlt,
                          disabledForegroundColor: context.appInkLight,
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
      ),
    );
  }
}

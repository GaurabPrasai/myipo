import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../models/account.dart';
import '../services/storage_service.dart';
import '../theme/app_theme.dart';
import '../widgets/account_form_sheet.dart';
import '../widgets/shared_widgets.dart';

class AccountsScreen extends StatefulWidget {
  final StorageService storage;
  const AccountsScreen({super.key, required this.storage});

  @override
  State<AccountsScreen> createState() => _AccountsScreenState();
}

class _AccountsScreenState extends State<AccountsScreen>
    with AutomaticKeepAliveClientMixin {
  List<Account> _accounts = [];

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() { super.initState(); _reload(); }

  void _reload() => setState(() => _accounts = widget.storage.getAccounts());

  Future<void> _openForm([Account? account]) async {
    HapticFeedback.lightImpact();
    final result = await showModalBottomSheet<Account>(
      context: context, isScrollControlled: true, backgroundColor: Colors.transparent,
      builder: (_) => AccountFormSheet(account: account, storage: widget.storage),
    );
    if (result != null) {
      _reload();
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(account == null ? '${result.name} added' : 'Changes saved')));
    }
  }

  Future<void> _delete(Account account) async {
    await widget.storage.deleteAccount(account.id);
    _reload();
    if (!mounted) return;
    HapticFeedback.mediumImpact();
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text('${account.name} removed'),
      action: SnackBarAction(label: 'Undo', textColor: Colors.white,
        onPressed: () async { await widget.storage.saveAccount(account); _reload(); }),
    ));
  }

  Future<void> _reorder(int oldIndex, int newIndex) async {
    HapticFeedback.selectionClick();
    setState(() {
      if (newIndex > oldIndex) newIndex--;
      final item = _accounts.removeAt(oldIndex);
      _accounts.insert(newIndex, item);
    });
    await widget.storage.reorderAccounts(_accounts);
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return Scaffold(
      backgroundColor: context.appBg,
      appBar: AppBar(
        title: const Text('Accounts'),
        actions: [
          if (_accounts.isNotEmpty)
            TextButton.icon(
              onPressed: () => _openForm(),
              icon: const Icon(Icons.add, size: 18),
              label: const Text('Add'),
              style: TextButton.styleFrom(foregroundColor: context.appAccent),
            ),
        ],
      ),
      body: _accounts.isEmpty
          ? EmptyState(
              icon: Icons.person_outline_rounded,
              title: 'No accounts yet',
              subtitle: 'Add your MeroShare accounts to apply and check results',
              action: ElevatedButton.icon(
                onPressed: () => _openForm(),
                icon: const Icon(Icons.add, size: 18),
                label: const Text('Add Account'),
              ),
            )
          : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 14, 20, 8),
                child: Row(children: [
                  const SectionHeader(title: 'Saved Accounts'),
                  const Spacer(),
                  Text('Swipe to remove · hold to reorder',
                    style: TextStyle(fontSize: 10, color: context.appInkLight)),
                ]),
              ),
              Expanded(child: ReorderableListView.builder(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 100),
                onReorder: _reorder,
                itemCount: _accounts.length,
                buildDefaultDragHandles: false,
                proxyDecorator: (child, _, animation) => AnimatedBuilder(
                  animation: animation,
                  builder: (ctx, c) => Material(
                    color: Colors.transparent, elevation: 6 * animation.value, shadowColor: Colors.black26, child: child),
                ),
                itemBuilder: (ctx, i) {
                  final a = _accounts[i];
                  return Padding(
                    key: ValueKey(a.id),
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Dismissible(
                      key: ValueKey('dismiss_${a.id}'),
                      direction: DismissDirection.endToStart,
                      background: _SwipeBg(),
                      onDismissed: (_) => _delete(a),
                      child: _AccountTile(account: a, index: i, onEdit: () => _openForm(a)),
                    ),
                  );
                },
              )),
            ]),
    );
  }
}

class _SwipeBg extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return Container(
      alignment: Alignment.centerRight,
      padding: const EdgeInsets.only(right: 20),
      decoration: BoxDecoration(
        color: context.appErrorLight,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: context.appError.withOpacity(0.2)),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(Icons.delete_outline_rounded, size: 18, color: context.appError),
        const SizedBox(width: 6),
        Text('Remove', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: context.appError)),
      ]),
    );
  }
}

class _AccountTile extends StatelessWidget {
  final Account account;
  final int index;
  final VoidCallback onEdit;
  const _AccountTile({super.key, required this.account, required this.index, required this.onEdit});

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: context.appSurface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: context.appBorder),
      ),
      child: Column(children: [
        // Main row
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 14, 8, 14),
          child: Row(children: [
            AppAvatar(name: account.name, size: 40),
            const SizedBox(width: 12),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(account.name, style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: context.appInk),
                overflow: TextOverflow.ellipsis),
              const SizedBox(height: 2),
              Text(account.maskedBoid, style: TextStyle(
                fontSize: 12, color: context.appInkMuted, fontFamily: 'monospace', letterSpacing: 0.5)),
            ])),
            ReorderableDragStartListener(
              index: index,
              child: Padding(
                padding: const EdgeInsets.all(10),
                child: Icon(Icons.drag_handle_rounded, size: 20, color: context.appInkLight),
              ),
            ),
          ]),
        ),
        FlatDivider(indent: 14),
        // Details row — overflow-safe
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
          child: Row(children: [
            // Chips with flexible width
            _SafeChip(label: 'CRN', value: account.crn),
            const SizedBox(width: 8),
            _SafeChip(label: 'Bank', value: account.bankId),
            const SizedBox(width: 8),
            _SafeChip(label: 'Bank CRN', value: account.bankCrn),
            const Spacer(),
            // Edit button
            TextButton(
              onPressed: onEdit,
              style: TextButton.styleFrom(
                foregroundColor: context.appInkMuted,
                textStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                minimumSize: Size.zero, tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: const Text('Edit'),
            ),
          ]),
        ),
      ]),
    );
  }
}

/// Overflow-safe chip: truncates value with ellipsis if too long
class _SafeChip extends StatelessWidget {
  final String label;
  final String value;
  const _SafeChip({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    return ConstrainedBox(
      // Max width prevents any single chip from causing overflow
      constraints: const BoxConstraints(maxWidth: 110),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
        decoration: BoxDecoration(
          color: context.appSurfaceAlt,
          borderRadius: BorderRadius.circular(6),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Text('$label  ', style: TextStyle(fontSize: 9, color: context.appInkLight, fontWeight: FontWeight.w500)),
          Flexible(child: Text(value,
            style: TextStyle(fontSize: 10, color: context.appInk, fontWeight: FontWeight.w700),
            overflow: TextOverflow.ellipsis, maxLines: 1)),
        ]),
      ),
    );
  }
}

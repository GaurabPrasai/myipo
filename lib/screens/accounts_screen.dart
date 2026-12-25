import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../models/account.dart';
import '../services/credential_store.dart';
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
    // Kept in memory only, so Undo can bring the password back too.
    final password = await CredentialStore.instance.readPassword(account.id);
    await widget.storage.deleteAccount(account.id);
    _reload();
    if (!mounted) return;
    HapticFeedback.mediumImpact();
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text('${account.name} removed'),
      action: SnackBarAction(label: 'Undo', textColor: Colors.white,
        onPressed: () async {
          await widget.storage.saveAccount(account);
          if (password != null) {
            await CredentialStore.instance.savePassword(account.id, password);
          }
          _reload();
        }),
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
        border: Border.all(color: context.appError.withValues(alpha: 0.2)),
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
            IconButton(
              onPressed: onEdit,
              icon: Icon(Icons.edit_outlined, size: 18, color: context.appInkMuted),
              tooltip: 'Edit account',
            ),
            ReorderableDragStartListener(
              index: index,
              child: Padding(
                padding: const EdgeInsets.all(10),
                child: Icon(Icons.drag_handle_rounded, size: 20, color: context.appInkLight),
              ),
            ),
          ]),
        ),
      ]),
    );
  }
}

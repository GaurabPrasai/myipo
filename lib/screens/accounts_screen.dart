import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../models/account.dart';
import '../services/ipo_api_service.dart';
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
  late int _lastAccountsRevision;
  late int _lastResetEpoch;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _lastAccountsRevision = widget.storage.accountsRevision;
    _lastResetEpoch = widget.storage.dataResetEpoch;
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
    final accountsRev = widget.storage.accountsRevision;
    final resetEpoch = widget.storage.dataResetEpoch;
    if (accountsRev == _lastAccountsRevision &&
        resetEpoch == _lastResetEpoch) {
      return;
    }
    _lastAccountsRevision = accountsRev;
    _lastResetEpoch = resetEpoch;
    _reload();
  }

  void _reload() {
    if (!mounted) return;
    setState(
      () => _accounts = List<Account>.of(widget.storage.getAccounts()),
    );
  }

  Future<void> _openForm([Account? account]) async {
    HapticFeedback.lightImpact();
    final result = await showModalBottomSheet<Account>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (_) =>
          AccountFormSheet(account: account, storage: widget.storage),
    );
    if (result != null) {
      _reload();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              account == null ? '${result.name} added' : 'Changes saved',
            ),
          ),
        );
      }
    }
  }

  Future<void> _delete(Account account) async {
    final originalIndex = _accounts.indexWhere((a) => a.id == account.id);
    IpoApiService.instance.invalidateToken(account);
    try {
      await widget.storage.deleteAccount(account.id);
    } catch (_) {
      _reload();
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(content: Text('Could not remove ${account.name}')),
        );
      return;
    }
    _reload();
    if (!mounted) return;
    HapticFeedback.mediumImpact();
    final messenger = ScaffoldMessenger.of(context);
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          persist: false,
          content: Text('${account.name} removed'),
          action: SnackBarAction(
            label: 'Undo',
            textColor: Colors.white,
            onPressed: () async {
              try {
                await widget.storage.saveAccount(account);
                if (originalIndex >= 0) {
                  final updated = List<Account>.of(
                    widget.storage.getAccounts(),
                  );
                  final savedIdx = updated.indexWhere(
                    (a) => a.id == account.id,
                  );
                  if (savedIdx >= 0 && savedIdx != originalIndex) {
                    final restored = updated.removeAt(savedIdx);
                    updated.insert(
                      originalIndex.clamp(0, updated.length),
                      restored,
                    );
                    await widget.storage.reorderAccounts(updated);
                  }
                }
                _reload();
              } on SecureStorageException catch (e) {
                if (!mounted) return;
                messenger
                  ..hideCurrentSnackBar()
                  ..showSnackBar(SnackBar(content: Text(e.message)));
              }
            },
          ),
        ),
      );
  }

  Future<void> _reorder(int oldIndex, int newIndex) async {
    HapticFeedback.selectionClick();
    setState(() {
      final item = _accounts.removeAt(oldIndex);
      _accounts.insert(newIndex.clamp(0, _accounts.length), item);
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
          ? _buildEmptyState(context)
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                  child: _SummaryCard(accounts: _accounts),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 14, 20, 8),
                  child: Row(
                    children: [
                      Text(
                        'SAVED ACCOUNTS',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 1.15,
                          color: context.appInkMuted,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          'Swipe to remove · drag to reorder',
                          textAlign: TextAlign.end,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11,
                            color: context.appInkMuted,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: ReorderableListView.builder(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 100),
                    onReorderItem: _reorder,
                    itemCount: _accounts.length,
                    buildDefaultDragHandles: false,
                    proxyDecorator: (child, _, animation) => AnimatedBuilder(
                      animation: animation,
                      builder: (ctx, c) => Material(
                        color: Colors.transparent,
                        elevation: 6 * animation.value,
                        shadowColor: Colors.black26,
                        child: child,
                      ),
                    ),
                    itemBuilder: (ctx, i) {
                      final a = _accounts[i];
                      return Padding(
                        key: ValueKey(a.id),
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Dismissible(
                          key: ValueKey('dismiss_${a.id}'),
                          direction: DismissDirection.endToStart,
                          background: const _SwipeBg(),
                          onDismissed: (_) => _delete(a),
                          child: _AccountTile(
                            account: a,
                            index: i,
                            onEdit: () => _openForm(a),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
    );
  }

  Widget _buildEmptyState(BuildContext context) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            EmptyState(
              icon: Icons.person_outline_rounded,
              title: 'No accounts yet',
              subtitle:
                  'Add your MeroShare accounts to apply for IPOs and check allotment results in one place.',
              action: ElevatedButton.icon(
                onPressed: () => _openForm(),
                icon: const Icon(Icons.add, size: 18),
                label: const Text('Add account'),
              ),
            ),
            const SizedBox(height: 8),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 320),
              child: const NoticeBanner(
                icon: Icons.shield_outlined,
                message:
                    'Credentials are stored encrypted on this device and sent only to MeroShare.',
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ── Summary card ─────────────────────────────────────────────────────────────

class _SummaryCard extends StatelessWidget {
  final List<Account> accounts;
  const _SummaryCard({required this.accounts});

  @override
  Widget build(BuildContext context) {
    final ready = accounts.where((a) => a.isReadyToApply).length;
    final attention = accounts.length - ready;
    final allGood = attention == 0;
    final tint = allGood ? context.appSuccess : context.appWarning;
    final tintBg = allGood ? context.appSuccessLight : context.appWarningLight;

    return SurfaceCard(
      radius: 14,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: tintBg,
              borderRadius: BorderRadius.circular(11),
            ),
            child: Icon(
              allGood
                  ? Icons.verified_user_outlined
                  : Icons.warning_amber_rounded,
              size: 18,
              color: tint,
            ),
          ),
          const SizedBox(width: 11),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${accounts.length} ${accounts.length == 1 ? 'account' : 'accounts'} · $ready ready',
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: context.appInk,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 2),
                Text(
                  allGood
                      ? 'All accounts are ready for bulk apply'
                      : '$attention ${attention == 1 ? 'account needs' : 'accounts need'} verification or renewal',
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w500,
                    color: allGood ? context.appInkMuted : context.appWarning,
                  ),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// ── Swipe background ─────────────────────────────────────────────────────────

class _SwipeBg extends StatelessWidget {
  const _SwipeBg();

  @override
  Widget build(BuildContext context) {
    return Container(
      alignment: Alignment.centerRight,
      padding: const EdgeInsets.only(right: 20),
      decoration: BoxDecoration(
        color: context.appErrorLight,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: context.appError.withValues(alpha: 0.2)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.delete_outline_rounded, size: 18, color: context.appError),
          const SizedBox(width: 6),
          Text(
            'Remove',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: context.appError,
            ),
          ),
        ],
      ),
    );
  }
}

// ── Account tile ─────────────────────────────────────────────────────────────

class _AccountTile extends StatelessWidget {
  final Account account;
  final int index;
  final VoidCallback onEdit;
  const _AccountTile({
    required this.account,
    required this.index,
    required this.onEdit,
  });

  @override
  Widget build(BuildContext context) {
    final dematLabel =
        account.demat.isNotEmpty ? account.maskedDemat : 'DEMAT not set';
    final hasDp = account.dpName.isNotEmpty;

    return SurfaceCard(
      radius: 14,
      padding: EdgeInsets.zero,
      onTap: onEdit,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 12, 4, 12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AppAvatar(name: account.name, size: 40),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    account.name,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: context.appInk,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 5),
                  Wrap(
                    spacing: 5,
                    runSpacing: 4,
                    children: [
                      if (!account.isVerified)
                        const StatusBadge(
                          label: 'Needs verification',
                          type: StatusType.warning,
                          icon: Icons.warning_amber_rounded,
                        )
                      else if (!account.hasExpiryWarning)
                        const StatusBadge(
                          label: 'Verified',
                          type: StatusType.success,
                          icon: Icons.verified_outlined,
                        ),
                      if (account.passwordExpired)
                        const StatusBadge(
                          label: 'Password expired',
                          type: StatusType.error,
                          icon: Icons.vpn_key_rounded,
                        ),
                      if (account.accountExpired)
                        const StatusBadge(
                          label: 'Account expired',
                          type: StatusType.error,
                          icon: Icons.lock_rounded,
                        ),
                      if (account.dematExpired)
                        const StatusBadge(
                          label: 'DEMAT expired',
                          type: StatusType.error,
                          icon: Icons.credit_card_rounded,
                        ),
                    ],
                  ),
                  const SizedBox(height: 7),
                  Text(
                    '${account.maskedBoid} · $dematLabel',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontFamily: 'monospace',
                      letterSpacing: 0.4,
                      color: context.appInkMuted,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 3),
                  Row(
                    children: [
                      Icon(
                        Icons.account_balance_outlined,
                        size: 12,
                        color: hasDp
                            ? context.appInkMuted
                            : context.appInkLight,
                      ),
                      const SizedBox(width: 4),
                      Expanded(
                        child: Text(
                          hasDp ? account.dpName : 'DP not set',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w500,
                            color: hasDp
                                ? context.appInkMuted
                                : context.appInkLight,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            IconButton(
              onPressed: onEdit,
              icon: Icon(
                Icons.edit_outlined,
                size: 18,
                color: context.appInkMuted,
              ),
              tooltip: 'Edit account',
              constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
              padding: EdgeInsets.zero,
            ),
            ReorderableDragStartListener(
              index: index,
              child: SizedBox(
                width: 44,
                height: 44,
                child: Center(
                  child: Icon(
                    Icons.drag_handle_rounded,
                    size: 20,
                    color: context.appInkLight,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../models/account.dart';
import '../models/bank_balance.dart';
import '../services/ipo_api_service.dart';
import '../services/storage_service.dart';
import '../theme/app_theme.dart';
import '../widgets/account_form_sheet.dart';
import '../widgets/app_header.dart';
import '../widgets/bank_balance_sheet.dart';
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
  late int _lastBankBalancesRevision;
  late int _lastResetEpoch;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _lastAccountsRevision = widget.storage.accountsRevision;
    _lastBankBalancesRevision = widget.storage.bankBalancesRevision;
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
    final balancesRev = widget.storage.bankBalancesRevision;
    final resetEpoch = widget.storage.dataResetEpoch;
    if (accountsRev == _lastAccountsRevision &&
        balancesRev == _lastBankBalancesRevision &&
        resetEpoch == _lastResetEpoch) {
      return;
    }
    _lastAccountsRevision = accountsRev;
    _lastBankBalancesRevision = balancesRev;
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
    final balance = widget.storage.getBankBalance(account.id);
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
            onPressed: () async {
              try {
                await widget.storage.saveAccount(account);
                if (balance != null) {
                  await widget.storage.saveBankBalance(account.id, balance);
                }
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

  String _subtitleForCounts() {
    if (_accounts.isEmpty) {
      return 'Add your MeroShare accounts here.';
    }
    final ready = _accounts.where((a) => a.isReadyToApply).length;
    final total = _accounts.length;
    return '$ready of $total ${total == 1 ? 'is' : 'are'} ready to apply.';
  }

  Widget _buildAddButton(BuildContext context) {
    return ElevatedButton.icon(
      onPressed: () => _openForm(),
      icon: const Icon(Icons.add_rounded, size: 18),
      label: const Text('Add'),
      style: ElevatedButton.styleFrom(
        backgroundColor: context.appButton,
        foregroundColor: context.appOnButton,
        elevation: 0,
        shadowColor: Colors.transparent,
        minimumSize: const Size(0, 44),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
        ),
        textStyle: AppTheme.sans(
          fontSize: 13,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final pageHeader = PageTitle(
      title: 'Accounts',
      subtitle: _subtitleForCounts(),
      trailing: _accounts.isNotEmpty ? _buildAddButton(context) : null,
    );

    return Scaffold(
      backgroundColor: context.appBg,
      appBar: AppHeader(storage: widget.storage),
      body: _accounts.isEmpty
          ? _buildEmptyState(context, pageHeader)
          : ReorderableListView.builder(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 28),
              onReorderItem: _reorder,
              itemCount: _accounts.length,
              buildDefaultDragHandles: false,
              proxyDecorator: (child, _, _) => Material(
                color: Colors.transparent,
                elevation: 0,
                child: child,
              ),
              header: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  pageHeader,
                  const SizedBox(height: 16),
                  _SummaryCard(accounts: _accounts),
                  const SizedBox(height: 20),
                  const SectionHeader(title: 'Saved accounts'),
                  const SizedBox(height: 4),
                  Text(
                    'Swipe to remove · drag to reorder',
                    style: TextStyle(
                      fontSize: 12,
                      color: context.appInkMuted,
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
              ),
              itemBuilder: (ctx, i) {
                final a = _accounts[i];
                return Padding(
                  key: ValueKey(a.id),
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Dismissible(
                    key: ValueKey('dismiss_${a.id}'),
                    direction: DismissDirection.endToStart,
                    background: const _SwipeBg(),
                    onDismissed: (_) => _delete(a),
                    child: _AccountTile(
                      account: a,
                      index: i,
                      onEdit: () => _openForm(a),
                      balance: widget.storage.getBankBalance(a.id),
                      onEditBalance: () => showBankBalanceSheet(
                        context,
                        storage: widget.storage,
                        account: a,
                      ),
                    ),
                  ),
                );
              },
            ),
    );
  }

  Widget _buildEmptyState(BuildContext context, Widget pageHeader) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 28),
      children: [
        pageHeader,
        const SizedBox(height: 20),
        SurfaceCard(
          radius: 18,
          padding: EdgeInsets.zero,
          child: EmptyState(
            icon: Icons.person_outline_rounded,
            title: 'No accounts yet',
            subtitle:
                'Add your MeroShare accounts to apply for IPOs and check allotment results in one place.',
            action: ElevatedButton.icon(
              onPressed: () => _openForm(),
              icon: const Icon(Icons.add_rounded, size: 18),
              label: const Text('Add account'),
            ),
          ),
        ),
        const SizedBox(height: 12),
        const NoticeBanner(
          icon: Icons.shield_outlined,
          message:
              'Credentials are stored encrypted on this device and sent only to MeroShare.',
        ),
      ],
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
      radius: 18,
      padding: const EdgeInsets.all(14),
      child: Row(
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: tintBg,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(
              allGood
                  ? Icons.verified_user_outlined
                  : Icons.warning_amber_rounded,
              size: 19,
              color: tint,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${accounts.length} ${accounts.length == 1 ? 'account' : 'accounts'} · $ready ready',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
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
                    fontSize: 12,
                    height: 1.35,
                    fontWeight: allGood ? FontWeight.w400 : FontWeight.w500,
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
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: context.appError.withValues(alpha: 0.25)),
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
  final BankBalance? balance;
  final VoidCallback onEditBalance;
  const _AccountTile({
    required this.account,
    required this.index,
    required this.onEdit,
    required this.balance,
    required this.onEditBalance,
  });

  String _institutionLabel() {
    final dp = account.dpName.trim();
    final bank = account.bankName.trim();
    if (dp.isNotEmpty && bank.isNotEmpty && bank.toLowerCase() != dp.toLowerCase()) {
      return '$dp · $bank';
    }
    if (dp.isNotEmpty) return dp;
    if (bank.isNotEmpty) return bank;
    return 'DP not set';
  }

  @override
  Widget build(BuildContext context) {
    final dematLabel =
        account.demat.isNotEmpty ? account.maskedDemat : 'DEMAT not set';
    final hasInstitution =
        account.dpName.trim().isNotEmpty || account.bankName.trim().isNotEmpty;
    final badges = <Widget>[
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
    ];

    return SurfaceCard(
      radius: 16,
      padding: EdgeInsets.zero,
      onTap: onEdit,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 4, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                AppAvatar(name: account.name, size: 38),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        account.name,
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: context.appInk,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 3),
                      Text(
                        '${account.maskedBoid} · $dematLabel',
                        style: TextStyle(
                          fontSize: 12,
                          color: context.appInkMuted,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 2),
                      Text(
                        _institutionLabel(),
                        style: TextStyle(
                          fontSize: 12,
                          color: hasInstitution
                              ? context.appInkMuted
                              : context.appInkLight,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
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
                  constraints: const BoxConstraints(
                    minWidth: 44,
                    minHeight: 44,
                  ),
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
            if (badges.isNotEmpty) ...[
              const SizedBox(height: 10),
              Padding(
                padding: const EdgeInsets.only(right: 10),
                child: Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: badges,
                ),
              ),
            ],
            const SizedBox(height: 4),
            InkWell(
              key: ValueKey('bank_balance_${account.id}'),
              onTap: onEditBalance,
              borderRadius: BorderRadius.circular(10),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 44),
                child: Row(
                  children: [
                    Icon(
                      Icons.account_balance_wallet_outlined,
                      size: 16,
                      color: balance == null
                          ? context.appInkLight
                          : context.appInkMuted,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        bankBalanceLabel(balance),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                          color: context.appInkMuted,
                        ),
                      ),
                    ),
                    Icon(
                      Icons.chevron_right_rounded,
                      size: 18,
                      color: context.appInkLight,
                    ),
                    const SizedBox(width: 10),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

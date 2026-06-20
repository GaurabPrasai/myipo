import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import '../models/account.dart';
import '../models/ipo.dart';
import '../services/ipo_api_service.dart';
import '../services/storage_service.dart';
import '../theme/app_theme.dart';
import '../widgets/shared_widgets.dart';

class BulkApplyScreen extends StatefulWidget {
  final StorageService storage;
  const BulkApplyScreen({super.key, required this.storage});

  @override
  State<BulkApplyScreen> createState() => _BulkApplyScreenState();
}

class _BulkApplyScreenState extends State<BulkApplyScreen>
    with AutomaticKeepAliveClientMixin {
  List<Ipo> _ipos = [];
  Ipo? _selectedIpo;
  final Set<String> _selectedAccounts = {};
  bool _loading = true;
  bool _applying = false;
  Map<String, ApplyResult> _results = {};
  String? _error;
  int _doneCount = 0;

  @override
  bool get wantKeepAlive => true;

  List<Account> get _accounts => widget.storage.getAccounts();

  @override
  void initState() {
    super.initState();
    _selectedAccounts.addAll(_accounts.map((a) => a.id));
    _loadIpos();
  }

  Future<void> _loadIpos() async {
    // Show cache first
    final cached = widget.storage.getCachedOpenIpos();
    if (cached != null && cached.isNotEmpty) {
      setState(() {
        _ipos = cached;
        _selectedIpo = cached.first;
        _selectedAccounts.addAll(_accounts.map((a) => a.id));
        _loading = false;
      });
    }
    try {
      final ipos = await IpoApiService.instance.fetchOpenIpos();
      if (mounted) {
        setState(() {
          _ipos = ipos;
          if (_selectedIpo == null ||
              !ipos.any((i) => i.id == _selectedIpo!.id)) {
            _selectedIpo = ipos.isNotEmpty ? ipos.first : null;
          }
          _selectedAccounts.addAll(_accounts.map((a) => a.id));
          _loading = false;
          _error = null;
        });
      }
    } catch (e) {
      if (mounted && _ipos.isEmpty) {
        setState(() {
          _error = e.toString();
          _loading = false;
        });
      }
    }
  }

  void _toggleAccount(String id) {
    HapticFeedback.selectionClick();
    setState(() {
      if (_selectedAccounts.contains(id)) {
        _selectedAccounts.remove(id);
      } else {
        _selectedAccounts.add(id);
      }
    });
  }

  void _toggleAll() {
    HapticFeedback.selectionClick();
    final accounts = _accounts;
    setState(() {
      if (_selectedAccounts.length == accounts.length) {
        _selectedAccounts.clear();
      } else {
        _selectedAccounts.addAll(accounts.map((a) => a.id));
      }
    });
  }

  Future<void> _applyAll() async {
    if (_selectedIpo == null || _selectedAccounts.isEmpty) return;

    final confirm = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _ConfirmSheet(
        ipo: _selectedIpo!,
        count: _selectedAccounts.length,
      ),
    );
    if (confirm != true || !mounted) return;

    HapticFeedback.mediumImpact();
    setState(() {
      _applying = true;
      _results = {};
      _doneCount = 0;
    });

    final accounts =
        _accounts.where((a) => _selectedAccounts.contains(a.id)).toList();
    for (final account in accounts) {
      final result = await IpoApiService.instance.applyIpo(
        account: account,
        ipo: _selectedIpo!,
      );
      if (!mounted) return;
      setState(() {
        _results[account.id] = result;
        _doneCount++;
      });
      if (result.success) HapticFeedback.lightImpact();
    }

    // Final haptic summary
    final anyFailed = _results.values.any((r) => !r.success);
    if (!anyFailed) {
      HapticFeedback.heavyImpact();
    } else {
      HapticFeedback.vibrate();
    }

    setState(() => _applying = false);
  }

  int get _successCount => _results.values.where((r) => r.success).length;
  int get _failCount    => _results.values.where((r) => !r.success).length;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final accounts = _accounts;
    final allSelected =
        accounts.isNotEmpty && _selectedAccounts.length == accounts.length;

    return Scaffold(
      backgroundColor: context.appBg,
      appBar: AppBar(
        title: const Text('Bulk Apply'),
        actions: [
          if (!_loading)
            IconButton(
              icon: const Icon(Icons.refresh_rounded, size: 20),
              onPressed: _loadIpos,
              tooltip: 'Refresh IPOs',
            ),
        ],
      ),
      body: _loading
          ? const Center(child: AppSpinner(size: 28))
          : _error != null && _ipos.isEmpty
              ? EmptyState(
                  icon: Icons.wifi_off_rounded,
                  title: 'Could not load IPOs',
                  subtitle: 'Check your connection and retry',
                  action: ElevatedButton(
                    onPressed: _loadIpos,
                    child: const Text('Retry'),
                  ),
                )
              : _ipos.isEmpty
                  ? const EmptyState(
                      icon: Icons.inbox_outlined,
                      title: 'No IPOs open',
                      subtitle: 'Check back when a new IPO opens',
                    )
                  : accounts.isEmpty
                      ? const EmptyState(
                          icon: Icons.person_outline_rounded,
                          title: 'No accounts added',
                          subtitle:
                              'Go to Accounts tab and add your MeroShare accounts first',
                        )
                      : Column(
                          children: [
                            // Progress bar when applying
                            if (_applying)
                              _ProgressBar(
                                done: _doneCount,
                                total: _selectedAccounts.length,
                              ),

                            Expanded(
                              child: SingleChildScrollView(
                                padding:
                                    const EdgeInsets.fromLTRB(16, 12, 16, 0),
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.start,
                                  children: [
                                    // ── Result summary ──────────────────
                                    if (_results.isNotEmpty && !_applying)
                                      _ApplySummary(
                                        success: _successCount,
                                        failed: _failCount,
                                      ),
                                    if (_results.isNotEmpty && !_applying)
                                      const SizedBox(height: 20),

                                    // ── IPO selector ─────────────────────
                                    const SectionHeader(title: 'Select IPO'),
                                    const SizedBox(height: 10),
                                    ..._ipos.map((ipo) => Padding(
                                          padding:
                                              const EdgeInsets.only(bottom: 8),
                                          child: _IpoSelector(
                                            ipo: ipo,
                                            selected:
                                                _selectedIpo?.id == ipo.id,
                                            onTap: _applying
                                                ? null
                                                : () => setState(
                                                    () => _selectedIpo = ipo),
                                          ),
                                        )),

                                    const SizedBox(height: 20),

                                    // ── Accounts ──────────────────────────
                                    SectionHeader(
                                      title: 'Accounts',
                                      trailing: GestureDetector(
                                        onTap: _applying ? null : _toggleAll,
                                        child: Text(
                                          allSelected
                                              ? 'Deselect All'
                                              : 'Select All',
                                          style: TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.w600,
                                            color: _applying
                                                ? context.appInkLight
                                                : context.appAccent,
                                          ),
                                        ),
                                      ),
                                    ),
                                    const SizedBox(height: 10),
                                    _AccountList(
                                      accounts: accounts,
                                      selected: _selectedAccounts,
                                      results: _results,
                                      applying: _applying,
                                      onToggle: _applying
                                          ? null
                                          : _toggleAccount,
                                    ),
                                    const SizedBox(height: 100),
                                  ],
                                ),
                              ),
                            ),

                            // ── Bottom action bar ──────────────────────
                            _BottomBar(
                              selectedCount: _selectedAccounts.length,
                              selectedIpo: _selectedIpo,
                              applying: _applying,
                              hasResults: _results.isNotEmpty,
                              onApply: _applyAll,
                              onClear: () =>
                                  setState(() => _results.clear()),
                            ),
                          ],
                        ),
    );
  }
}

// ── Sub-widgets ───────────────────────────────────────────────────────────────

class _ProgressBar extends StatelessWidget {
  final int done;
  final int total;
  const _ProgressBar({required this.done, required this.total});

  @override
  Widget build(BuildContext context) {
    final pct = total == 0 ? 0.0 : done / total;
    return Column(
      children: [
        LinearProgressIndicator(
          value: pct,
          backgroundColor: context.appBorder,
          color: context.appAccent,
          minHeight: 2,
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Row(
            children: [
              const AppSpinner(size: 12),
              const SizedBox(width: 8),
              Text(
                'Applying $done of $total...',
                style: TextStyle(
                    fontSize: 12, color: context.appInkMuted),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _ApplySummary extends StatelessWidget {
  final int success;
  final int failed;
  const _ApplySummary({required this.success, required this.failed});

  @override
  Widget build(BuildContext context) {
    final allOk = failed == 0;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: allOk ? context.appSuccessLight : context.appWarningLight,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: allOk
              ? context.appSuccess.withValues(alpha: 0.3)
              : context.appWarning.withValues(alpha: 0.3),
        ),
      ),
      child: Row(
        children: [
          Icon(
            allOk ? Icons.check_circle_outline : Icons.warning_amber_rounded,
            size: 18,
            color: allOk ? context.appSuccess : context.appWarning,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              allOk
                  ? '$success application${success > 1 ? 's' : ''} submitted successfully'
                  : '$success succeeded · $failed failed — tap failed accounts to retry',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w500,
                color: allOk ? context.appSuccess : context.appWarning,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _AccountList extends StatelessWidget {
  final List<Account> accounts;
  final Set<String> selected;
  final Map<String, ApplyResult> results;
  final bool applying;
  final void Function(String)? onToggle;

  const _AccountList({
    required this.accounts,
    required this.selected,
    required this.results,
    required this.applying,
    required this.onToggle,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: context.appSurface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: context.appBorder),
      ),
      child: Column(
        children: accounts.asMap().entries.map((e) {
          final account = e.value;
          final isSelected = selected.contains(account.id);
          final result = results[account.id];
          final isLoading = applying &&
              !results.containsKey(account.id) &&
              selected.contains(account.id);

          return Column(
            children: [
              if (e.key > 0) const FlatDivider(indent: 16),
              _AccountApplyTile(
                account: account,
                selected: isSelected,
                result: result,
                loading: isLoading,
                onTap: onToggle != null ? () => onToggle!(account.id) : null,
              ),
            ],
          );
        }).toList(),
      ),
    );
  }
}

class _AccountApplyTile extends StatelessWidget {
  final Account account;
  final bool selected;
  final ApplyResult? result;
  final bool loading;
  final VoidCallback? onTap;

  const _AccountApplyTile({
    required this.account,
    required this.selected,
    this.result,
    required this.loading,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    Color? tileColor;
    if (result != null) {
      tileColor = result!.success
          ? context.appSuccess.withValues(alpha: 0.04)
          : context.appError.withValues(alpha: 0.04);
    }

    return Material(
      color: tileColor ?? Colors.transparent,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
          child: Row(
            children: [
              // Checkbox
              AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                width: 20,
                height: 20,
                decoration: BoxDecoration(
                  color: selected ? context.appInk : Colors.transparent,
                  borderRadius: BorderRadius.circular(5),
                  border: Border.all(
                    color: selected ? context.appInk : context.appBorder,
                    width: 1.5,
                  ),
                ),
                child: selected
                    ? const Icon(Icons.check, size: 13, color: Colors.white)
                    : null,
              ),
              const SizedBox(width: 12),

              // Avatar
              _Avatar(name: account.name, size: 36),
              const SizedBox(width: 10),

              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      account.name,
                      style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w500,
                          color: context.appInk),
                    ),
                    Text(
                      account.maskedBoid,
                      style: TextStyle(
                          fontSize: 11, color: context.appInkMuted),
                    ),
                  ],
                ),
              ),

              // Status
              if (loading)
                const AppSpinner(size: 16)
              else if (result != null)
                _ResultPill(success: result!.success),
            ],
          ),
        ),
      ),
    );
  }
}

class _ResultPill extends StatelessWidget {
  final bool success;
  const _ResultPill({required this.success});

  @override
  Widget build(BuildContext context) {
    return AnimatedContainer(
      duration: const Duration(milliseconds: 300),
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: success ? context.appSuccessLight : context.appErrorLight,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            success ? Icons.check_rounded : Icons.close_rounded,
            size: 12,
            color: success ? context.appSuccess : context.appError,
          ),
          const SizedBox(width: 4),
          Text(
            success ? 'Applied' : 'Failed',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: success ? context.appSuccess : context.appError,
            ),
          ),
        ],
      ),
    );
  }
}

class _IpoSelector extends StatelessWidget {
  final Ipo ipo;
  final bool selected;
  final VoidCallback? onTap;

  const _IpoSelector({
    required this.ipo,
    required this.selected,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final fmt = DateFormat('MMM d');
    final isUrgent = ipo.closingUrgent;

    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: const EdgeInsets.all(13),
        decoration: BoxDecoration(
          color: selected ? context.appAccentLight : context.appSurface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: selected
                ? context.appAccent
                : isUrgent
                    ? context.appWarning.withValues(alpha: 0.4)
                    : context.appBorder,
            width: selected ? 1.5 : 1,
          ),
        ),
        child: Row(
          children: [
            // Radio dot
            AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              width: 18,
              height: 18,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(
                  color: selected ? context.appAccent : context.appBorder,
                  width: 1.5,
                ),
                color: selected ? context.appAccent : Colors.transparent,
              ),
              child: selected
                  ? const Icon(Icons.check, size: 11, color: Colors.white)
                  : null,
            ),
            const SizedBox(width: 12),

            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    ipo.companyName,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: selected ? context.appAccent : context.appInk,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '${ipo.symbol} · Rs. ${ipo.sharePrice.toStringAsFixed(0)} · Closes ${fmt.format(ipo.closeDate)}',
                    style: TextStyle(
                      fontSize: 12,
                      color: selected ? context.appAccent : context.appInkMuted,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),

            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                TagChip(
                  label: ipo.type,
                  color: selected ? context.appAccent : context.appInkMuted,
                  bgColor: selected
                      ? context.appAccent.withValues(alpha: 0.15)
                      : context.appSurfaceAlt,
                ),
                if (isUrgent) ...[
                  const SizedBox(height: 4),
                  Text(
                    '⚡ Urgent',
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                      color: context.appWarning,
                    ),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _BottomBar extends StatelessWidget {
  final int selectedCount;
  final Ipo? selectedIpo;
  final bool applying;
  final bool hasResults;
  final VoidCallback onApply;
  final VoidCallback onClear;

  const _BottomBar({
    required this.selectedCount,
    required this.selectedIpo,
    required this.applying,
    required this.hasResults,
    required this.onApply,
    required this.onClear,
  });

  @override
  Widget build(BuildContext context) {
    final canApply = selectedCount > 0 && selectedIpo != null && !applying;
    final bottom = MediaQuery.of(context).padding.bottom;

    return Container(
      decoration: BoxDecoration(
        color: context.appSurface,
        border: Border(top: BorderSide(color: context.appBorder, width: 0.5)),
      ),
      padding: EdgeInsets.fromLTRB(16, 12, 16, 12 + bottom),
      child: Row(
        children: [
          if (hasResults && !applying)
            Padding(
              padding: const EdgeInsets.only(right: 10),
              child: OutlinedButton(
                onPressed: onClear,
                style: OutlinedButton.styleFrom(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
                ),
                child: const Text('Clear'),
              ),
            ),
          Expanded(
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 200),
              child: ElevatedButton(
                key: ValueKey(canApply),
                onPressed: canApply ? onApply : null,
                style: ElevatedButton.styleFrom(
                  backgroundColor:
                      canApply ? context.appInk : context.appSurfaceAlt,
                  foregroundColor:
                      canApply ? Colors.white : context.appInkLight,
                  minimumSize: const Size.fromHeight(48),
                ),
                child: applying
                    ? Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: const [
                          AppSpinner(size: 16),
                          SizedBox(width: 10),
                          Text('Applying...'),
                        ],
                      )
                    : Text(
                        selectedCount == 0
                            ? 'Select accounts to apply'
                            : 'Apply  ·  $selectedCount account${selectedCount > 1 ? 's' : ''}',
                      ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ConfirmSheet extends StatelessWidget {
  final Ipo ipo;
  final int count;
  const _ConfirmSheet({required this.ipo, required this.count});

  @override
  Widget build(BuildContext context) {
    final totalInvest = ipo.sharePrice * ipo.minShares * count;
    return Container(
      decoration: BoxDecoration(
        color: context.appSurface,
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      padding: EdgeInsets.fromLTRB(
          24, 0, 24, 24 + MediaQuery.of(context).padding.bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Center(
            child: Container(
              margin: const EdgeInsets.symmetric(vertical: 12),
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: context.appBorder,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
          const SizedBox(height: 4),
          const Text('Confirm',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
          const SizedBox(height: 12),

          // Summary card
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: context.appSurfaceAlt,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Column(
              children: [
                _ConfirmRow(label: 'Company', value: ipo.companyName),
                const SizedBox(height: 8),
                _ConfirmRow(label: 'Symbol', value: ipo.symbol),
                const SizedBox(height: 8),
                _ConfirmRow(label: 'Type', value: ipo.type),
                const SizedBox(height: 8),
                _ConfirmRow(
                    label: 'Share price',
                    value: 'Rs. ${ipo.sharePrice.toStringAsFixed(0)}'),
                const SizedBox(height: 8),
                _ConfirmRow(label: 'Accounts', value: '$count'),
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 10),
                  child: FlatDivider(),
                ),
                _ConfirmRow(
                  label: 'Total investment',
                  value: 'Rs. ${totalInvest.toStringAsFixed(0)}',
                  bold: true,
                ),
              ],
            ),
          ),
          const SizedBox(height: 20),

          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: const Text('Cancel'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: ElevatedButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: const Text('Apply Now'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _ConfirmRow extends StatelessWidget {
  final String label;
  final String value;
  final bool bold;
  const _ConfirmRow(
      {required this.label, required this.value, this.bold = false});

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(label,
            style: TextStyle(fontSize: 13, color: context.appInkMuted)),
        Text(
          value,
          style: TextStyle(
            fontSize: 13,
            fontWeight: bold ? FontWeight.w700 : FontWeight.w500,
            color: context.appInk,
          ),
        ),
      ],
    );
  }
}

class _Avatar extends StatelessWidget {
  final String name;
  final double size;
  const _Avatar({required this.name, required this.size});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
          color: context.appSurfaceAlt, shape: BoxShape.circle),
      alignment: Alignment.center,
      child: Text(
        name.isNotEmpty ? name[0].toUpperCase() : '?',
        style: TextStyle(
          fontSize: size * 0.4,
          fontWeight: FontWeight.w700,
          color: context.appInk,
        ),
      ),
    );
  }
}

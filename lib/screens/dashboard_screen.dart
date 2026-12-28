import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../app_tabs.dart';
import '../models/account.dart';
import '../models/ipo.dart';
import '../models/portfolio.dart';
import '../services/feed_service.dart';
import '../services/ipo_api_service.dart';
import '../services/notification_service.dart';
import '../services/storage_service.dart';
import '../theme/app_theme.dart';
import '../utils/portfolio_math.dart';
import '../widgets/app_header.dart';
import '../widgets/shared_widgets.dart';

final NumberFormat _dashMoneyFmt = NumberFormat('#,##0.00', 'en_US');
final NumberFormat _dashIntFmt = NumberFormat('#,##0', 'en_US');
final DateFormat _dashShortDateFmt = DateFormat('d MMM');

class DashboardScreen extends StatefulWidget {
  final StorageService storage;
  final ValueChanged<int> onNavigate;
  final ValueChanged<Ipo> onOpenIpo;
  final ValueChanged<Ipo?> onOpenResult;
  const DashboardScreen({
    super.key,
    required this.storage,
    required this.onNavigate,
    required this.onOpenIpo,
    required this.onOpenResult,
  });

  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen>
    with AutomaticKeepAliveClientMixin {
  List<Ipo> _openIpos = [];
  List<Ipo> _upcomingIpos = [];
  List<Ipo> _resultIpos = [];
  List<Ipo> _feedOpenIpos = [];
  bool _initialLoad = true;
  bool _refreshing = false;
  bool _showAllUpcoming = false;
  String? _error;
  late int _lastResetEpoch;
  String? _lastApiAccountKey;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _lastResetEpoch = widget.storage.dataResetEpoch;
    _lastApiAccountKey = _apiAccountKeyFor(_apiAccount);
    widget.storage.addListener(_onStorageChanged);
    _loadWithCache();
  }

  @override
  void dispose() {
    widget.storage.removeListener(_onStorageChanged);
    super.dispose();
  }

  String? _apiAccountKeyFor(Account? account) => account?.authStateKey;

  void _onStorageChanged() {
    if (!mounted) return;
    final resetEpoch = widget.storage.dataResetEpoch;
    if (resetEpoch != _lastResetEpoch) {
      _lastResetEpoch = resetEpoch;
      _lastApiAccountKey = _apiAccountKeyFor(_apiAccount);
      setState(() {
        _openIpos = [];
        _upcomingIpos = [];
        _resultIpos = [];
        _feedOpenIpos = [];
        _error = null;
        _initialLoad = false;
        _refreshing = false;
      });
      return;
    }

    final nextAccount = _apiAccount;
    final nextKey = _apiAccountKeyFor(nextAccount);
    final prevKey = _lastApiAccountKey;
    _lastApiAccountKey = nextKey;

    if (nextAccount != null && prevKey != nextKey) {
      unawaited(_fetchOpenIpos());
    }
    setState(() {});
  }

  Account? get _apiAccount {
    final accounts = widget.storage.getAccounts();
    for (final a in accounts) {
      if (a.isActive && a.isVerified && a.hasCredentials) return a;
    }
    for (final a in accounts) {
      if (a.isActive && a.hasCredentials) return a;
    }
    for (final a in accounts) {
      if (a.isVerified && a.hasCredentials) return a;
    }
    for (final a in accounts) {
      if (a.hasCredentials) return a;
    }
    return null;
  }

  String _friendlyError(Object e) {
    final raw = e.toString();
    return raw.startsWith('Exception: ') ? raw.substring(11) : raw;
  }

  Future<void> _loadWithCache() async {
    final now = DateTime.now();
    final co = widget.storage.getCachedOpenIpos();
    final cu = widget.storage.getCachedUpcomingIpos();
    final cr = widget.storage.getCachedResultIpos();
    if (co != null || cu != null || cr != null) {
      if (!mounted) return;
      setState(() {
        _openIpos = Ipo.filterOpenAt(co ?? const [], now);
        _upcomingIpos = Ipo.filterUpcomingAt(cu ?? const [], now);
        _resultIpos = Ipo.filterRecentResultsAt(cr ?? const [], now);
        _initialLoad = false;
      });
    }

    // Fetch public Worker feed + live MeroShare issues in parallel.
    await Future.wait([
      _fetchFeedIssues(),
      _fetchOpenIpos(),
    ]);
    if (mounted) {
      setState(() => _initialLoad = false);
    }
  }

  Future<void> _fetchFeedIssues() async {
    final feed = await FeedService.instance.fetchIssues(storage: widget.storage);
    if (!mounted) return;
    setState(() {
      _feedOpenIpos = feed.open;
      _upcomingIpos = feed.upcoming;
      if (_apiAccount == null) {
        if (!feed.fromCache || feed.open.isNotEmpty) {
          _openIpos = feed.open;
        }
      } else if (feed.open.isNotEmpty) {
        _openIpos = FeedService.mergeOpenIpos(
          meroshareOpen: _openIpos,
          feedOpen: feed.open,
        );
      }
      if (!feed.fromCache || feed.results.isNotEmpty) {
        _resultIpos = feed.results;
      }
    });
  }

  Future<void> _fetchOpenIpos() async {
    final account = _apiAccount;
    if (account == null) return;
    try {
      final openIpos = await IpoApiService.instance.fetchOpenIpos(
        account: account,
      );
      final merged = FeedService.mergeOpenIpos(
        meroshareOpen: openIpos,
        feedOpen: _feedOpenIpos,
      );
      await widget.storage.cacheOpenIpos(openIpos);
      if (!mounted) return;
      setState(() {
        _openIpos = merged;
        _error = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = _friendlyError(e));
    }
  }

  Future<void> _fetch({bool isRefresh = false}) async {
    if (_refreshing) return;
    if (isRefresh) {
      if (!mounted) return;
      setState(() => _refreshing = true);
    }
    try {
      final account = _apiAccount;
      List<Ipo>? meroshareOpen;
      Object? meroshareError;

      Future<void> runFeed() async {
        try {
          await _fetchFeedIssues();
        } catch (_) {
          // Feed fetch falls back to cache internally; do not fail MeroShare sync.
        }
      }

      Future<void> runMeroShare() async {
        if (account == null) return;
        try {
          final openIpos = await IpoApiService.instance.fetchOpenIpos(
            account: account,
          );

          if (widget.storage.notificationsEnabled) {
            final seen = widget.storage.seenIpoIds;
            for (final ipo in openIpos) {
              if (!seen.contains(ipo.id)) {
                await NotificationService.instance.notifyNewIpo(ipo);
                await widget.storage.markIpoSeen(ipo.id);
                seen.add(ipo.id);
              }
            }
          }

          await widget.storage.cacheOpenIpos(openIpos);
          meroshareOpen = openIpos;
        } catch (e) {
          meroshareError = e;
        }
      }

      await Future.wait([runFeed(), runMeroShare()]);
      if (!mounted) return;
      setState(() {
        if (account == null) {
          _openIpos = FeedService.mergeOpenIpos(
            meroshareOpen: const [],
            feedOpen: _feedOpenIpos,
          );
          _error = null;
        } else if (meroshareError != null) {
          _error = _friendlyError(meroshareError!);
        } else if (meroshareOpen != null) {
          _openIpos = FeedService.mergeOpenIpos(
            meroshareOpen: meroshareOpen!,
            feedOpen: _feedOpenIpos,
          );
          _error = null;
        }
        _initialLoad = false;
        _refreshing = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = _friendlyError(e);
        _initialLoad = false;
        _refreshing = false;
      });
    } finally {
      if (mounted && (_refreshing || _initialLoad)) {
        setState(() {
          _initialLoad = false;
          _refreshing = false;
        });
      }
    }
  }

  List<AllotedTrade> get _trades => widget.storage.getTrades();

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final now = DateTime.now();
    final openIpos = Ipo.filterOpenAt(_openIpos, now);
    final upcomingIpos = Ipo.filterUpcomingAt(_upcomingIpos, now);
    final resultIpos = _resultIpos;
    final hasContent =
        openIpos.isNotEmpty || upcomingIpos.isNotEmpty || resultIpos.isNotEmpty;
    final account = _apiAccount;
    final accountsCount = widget.storage.getAccounts().length;
    final trades = _trades;
    final summary = summarizePortfolio(trades);

    return Scaffold(
      backgroundColor: context.appBg,
      appBar: AppHeader(storage: widget.storage),
      body: RefreshIndicator(
        onRefresh: () => _fetch(isRefresh: true),
        color: context.appAccent,
        child: CustomScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(20, 10, 20, 0),
              sliver: SliverToBoxAdapter(
                child: PageTitle(
                  title: 'Your IPO workspace',
                  subtitle: _workspaceSubtitle(
                    loading: _initialLoad,
                    openCount: openIpos.length,
                    resultCount: resultIpos.length,
                  ),
                  trailing: IconButton(
                    tooltip: 'Refresh',
                    onPressed:
                        _refreshing ? null : () => _fetch(isRefresh: true),
                    style: IconButton.styleFrom(
                      minimumSize: const Size(44, 44),
                      fixedSize: const Size(44, 44),
                      padding: EdgeInsets.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    icon: _refreshing
                        ? AppSpinner(size: 18, color: context.appAccent)
                        : Icon(
                            Icons.refresh_rounded,
                            size: 20,
                            color: context.appInkMuted,
                          ),
                  ),
                ),
              ),
            ),
            if (_initialLoad)
              const SliverToBoxAdapter(child: _SkeletonLoader())
            else if (_error != null && !hasContent)
              SliverFillRemaining(
                hasScrollBody: false,
                child: _ErrorState(
                  message: _error!,
                  onRetry: () => _fetch(isRefresh: true),
                ),
              )
            else
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
                sliver: SliverList(
                  delegate: SliverChildListDelegate([
                    if (account == null) ...[
                      NoticeBanner(
                        icon: Icons.person_add_alt_1_rounded,
                        title: accountsCount > 0
                            ? 'Verify your MeroShare account to see live IPOs'
                            : 'Add a MeroShare account to see live IPOs',
                        action: TextButton(
                          onPressed: () => widget.onNavigate(AppTab.accounts),
                          style: TextButton.styleFrom(
                            foregroundColor: context.appAccent,
                            minimumSize: const Size(44, 44),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 8,
                            ),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            textStyle: AppTheme.sans(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          child: Text(
                            accountsCount > 0
                                ? 'Verify account'
                                : 'Add account',
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),
                    ],
                    if (_error != null && hasContent) ...[
                      NoticeBanner(
                        icon: Icons.cloud_off_rounded,
                        title: 'Could not refresh',
                        message: 'Showing saved data. $_error',
                        color: context.appError,
                        background: context.appErrorLight,
                        action: TextButton(
                          onPressed: _refreshing
                              ? null
                              : () => _fetch(isRefresh: true),
                          style: TextButton.styleFrom(
                            foregroundColor: context.appError,
                            minimumSize: const Size(44, 44),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 8,
                            ),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            textStyle: AppTheme.sans(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          child: const Text('Retry'),
                        ),
                      ),
                      const SizedBox(height: 12),
                    ],

                    // ── Portfolio hero ──────────────────────────────────────
                    _PortfolioHeroCard(
                      realizedProfit: summary.realizedProfit,
                      roiPercent: summary.realizedRoiPercent,
                      accountsCount: accountsCount,
                      soldCount: summary.soldTradeCount,
                      totalCount: summary.totalTradeCount,
                      onTap: () => widget.onNavigate(AppTab.portfolio),
                    ),
                    const SizedBox(height: 12),

                    // ── Quick action cards ──────────────────────────────────
                    _QuickActionsRow(
                      resultCount: resultIpos.length,
                      onBulkApply: () => widget.onNavigate(AppTab.apply),
                      onCheckResult: () => widget.onOpenResult(null),
                    ),
                    SizedBox(height: openIpos.isNotEmpty ? 12 : 24),

                    // ── Open for application ────────────────────────────────
                    SectionHeader(
                      title: 'Open for application',
                      trailing: openIpos.isEmpty
                          ? null
                          : _ViewAllLink(
                              onTap: () => widget.onNavigate(AppTab.apply),
                            ),
                    ),
                    SizedBox(height: openIpos.isNotEmpty ? 2 : 10),
                    if (openIpos.isEmpty)
                      SurfaceCard(
                        radius: 18,
                        padding: EdgeInsets.zero,
                        child: EmptyState(
                          compact: true,
                          icon: Icons.inbox_rounded,
                          title: 'No open IPOs right now',
                          subtitle: account == null
                              ? 'Connect a verified account to check live issues.'
                              : 'New issues will appear here as soon as they open.',
                        ),
                      )
                    else
                      _GroupedRowsCard(
                        children: [
                          for (final ipo in openIpos)
                            _OpenIpoRow(
                              ipo: ipo,
                              now: now,
                              onTap: () => widget.onOpenIpo(ipo),
                            ),
                        ],
                      ),

                    // ── Upcoming ────────────────────────────────────────────
                    if (upcomingIpos.isNotEmpty) ...[
                      const SizedBox(height: 24),
                      const SectionHeader(title: 'Upcoming'),
                      const SizedBox(height: 10),
                      _GroupedRowsCard(
                        children: [
                          for (final ipo in (_showAllUpcoming
                              ? upcomingIpos
                              : upcomingIpos.take(4)))
                            _UpcomingIpoRow(ipo: ipo),
                        ],
                      ),
                      if (upcomingIpos.length > 4)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Center(
                            child: TextButton(
                              onPressed: () => setState(
                                () => _showAllUpcoming = !_showAllUpcoming,
                              ),
                              child: Text(
                                _showAllUpcoming ? 'Show fewer' : 'Show all',
                              ),
                            ),
                          ),
                        ),
                    ],

                    // ── Results ─────────────────────────────────────────────
                    const SizedBox(height: 24),
                    const SectionHeader(title: 'Results'),
                    const SizedBox(height: 10),
                    if (resultIpos.isEmpty)
                      const SurfaceCard(
                        radius: 18,
                        padding: EdgeInsets.zero,
                        child: EmptyState(
                          compact: true,
                          icon: Icons.fact_check_outlined,
                          title: 'No results yet',
                          subtitle:
                              'Published allotment results will appear here.',
                        ),
                      )
                    else
                      _GroupedRowsCard(
                        children: [
                          for (final ipo in resultIpos.take(4))
                            _ResultIpoRow(
                              ipo: ipo,
                              onTap: () => widget.onOpenResult(ipo),
                            ),
                        ],
                      ),

                    if (resultIpos.length > 4)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Center(
                          child: TextButton.icon(
                            onPressed: () => widget.onOpenResult(null),
                            icon: const Icon(
                              Icons.arrow_forward_rounded,
                              size: 16,
                            ),
                            label: Text(
                              'View all ${resultIpos.length} results',
                            ),
                          ),
                        ),
                      ),
                  ]),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

// ── Helpers ───────────────────────────────────────────────────────────────────
String _workspaceSubtitle({
  required bool loading,
  required int openCount,
  required int resultCount,
}) {
  if (loading) return 'Checking for open IPOs...';
  final openPart = openCount == 1
      ? '1 IPO is open'
      : '$openCount IPOs are open';
  final resultPart = resultCount == 1
      ? '1 result is out'
      : '$resultCount results are out';
  if (openCount > 0 && resultCount > 0) {
    return '$openPart and $resultPart.';
  }
  if (openCount > 0) return '$openPart.';
  if (resultCount > 0) return '$resultPart.';
  return 'No IPOs are open right now.';
}

String _cleanName(String name) =>
    name.trim().replaceAll(RegExp(r'\s+'), ' ');

String _formatMoney(double amount) {
  if (amount.abs() < 0.005) return 'Rs 0';
  final isNegative = amount < 0;
  final abs = amount.abs();
  final isWhole = (abs - abs.roundToDouble()).abs() < 0.005;
  final formatted = isWhole
      ? _dashIntFmt.format(abs.round())
      : _dashMoneyFmt.format(abs);
  return '${isNegative ? '-' : ''}Rs $formatted';
}

String _formatSignedPercent(double percent) {
  if (percent.abs() < 0.05) return '+0.0%';
  final sign = percent > 0 ? '+' : '-';
  return '$sign${percent.abs().toStringAsFixed(1)}%';
}

// ── Components ────────────────────────────────────────────────────────────────
class _PortfolioHeroCard extends StatelessWidget {
  final double realizedProfit;
  final double roiPercent;
  final int accountsCount;
  final int soldCount;
  final int totalCount;
  final VoidCallback onTap;

  const _PortfolioHeroCard({
    required this.realizedProfit,
    required this.roiPercent,
    required this.accountsCount,
    required this.soldCount,
    required this.totalCount,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final holdingCount = totalCount - soldCount;
    final hasTrades = totalCount > 0;
    final hasSold = soldCount > 0;
    final isLoss = realizedProfit < -0.005 || roiPercent < -0.05;
    final amountText = hasTrades ? _formatMoney(realizedProfit) : 'Rs 0';

    return HeroCard(
      onTap: onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Total profit',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w400,
              color: context.appHeroMuted,
              height: 1.25,
            ),
          ),
          const SizedBox(height: 4),
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(
                      amountText,
                      maxLines: 1,
                      style: TextStyle(
                        fontSize: 30,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.6,
                        height: 1.12,
                        color: context.appHeroInk,
                      ),
                    ),
                  ),
                ),
              ),
              if (hasSold) ...[
                const SizedBox(width: 12),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 11,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    color: isLoss
                        ? context.appHeroInk.withValues(alpha: 0.16)
                        : context.appLime,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    _formatSignedPercent(roiPercent),
                    maxLines: 1,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: isLoss ? context.appHeroInk : context.appOnLime,
                      height: 1.15,
                    ),
                  ),
                ),
              ],
            ],
          ),
          if (!hasTrades) ...[
            const SizedBox(height: 6),
            Text(
              'Add allotted shares to see your profit.',
              style: TextStyle(
                fontSize: 12.5,
                height: 1.35,
                color: context.appHeroMuted,
              ),
            ),
          ],
          const SizedBox(height: 14),
          Container(
            height: 1,
            color: context.appHeroInk.withValues(alpha: 0.14),
          ),
          const SizedBox(height: 14),
          Wrap(
            spacing: 20,
            runSpacing: 8,
            children: [
              _HeroCount(value: '$accountsCount', label: 'Accounts'),
              _HeroCount(value: '$holdingCount', label: 'Holding'),
              _HeroCount(value: '$soldCount', label: 'Sold'),
            ],
          ),
        ],
      ),
    );
  }
}

class _HeroCount extends StatelessWidget {
  final String value;
  final String label;

  const _HeroCount({required this.value, required this.label});

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      children: [
        Text(
          value,
          style: TextStyle(
            fontSize: 17,
            fontWeight: FontWeight.w600,
            color: context.appHeroInk,
            height: 1.1,
          ),
        ),
        const SizedBox(width: 6),
        Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w400,
            color: context.appHeroMuted,
            height: 1.2,
          ),
        ),
      ],
    );
  }
}

class _QuickActionsRow extends StatelessWidget {
  final int resultCount;
  final VoidCallback onBulkApply;
  final VoidCallback onCheckResult;

  const _QuickActionsRow({
    required this.resultCount,
    required this.onBulkApply,
    required this.onCheckResult,
  });

  @override
  Widget build(BuildContext context) {
    final resultSubtitle = resultCount == 0
        ? 'No new results'
        : resultCount == 1
            ? '1 is new'
            : '$resultCount are new';

    final applyCard = _QuickActionCard(
      icon: Icons.add_rounded,
      title: 'Bulk apply',
      subtitle: 'All accounts',
      onTap: onBulkApply,
    );
    final resultCard = _QuickActionCard(
      icon: Icons.check_rounded,
      title: 'Check result',
      subtitle: resultSubtitle,
      onTap: onCheckResult,
    );

    final textScale = MediaQuery.textScalerOf(context).scale(1.0);
    final screenWidth = MediaQuery.sizeOf(context).width;
    if (textScale > 1.3 && screenWidth < 360) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          applyCard,
          const SizedBox(height: 10),
          resultCard,
        ],
      );
    }

    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(child: applyCard),
          const SizedBox(width: 12),
          Expanded(child: resultCard),
        ],
      ),
    );
  }
}

class _QuickActionCard extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  const _QuickActionCard({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return SurfaceCard(
      radius: 18,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
      onTap: onTap,
      child: Row(
        children: [
          ExcludeSemantics(
            child: Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                color: context.appSurfaceAlt,
                borderRadius: BorderRadius.circular(12),
              ),
              alignment: Alignment.center,
              child: Icon(icon, size: 20, color: context.appAccent),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: context.appInk,
                    height: 1.2,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    color: context.appInkMuted,
                    height: 1.25,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ViewAllLink extends StatelessWidget {
  final VoidCallback onTap;

  const _ViewAllLink({required this.onTap});

  @override
  Widget build(BuildContext context) {
    return TextButton(
      onPressed: onTap,
      style: TextButton.styleFrom(
        foregroundColor: context.appAccent,
        minimumSize: const Size(44, 44),
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            'View all',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: context.appAccent,
            ),
          ),
          const SizedBox(width: 2),
          Icon(
            Icons.chevron_right_rounded,
            size: 16,
            color: context.appAccent,
          ),
        ],
      ),
    );
  }
}

class _GroupedRowsCard extends StatelessWidget {
  final List<Widget> children;

  const _GroupedRowsCard({required this.children});

  @override
  Widget build(BuildContext context) {
    return SurfaceCard(
      radius: 18,
      padding: EdgeInsets.zero,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < children.length; i++) ...[
            if (i > 0)
              Divider(
                height: 1,
                thickness: 1,
                indent: 14,
                endIndent: 14,
                color: context.appBorder,
              ),
            children[i],
          ],
        ],
      ),
    );
  }
}

class _OpenIpoRow extends StatelessWidget {
  final Ipo ipo;
  final DateTime now;
  final VoidCallback onTap;

  const _OpenIpoRow({
    required this.ipo,
    required this.now,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final name = _cleanName(ipo.companyName);
    final typeLabel = issueTypeLabel(ipo.type);
    final hasDates = ipo.datesConfirmed;
    final daysLeft = ipo.daysLeftAt(now);
    final urgent = hasDates && daysLeft <= 1;
    final String dateText;
    if (!hasDates) {
      dateText = 'Dates not announced';
    } else if (daysLeft <= 0) {
      dateText = 'Closes today';
    } else if (daysLeft == 1) {
      dateText = 'Closes tomorrow';
    } else {
      dateText = 'Closes ${_dashShortDateFmt.format(ipo.closeDate)}';
    }

    final mutedStyle = TextStyle(
      fontSize: 12,
      color: context.appInkMuted,
      height: 1.3,
    );
    final dateStyle = urgent
        ? TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: context.appWarning,
            height: 1.3,
          )
        : mutedStyle;

    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Row(
          children: [
            SymbolTile(text: issueSymbol(ipo.symbol, ipo.companyName)),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: context.appInk,
                      height: 1.25,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text.rich(
                    TextSpan(
                      children: [
                        if (typeLabel.isNotEmpty)
                          TextSpan(text: '$typeLabel • ', style: mutedStyle),
                        TextSpan(text: dateText, style: dateStyle),
                      ],
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            Semantics(
              button: true,
              label: 'Apply for $name',
              excludeSemantics: true,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: onTap,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    minWidth: 44,
                    minHeight: 44,
                  ),
                  child: Center(
                    widthFactor: 1,
                    heightFactor: 1,
                    child: Material(
                      color: context.appButton,
                      borderRadius: BorderRadius.circular(14),
                      clipBehavior: Clip.antiAlias,
                      child: InkWell(
                        onTap: onTap,
                        splashColor: context.appOnButton.withValues(
                          alpha: 0.14,
                        ),
                        highlightColor: context.appOnButton.withValues(
                          alpha: 0.08,
                        ),
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(minHeight: 36),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 8,
                            ),
                            child: Center(
                              widthFactor: 1,
                              heightFactor: 1,
                              child: Text(
                                'Apply',
                                maxLines: 1,
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                  color: context.appOnButton,
                                  height: 1.1,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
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

class _UpcomingIpoRow extends StatelessWidget {
  final Ipo ipo;

  const _UpcomingIpoRow({required this.ipo});

  @override
  Widget build(BuildContext context) {
    final typeLabel = issueTypeLabel(ipo.type);
    final datePart = ipo.datesConfirmed
        ? 'Opens ${_dashShortDateFmt.format(ipo.openDate)}'
        : 'Dates not announced';
    final subtitle =
        typeLabel.isNotEmpty ? '$typeLabel • $datePart' : datePart;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Row(
        children: [
          SymbolTile(text: issueSymbol(ipo.symbol, ipo.companyName)),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  _cleanName(ipo.companyName),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: context.appInk,
                    height: 1.25,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    color: context.appInkMuted,
                    height: 1.3,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ResultIpoRow extends StatelessWidget {
  final Ipo ipo;
  final VoidCallback onTap;

  const _ResultIpoRow({required this.ipo, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final typeLabel = issueTypeLabel(ipo.type);
    final subtitle =
        typeLabel.isNotEmpty ? '$typeLabel • Result out' : 'Result out';

    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          children: [
            SymbolTile(text: issueSymbol(ipo.symbol, ipo.companyName)),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    _cleanName(ipo.companyName),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: context.appInk,
                      height: 1.25,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      color: context.appInkMuted,
                      height: 1.3,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            Text(
              'Check',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: context.appAccent,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ErrorState extends StatelessWidget {
  final String message;
  final VoidCallback onRetry;

  const _ErrorState({required this.message, required this.onRetry});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 32, 20, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 60,
              height: 60,
              decoration: BoxDecoration(
                color: context.appErrorLight,
                borderRadius: BorderRadius.circular(18),
                border: Border.all(
                  color: context.appError.withValues(alpha: 0.2),
                ),
              ),
              child: Icon(
                Icons.cloud_off_rounded,
                size: 26,
                color: context.appError,
              ),
            ),
            const SizedBox(height: 16),
            Text(
              "Couldn't load IPOs",
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w600,
                color: context.appInk,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              message,
              style: TextStyle(
                fontSize: 13,
                height: 1.4,
                color: context.appInkMuted,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 20),
            ElevatedButton.icon(
              onPressed: onRetry,
              icon: const Icon(Icons.refresh_rounded, size: 18),
              label: const Text('Try again'),
            ),
          ],
        ),
      ),
    );
  }
}

class _SkeletonLoader extends StatefulWidget {
  const _SkeletonLoader();

  @override
  State<_SkeletonLoader> createState() => _SkeletonLoaderState();
}

class _SkeletonLoaderState extends State<_SkeletonLoader>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1100),
    )..repeat(reverse: true);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        final fill = context.appBorder.withValues(
          alpha: 0.45 + (_controller.value * 0.35),
        );
        Widget bar({double? width, required double height, double radius = 8}) {
          return Container(
            width: width,
            height: height,
            decoration: BoxDecoration(
              color: fill,
              borderRadius: BorderRadius.circular(radius),
            ),
          );
        }

        Widget skeletonRow({bool showButton = false}) {
          return Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            child: Row(
              children: [
                bar(width: 38, height: 38, radius: 12),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      bar(width: 140, height: 14, radius: 6),
                      const SizedBox(height: 6),
                      bar(width: 100, height: 11, radius: 5),
                    ],
                  ),
                ),
                if (showButton) ...[
                  const SizedBox(width: 10),
                  bar(width: 64, height: 36, radius: 14),
                ],
              ],
            ),
          );
        }

        return Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              bar(height: 148, radius: 22),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(child: bar(height: 66, radius: 18)),
                  const SizedBox(width: 12),
                  Expanded(child: bar(height: 66, radius: 18)),
                ],
              ),
              const SizedBox(height: 24),
              bar(width: 148, height: 16, radius: 6),
              const SizedBox(height: 10),
              SurfaceCard(
                radius: 18,
                padding: EdgeInsets.zero,
                child: Column(
                  children: [
                    skeletonRow(showButton: true),
                    Divider(
                      height: 1,
                      thickness: 1,
                      indent: 14,
                      endIndent: 14,
                      color: context.appBorder,
                    ),
                    skeletonRow(showButton: true),
                    Divider(
                      height: 1,
                      thickness: 1,
                      indent: 14,
                      endIndent: 14,
                      color: context.appBorder,
                    ),
                    skeletonRow(showButton: true),
                  ],
                ),
              ),
              const SizedBox(height: 24),
              bar(width: 84, height: 16, radius: 6),
              const SizedBox(height: 10),
              SurfaceCard(
                radius: 18,
                padding: EdgeInsets.zero,
                child: Column(
                  children: [
                    skeletonRow(),
                    Divider(
                      height: 1,
                      thickness: 1,
                      indent: 14,
                      endIndent: 14,
                      color: context.appBorder,
                    ),
                    skeletonRow(),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../models/account.dart';
import '../models/ipo.dart';
import '../models/portfolio.dart';
import '../screens/calendar_screen.dart';
import '../screens/portfolio_screen.dart';
import '../services/feed_service.dart';
import '../services/ipo_api_service.dart';
import '../services/notification_service.dart';
import '../services/storage_service.dart';
import '../theme/app_theme.dart';
import '../utils/portfolio_math.dart';
import '../widgets/shared_widgets.dart';

final NumberFormat _dashMoneyFmt = NumberFormat('#,##0.00', 'en_US');
final NumberFormat _dashIntFmt = NumberFormat('#,##0', 'en_US');
final DateFormat _dashHeaderDateFmt = DateFormat('EEE, MMM d');
final DateFormat _dashShortDateFmt = DateFormat('MMM d');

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
        _resultIpos = cr ?? [];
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
    if (feed.results.isNotEmpty) {
      await widget.storage.cacheResultIpos(feed.results);
    }
    if (!mounted) return;
    setState(() {
      _feedOpenIpos = feed.open;
      _upcomingIpos = feed.upcoming;
      if (_apiAccount == null && feed.open.isNotEmpty) {
        _openIpos = feed.open;
      } else if (feed.open.isNotEmpty) {
        _openIpos = FeedService.mergeOpenIpos(
          meroshareOpen: _openIpos,
          feedOpen: feed.open,
        );
      }
      if (feed.results.isNotEmpty) {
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
    final trades = _trades;
    final summary = summarizePortfolio(trades);
    final fmtMoney = _dashMoneyFmt;

    return Scaffold(
      backgroundColor: context.appBg,
      body: RefreshIndicator(
        onRefresh: () => _fetch(isRefresh: true),
        color: context.appAccent,
        child: CustomScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            // ── Editorial header ────────────────────────────────────────────
            SliverAppBar(
              pinned: true,
              floating: false,
              snap: false,
              scrolledUnderElevation: 0,
              backgroundColor: context.appBg,
              surfaceTintColor: Colors.transparent,
              toolbarHeight: 64,
              titleSpacing: 20,
              title: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    _dashHeaderDateFmt.format(now).toUpperCase(),
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 1.0,
                      color: context.appInkMuted,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'Overview',
                    style: TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.4,
                      color: context.appInk,
                      height: 1.1,
                    ),
                  ),
                ],
              ),
              actions: [
                IconButton(
                  tooltip: 'NEPSE Calendar',
                  onPressed: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => CalendarScreen(storage: widget.storage),
                    ),
                  ),
                  icon: Icon(
                    Icons.calendar_month_outlined,
                    color: context.appInkMuted,
                    size: 21,
                  ),
                ),
                if (_refreshing)
                  Center(
                    child: Padding(
                      padding: const EdgeInsets.only(right: 20),
                      child: AppSpinner(size: 18, color: context.appAccent),
                    ),
                  )
                else
                  IconButton(
                    tooltip: 'Refresh',
                    onPressed: () => _fetch(isRefresh: true),
                    icon: Icon(
                      Icons.refresh_rounded,
                      color: context.appInkMuted,
                      size: 21,
                    ),
                  ),
              ],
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
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 100),
                sliver: SliverList(
                  delegate: SliverChildListDelegate([
                    if (account == null) ...[
                      NoticeBanner(
                        icon: Icons.person_add_alt_1_rounded,
                        title: 'No verified account yet',
                        message:
                            'Add and verify a MeroShare account to sync live open IPOs.',
                        action: TextButton(
                          onPressed: () => widget.onNavigate(3),
                          style: TextButton.styleFrom(
                            foregroundColor: context.appAccent,
                            minimumSize: const Size(44, 40),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 8,
                            ),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            textStyle: AppTheme.sans(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          child: const Text('Add'),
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
                            minimumSize: const Size(44, 40),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 8,
                            ),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            textStyle: AppTheme.sans(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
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
                      soldCount: summary.soldTradeCount,
                      totalCount: summary.totalTradeCount,
                      fmtMoney: fmtMoney,
                      onTap: () => Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) =>
                              PortfolioScreen(storage: widget.storage),
                        ),
                      ),
                    ),
                    const SizedBox(height: 24),

                    // ── Open IPOs ──────────────────────────────────────────
                    SectionHeader(
                      title: 'Open IPOs',
                      trailing: openIpos.isEmpty
                          ? null
                          : _CountPill(count: openIpos.length),
                    ),
                    const SizedBox(height: 10),
                    if (openIpos.isEmpty)
                      _EmptyPanel(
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
                      ...openIpos.map(
                        (ipo) => Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: _IpoCard(
                            ipo: ipo,
                            onTap: () => widget.onOpenIpo(ipo),
                          ),
                        ),
                      ),
                    const SizedBox(height: 24),

                    if (upcomingIpos.isNotEmpty) ...[
                      SectionHeader(
                        title: 'Upcoming',
                        trailing: _CountPill(count: upcomingIpos.length),
                      ),
                      const SizedBox(height: 10),
                      ...(_showAllUpcoming
                              ? upcomingIpos
                              : upcomingIpos.take(4))
                          .map(
                        (ipo) => Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: _UpcomingIpoCard(ipo: ipo),
                        ),
                      ),
                      if (upcomingIpos.length > 4)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Center(
                            child: TextButton(
                              onPressed: () => setState(
                                () => _showAllUpcoming = !_showAllUpcoming,
                              ),
                              child: Text(
                                _showAllUpcoming
                                    ? 'Show fewer'
                                    : 'Show all ${upcomingIpos.length} upcoming',
                              ),
                            ),
                          ),
                        ),
                      const SizedBox(height: 24),
                    ],

                    // ── Results ────────────────────────────────────────────
                    SectionHeader(
                      title: 'Results',
                      trailing: resultIpos.isEmpty
                          ? null
                          : _CountPill(count: resultIpos.length),
                    ),
                    const SizedBox(height: 10),
                    if (resultIpos.isEmpty)
                      const _EmptyPanel(
                        child: EmptyState(
                          compact: true,
                          icon: Icons.fact_check_outlined,
                          title: 'No results yet',
                          subtitle:
                              'Published allotment results will appear here.',
                        ),
                      )
                    else
                      ...resultIpos.take(4).map(
                        (ipo) => Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: _ResultCard(
                            ipo: ipo,
                            onTap: () => widget.onOpenResult(ipo),
                          ),
                        ),
                      ),

                    if (resultIpos.length > 4)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Center(
                          child: TextButton.icon(
                            onPressed: () => widget.onOpenResult(null),
                            icon: const Icon(
                              Icons.arrow_forward_rounded,
                              size: 15,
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
String _symbolFor(Ipo ipo) {
  final sym = ipo.symbol.trim();
  if (sym.isNotEmpty) {
    return (sym.length > 4 ? sym.substring(0, 4) : sym).toUpperCase();
  }
  final words = ipo.companyName
      .trim()
      .split(RegExp(r'\s+'))
      .where((w) => w.isNotEmpty)
      .toList();
  if (words.isEmpty) return '?';
  if (words.length == 1) {
    final w = words.first;
    return (w.length > 4 ? w.substring(0, 4) : w).toUpperCase();
  }
  return words.take(4).map((w) => w[0]).join().toUpperCase();
}

String _typeLabel(String type) => type.replaceAll('_', ' ');

String _cleanName(String name) =>
    name.trim().replaceAll(RegExp(r'\s+'), ' ');

String _formatPrice(double value) {
  if (value == value.roundToDouble()) return value.toStringAsFixed(0);
  return value.toStringAsFixed(2);
}

// ── Components ────────────────────────────────────────────────────────────────
class _PortfolioHeroCard extends StatelessWidget {
  final double realizedProfit;
  final double roiPercent;
  final int soldCount;
  final int totalCount;
  final NumberFormat fmtMoney;
  final VoidCallback onTap;

  const _PortfolioHeroCard({
    required this.realizedProfit,
    required this.roiPercent,
    required this.soldCount,
    required this.totalCount,
    required this.fmtMoney,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final holdings = totalCount - soldCount;
    final profitColor = realizedProfit > 0
        ? context.appSuccess
        : realizedProfit < 0
            ? context.appError
            : context.appInk;
    final roiType = roiPercent > 0
        ? StatusType.success
        : roiPercent < 0
            ? StatusType.error
            : StatusType.neutral;
    final profitText =
        '${realizedProfit < 0 ? '-' : ''}Rs. ${fmtMoney.format(realizedProfit.abs())}';

    return Container(
      decoration: BoxDecoration(
        gradient: context.appHeroGradient,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: context.appBorder),
        boxShadow: context.appCardShadow,
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(20),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: totalCount == 0
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Text(
                            'PORTFOLIO',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 1.15,
                              color: context.appInkMuted,
                            ),
                          ),
                          const Spacer(),
                          Text(
                            'Add',
                            style: TextStyle(
                              fontSize: 12,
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
                      const SizedBox(height: 12),
                      Text(
                        'Track your allotments',
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w800,
                          letterSpacing: -0.3,
                          color: context.appInk,
                          height: 1.2,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Add shares you were allotted to see your profit and return here.',
                        style: TextStyle(
                          fontSize: 12.5,
                          height: 1.4,
                          color: context.appInkMuted,
                        ),
                      ),
                    ],
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Text(
                            'PORTFOLIO',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 1.15,
                              color: context.appInkMuted,
                            ),
                          ),
                          const Spacer(),
                          Text(
                            'Details',
                            style: TextStyle(
                              fontSize: 12,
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
                      const SizedBox(height: 14),
                      Text(
                        'Realized P&L',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                          color: context.appInkMuted,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        profitText,
                        style: TextStyle(
                          fontSize: 28,
                          fontWeight: FontWeight.w800,
                          letterSpacing: -0.6,
                          color: profitColor,
                          height: 1.1,
                        ),
                      ),
                      if (soldCount > 0) ...[
                        const SizedBox(height: 12),
                        StatusBadge(
                          label:
                              'ROI ${roiPercent >= 0 ? '+' : ''}${roiPercent.toStringAsFixed(2)}%',
                          type: roiType,
                          icon: roiPercent < 0
                              ? Icons.trending_down_rounded
                              : Icons.trending_up_rounded,
                        ),
                      ],
                      const SizedBox(height: 16),
                      Container(height: 1, color: context.appBorder),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: _HeroStat(
                              label: 'Holdings',
                              value: '$holdings',
                            ),
                          ),
                          const _HeroDivider(),
                          Expanded(
                            child: _HeroStat(label: 'Sold', value: '$soldCount'),
                          ),
                          const _HeroDivider(),
                          Expanded(
                            child: _HeroStat(
                              label: 'Trades',
                              value: '$totalCount',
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

class _HeroStat extends StatelessWidget {
  final String label;
  final String value;
  const _HeroStat({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          value,
          style: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w800,
            color: context.appInk,
            height: 1.1,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          label,
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w500,
            color: context.appInkMuted,
          ),
        ),
      ],
    );
  }
}

class _HeroDivider extends StatelessWidget {
  const _HeroDivider();

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 1,
      height: 28,
      margin: const EdgeInsets.symmetric(horizontal: 12),
      color: context.appBorder,
    );
  }
}

class _UpcomingIpoCard extends StatelessWidget {
  final Ipo ipo;
  const _UpcomingIpoCard({required this.ipo});

  @override
  Widget build(BuildContext context) {
    final openText = _dashShortDateFmt.format(ipo.openDate);
    final closeText = _dashShortDateFmt.format(ipo.closeDate);
    return SurfaceCard(
      radius: 16,
      padding: const EdgeInsets.all(14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _SymbolBadge(
            symbol: _symbolFor(ipo),
            color: context.appWarning,
            background: context.appWarningLight,
            size: 44,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _cleanName(ipo.companyName),
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: context.appInk,
                    height: 1.25,
                  ),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    StatusBadge(
                      label: ipo.datesConfirmed
                          ? 'Opens $openText'
                          : 'Dates TBA',
                      type: StatusType.warning,
                      icon: Icons.event_outlined,
                    ),
                    TagChip(
                      label: _typeLabel(ipo.type),
                      color: context.appInkMuted,
                      bgColor: context.appSurfaceAlt,
                    ),
                    if (ipo.datesConfirmed)
                      TagChip(
                        label: 'Closes $closeText',
                        color: context.appInkMuted,
                        bgColor: context.appSurfaceAlt,
                      ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _IpoCard extends StatelessWidget {
  final Ipo ipo;
  final VoidCallback onTap;

  const _IpoCard({required this.ipo, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final hasDates = ipo.datesConfirmed;
    final daysLeft = ipo.daysLeft;
    final urgent = hasDates && ipo.closingUrgent;
    final String urgencyLabel;
    final StatusType urgencyType;
    if (!hasDates) {
      urgencyLabel = 'Open · Dates TBA';
      urgencyType = StatusType.info;
    } else if (!urgent) {
      urgencyLabel = '$daysLeft days left';
      urgencyType = StatusType.neutral;
    } else if (daysLeft <= 0) {
      urgencyLabel = 'Closes today';
      urgencyType = StatusType.error;
    } else {
      urgencyLabel = 'Closes tomorrow';
      urgencyType = StatusType.warning;
    }
    final fmt = _dashIntFmt;

    return SurfaceCard(
      radius: 16,
      padding: const EdgeInsets.all(14),
      onTap: onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _SymbolBadge(
                symbol: _symbolFor(ipo),
                color: context.appAccent,
                background: context.appAccentLight,
                size: 46,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Text(
                            _cleanName(ipo.companyName),
                            style: TextStyle(
                              fontSize: 14.5,
                              fontWeight: FontWeight.w700,
                              color: context.appInk,
                              height: 1.25,
                            ),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        const SizedBox(width: 4),
                        Padding(
                          padding: const EdgeInsets.only(top: 1),
                          child: Icon(
                            Icons.chevron_right_rounded,
                            size: 18,
                            color: context.appInkLight,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        StatusBadge(
                          label: urgencyLabel,
                          type: urgencyType,
                          icon: Icons.schedule_rounded,
                        ),
                        TagChip(
                          label: _typeLabel(ipo.type),
                          color: context.appAccent,
                          bgColor: context.appAccentLight,
                        ),
                        TagChip(
                          label: 'Rs. ${_formatPrice(ipo.sharePrice)}',
                          color: context.appInk,
                          bgColor: context.appSurfaceAlt,
                        ),
                        TagChip(
                          label: 'Min Rs. ${fmt.format(ipo.minInvestment)}',
                          color: context.appInkMuted,
                          bgColor: context.appSurfaceAlt,
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (hasDates) ...[
            const SizedBox(height: 12),
            _IpoTimeline(
              openDate: ipo.openDate,
              closeDate: ipo.closeDate,
              urgent: urgent,
            ),
          ],
        ],
      ),
    );
  }
}

class _IpoTimeline extends StatelessWidget {
  final DateTime openDate;
  final DateTime closeDate;
  final bool urgent;
  const _IpoTimeline({
    required this.openDate,
    required this.closeDate,
    required this.urgent,
  });

  @override
  Widget build(BuildContext context) {
    final fmt = DateFormat('MMM d');
    final closeColor = urgent ? context.appWarning : context.appInk;

    return Row(
      children: [
        _TimelineDot(color: context.appAccent),
        const SizedBox(width: 6),
        Text(
          'Opened ${fmt.format(openDate)}',
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w500,
            color: context.appInkMuted,
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Container(
            height: 1,
            color: context.appBorder,
          ),
        ),
        const SizedBox(width: 8),
        Text(
          'Closes ${fmt.format(closeDate)}',
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w700,
            color: closeColor,
          ),
        ),
        const SizedBox(width: 6),
        _TimelineDot(color: closeColor),
      ],
    );
  }
}

class _TimelineDot extends StatelessWidget {
  final Color color;
  const _TimelineDot({required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 7,
      height: 7,
      decoration: BoxDecoration(
        color: color,
        shape: BoxShape.circle,
        border: Border.all(color: color.withValues(alpha: 0.25), width: 2),
      ),
    );
  }
}

class _ResultCard extends StatelessWidget {
  final Ipo ipo;
  final VoidCallback onTap;
  const _ResultCard({required this.ipo, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return SurfaceCard(
      radius: 16,
      padding: const EdgeInsets.all(12),
      onTap: onTap,
      child: Row(
        children: [
          _SymbolBadge(
            symbol: _symbolFor(ipo),
            color: context.appSuccess,
            background: context.appSuccessLight,
            size: 42,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _cleanName(ipo.companyName),
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: context.appInk,
                    height: 1.25,
                  ),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    TagChip(
                      label: _typeLabel(ipo.type),
                      color: context.appInkMuted,
                      bgColor: context.appSurfaceAlt,
                    ),
                    StatusBadge(
                      label: 'Result announced',
                      type: StatusType.success,
                      icon: Icons.check_circle_rounded,
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Icon(
            Icons.chevron_right_rounded,
            size: 18,
            color: context.appInkLight,
          ),
        ],
      ),
    );
  }
}

class _SymbolBadge extends StatelessWidget {
  final String symbol;
  final Color color;
  final Color background;
  final double size;
  const _SymbolBadge({
    required this.symbol,
    required this.color,
    required this.background,
    required this.size,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      padding: const EdgeInsets.all(5),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(size * 0.3),
        border: Border.all(color: color.withValues(alpha: 0.14)),
      ),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(
          symbol,
          style: TextStyle(
            fontSize: size * 0.27,
            fontWeight: FontWeight.w800,
            letterSpacing: 0.3,
            color: color,
          ),
        ),
      ),
    );
  }
}

class _CountPill extends StatelessWidget {
  final int count;
  const _CountPill({required this.count});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: context.appSurfaceAlt,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: context.appBorder),
      ),
      child: Text(
        '$count',
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w700,
          color: context.appInkMuted,
          height: 1.1,
        ),
      ),
    );
  }
}

class _EmptyPanel extends StatelessWidget {
  final Widget child;
  const _EmptyPanel({required this.child});

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: context.appSurface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: context.appBorder),
      ),
      child: child,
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
        padding: const EdgeInsets.fromLTRB(32, 24, 32, 100),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 64,
              height: 64,
              decoration: BoxDecoration(
                color: context.appErrorLight,
                shape: BoxShape.circle,
                border: Border.all(
                  color: context.appError.withValues(alpha: 0.2),
                ),
              ),
              child: Icon(
                Icons.cloud_off_rounded,
                size: 28,
                color: context.appError,
              ),
            ),
            const SizedBox(height: 16),
            Text(
              "Couldn't load IPOs",
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w700,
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
        final color = context.appBorder.withValues(
          alpha: 0.55 + (_controller.value * 0.35),
        );
        Widget box({double? height, double? width, double radius = 16}) {
          return Container(
            width: width,
            height: height,
            decoration: BoxDecoration(
              color: color,
              borderRadius: BorderRadius.circular(radius),
            ),
          );
        }

        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 100),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              box(height: 156, radius: 20),
              const SizedBox(height: 24),
              box(height: 12, width: 90, radius: 6),
              const SizedBox(height: 10),
              for (int i = 0; i < 3; i++)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: box(height: 124),
                ),
              const SizedBox(height: 10),
              box(height: 12, width: 70, radius: 6),
              const SizedBox(height: 10),
              box(height: 74),
            ],
          ),
        );
      },
    );
  }
}

import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import '../models/account.dart';
import '../models/ipo.dart';
import '../models/portfolio.dart';
import '../screens/portfolio_screen.dart';
import '../services/ipo_api_service.dart';
import '../services/notification_service.dart';
import '../services/storage_service.dart';
import '../services/headless_scraper.dart';
import '../theme/app_theme.dart';
import '../widgets/shared_widgets.dart';

class DashboardScreen extends StatefulWidget {
  final StorageService storage;
  final ValueChanged<int> onNavigate;
  const DashboardScreen({
    super.key,
    required this.storage,
    required this.onNavigate,
  });

  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen>
    with AutomaticKeepAliveClientMixin {
  List<Ipo> _openIpos = [];
  List<Ipo> _resultIpos = [];
  bool _initialLoad = true;
  bool _refreshing = false;
  String? _error;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _loadWithCache();
  }

  Future<void> _loadWithCache() async {
    final co = widget.storage.getCachedOpenIpos();
    final cr = widget.storage.getCachedResultIpos();
    if (co != null || cr != null) {
      setState(() {
        _openIpos = co ?? [];
        _resultIpos = cr ?? [];
        _initialLoad = false;
      });
    }

    // Scrape and update automatically
    await _scrapeHeadless();

    // Also fetch open IPOs
    try {
      final openIpos = await IpoApiService.instance.fetchOpenIpos();
      if (mounted) {
        setState(() {
          _openIpos = openIpos;
        });
        await widget.storage.cacheOpenIpos(openIpos);
      }
    } catch (e) {
      // silent fail
    }
  }

  Future<void> _scrapeHeadless() async {
    try {
      print('🔄 Starting scrape for results...');
      final scrapedData = await HeadlessScraper.instance
          .scrapeResultsHeadless();

      final resultIpos = _convertScrapedDataToIpos(scrapedData);
      print('📊 Converted to ${resultIpos.length} IPOs');

      if (mounted && resultIpos.isNotEmpty) {
        setState(() {
          _resultIpos = resultIpos;
          _error = null;
        });
        await widget.storage.cacheResultIpos(resultIpos);
        print('✅ Results cached');
      } else {
        print('⚠️ No results from scraper');
      }
    } catch (e) {
      print('❌ Scraper failed: $e');
    }
  }

  List<Ipo> _convertScrapedDataToIpos(dynamic data) {
    try {
      // data is already parsed from scrapeFileUploaded()
      if (data == null) return [];

      final Map<String, dynamic> obj = data as Map<String, dynamic>;
      final body = obj['body'] as Map<String, dynamic>?;
      final companyShareList = body?['companyShareList'] as List? ?? [];

      return companyShareList
          .map(
            (item) => Ipo(
              id: item['id'].toString(),
              companyName: item['name'] ?? '',
              symbol: item['scrip'] ?? '',
              type: 'IPO',
              openDate: DateTime.now(),
              closeDate: DateTime.now(),
              sharePrice: 100.0,
              minShares: 10,
              status: 'result_out',
              resultAvailable: item['isFileUploaded'] == true,
            ),
          )
          .toList();
    } catch (e) {
      print('Error converting data: $e');
      return [];
    }
  }

  Future<void> _fetch({bool isRefresh = false}) async {
    if (isRefresh) setState(() => _refreshing = true);
    try {
      // Open web scrape screen and wait for result
      await _scrapeHeadless();
      final openIpos = await IpoApiService.instance.fetchOpenIpos();

      if (widget.storage.notificationsEnabled) {
        final seen = widget.storage.seenIpoIds;
        for (final ipo in openIpos) {
          if (!seen.contains(ipo.id)) {
            await NotificationService.instance.notifyNewIpo(ipo);
            await widget.storage.markIpoSeen(ipo.id);
          }
        }
      }

      await widget.storage.cacheOpenIpos(openIpos);
      if (mounted) {
        setState(() {
          _openIpos = openIpos;
          // _resultIpos = resultIpos;
          _initialLoad = false;
          _refreshing = false;
          _error = null;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = e.toString();
          _initialLoad = false;
          _refreshing = false;
        });
      }
    }
  }

  List<AllotedTrade> get _trades => widget.storage.getTrades();

  double get _totalRevenue =>
      _trades.where((t) => t.sold).fold(0.0, (s, t) => s + (t.revenue ?? 0));
  double get _totalInvested =>
      _trades.where((t) => !t.sold).fold(0.0, (s, t) => s + t.investedAmount);

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final fmtMoney = NumberFormat('#,##0.00', 'en_US');
    final trades = _trades;

    return Scaffold(
      backgroundColor: context.appBg,
      body: RefreshIndicator(
        onRefresh: () => _fetch(isRefresh: true),
        color: context.appAccent,
        child: CustomScrollView(
          slivers: [
            // ── App Bar ──────────────────────────────────────────────────────
            SliverAppBar(
              floating: true,
              snap: true,
              title: Row(
                children: [
                  Text('NEPSE IPO'),
                  const Spacer(),
                  if (_refreshing)
                    SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: context.appAccent,
                      ),
                    ),
                ],
              ),
            ),

            if (_initialLoad)
              const SliverFillRemaining(child: _SkeletonLoader())
            else
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 100),
                sliver: SliverList(
                  delegate: SliverChildListDelegate([
                    // ── Revenue card (tappable → portfolio) ──────────────
                    _RevenueCard(
                      totalRevenue: _totalRevenue,
                      totalInvested: _totalInvested,
                      tradeCount: trades.length,
                      fmtMoney: fmtMoney,
                      onTap: () => Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) =>
                              PortfolioScreen(storage: widget.storage),
                        ),
                      ),
                    ),
                    const SizedBox(height: 20),

                    // ── Open IPOs ────────────────────────────────────────
                    SectionHeader(
                      title: 'Open IPOs',
                      trailing: _openIpos.isEmpty
                          ? null
                          : Text(
                              _openIpos.length.toString(),
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: context.appInkMuted,
                              ),
                            ),
                    ),
                    const SizedBox(height: 10),
                    if (_openIpos.isEmpty)
                      EmptyState(
                        icon: Icons.inbox_rounded,
                        title: 'No open IPOs',
                        subtitle: 'New IPOs will appear here',
                      )
                    else
                      Column(
                        children: _openIpos
                            .map(
                              (ipo) => _IpoCard(
                                ipo: ipo,
                                onTap: () => Navigator.push(
                                  context,
                                  MaterialPageRoute(
                                    builder: (_) => PortfolioScreen(
                                      storage: widget.storage,
                                    ),
                                  ),
                                ),
                              ),
                            )
                            .toList(),
                      ),
                    const SizedBox(height: 30),

                    // ── Results ──────────────────────────────────────────
                    SectionHeader(title: 'Results'),
                    const SizedBox(height: 10),
                    if (_resultIpos.isEmpty)
                      EmptyState(
                        icon: Icons.file_present_rounded,
                        title: 'No results yet',
                        subtitle: 'Results will appear here',
                      )
                    else
                      Column(
                        children: _resultIpos
                            .take(4)
                            .map((ipo) => _ResultCard(ipo: ipo))
                            .toList(),
                      ),

                    if (_resultIpos.length > 4)
                      Padding(
                        padding: const EdgeInsets.only(top: 12),
                        child: TextButton(
                          onPressed: () =>
                              widget.onNavigate(2), // Navigate to Results tab
                          child: Text(
                            'View all ${_resultIpos.length} results →',
                          ),
                        ),
                      ),
                  ]),
                ),
              ),

            if (_error != null)
              SliverFillRemaining(
                child: Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.error_outline_rounded,
                        size: 48,
                        color: context.appError,
                      ),
                      const SizedBox(height: 12),
                      Text(
                        'Error loading IPOs',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                          color: context.appInk,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        _error!,
                        style: TextStyle(
                          fontSize: 13,
                          color: context.appInkMuted,
                        ),
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 20),
                      ElevatedButton.icon(
                        onPressed: () => _fetch(isRefresh: true),
                        icon: const Icon(Icons.refresh_rounded),
                        label: const Text('Retry'),
                      ),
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

// ── Components ────────────────────────────────────────────────────────────────
class _RevenueCard extends StatelessWidget {
  final double totalRevenue;
  final double totalInvested;
  final int tradeCount;
  final NumberFormat fmtMoney;
  final VoidCallback onTap;

  const _RevenueCard({
    required this.totalRevenue,
    required this.totalInvested,
    required this.tradeCount,
    required this.fmtMoney,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final roi = totalInvested == 0
        ? 0.0
        : ((totalRevenue - totalInvested) / totalInvested) * 100;

    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              context.appAccent.withValues(alpha: 0.15),
              context.appAccent.withValues(alpha: 0.05),
            ],
          ),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: context.appBorder),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text(
                  'Portfolio',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w500,
                    color: context.appInkMuted,
                  ),
                ),
                const Spacer(),
                Icon(
                  Icons.trending_up_rounded,
                  size: 16,
                  color: context.appAccent,
                ),
              ],
            ),
            const SizedBox(height: 12),
            Text(
              fmtMoney.format(totalRevenue),
              style: TextStyle(
                fontSize: 28,
                fontWeight: FontWeight.w700,
                color: context.appInk,
              ),
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                Text(
                  'ROI: ${roi.toStringAsFixed(2)}% • $tradeCount trades',
                  style: TextStyle(fontSize: 12, color: context.appInkMuted),
                ),
              ],
            ),
          ],
        ),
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
    final daysLeft = ipo.closeDate.difference(DateTime.now()).inDays;

    return GestureDetector(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: context.appSurface,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: context.appBorder),
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      ipo.companyName,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: context.appInk,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        TagChip(
                          label: 'Rs ${ipo.sharePrice}',
                          color: context.appAccent,
                          bgColor: context.appAccentLight,
                        ),
                        const SizedBox(width: 8),
                        if (daysLeft > 0)
                          TagChip(
                            label: '$daysLeft days left',
                            color: context.appWarning,
                            bgColor: context.appWarningLight,
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Icon(
                Icons.chevron_right_rounded,
                size: 20,
                color: context.appInkLight,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ResultCard extends StatelessWidget {
  final Ipo ipo;
  const _ResultCard({required this.ipo});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: context.appSurface,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: context.appBorder),
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    ipo.companyName,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: context.appInk,
                    ),
                  ),
                  const SizedBox(height: 6),
                  StatusBadge(
                    label: 'Result Announced',
                    type: StatusType.success,
                  ),
                ],
              ),
            ),
            const SizedBox(width: 12),
            Icon(
              Icons.check_circle_rounded,
              size: 20,
              color: context.appSuccess,
            ),
          ],
        ),
      ),
    );
  }
}

class _SkeletonLoader extends StatelessWidget {
  const _SkeletonLoader();

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 100),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Skeleton cards
          for (int i = 0; i < 3; i++)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Container(
                height: 100,
                decoration: BoxDecoration(
                  color: context.appSurfaceAlt,
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

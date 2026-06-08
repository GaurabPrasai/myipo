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
import '../theme/app_theme.dart';
import '../widgets/shared_widgets.dart';

class DashboardScreen extends StatefulWidget {
  final StorageService storage;
  const DashboardScreen({super.key, required this.storage});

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
    if (widget.storage.cacheIsStale || co == null) await _fetch();
  }

  Future<void> _fetch({bool isRefresh = false}) async {
    if (isRefresh) setState(() => _refreshing = true);
    try {
      final results = await Future.wait([
        IpoApiService.instance.fetchOpenIpos(),
        IpoApiService.instance.fetchResultIpos(),
      ]);
      final openIpos = results[0];
      final resultIpos = results[1];

      if (widget.storage.notificationsEnabled) {
        final seen = widget.storage.seenIpoIds;
        for (final ipo in openIpos) {
          if (!seen.contains(ipo.id)) {
            await NotificationService.instance.notifyNewIpo(ipo);
            await widget.storage.markIpoSeen(ipo.id);
          }
        }
        for (final ipo in resultIpos) {
          final key = 'result_${ipo.id}';
          if (!seen.contains(key)) {
            await NotificationService.instance.notifyResultOut(ipo);
            await widget.storage.markIpoSeen(key);
          }
        }
      }

      await widget.storage.cacheOpenIpos(openIpos);
      await widget.storage.cacheResultIpos(resultIpos);

      if (mounted)
        setState(() {
          _openIpos = openIpos;
          _resultIpos = resultIpos;
          _initialLoad = false;
          _refreshing = false;
          _error = null;
        });
    } catch (e) {
      if (mounted)
        setState(() {
          _error = e.toString();
          _initialLoad = false;
          _refreshing = false;
        });
    }
  }

  List<Account> get _accounts => widget.storage.getAccounts();
  List<AllotedTrade> get _trades => widget.storage.getTrades();

  double get _totalRevenue =>
      _trades.where((t) => t.sold).fold(0.0, (s, t) => s + (t.revenue ?? 0));
  double get _totalInvested =>
      _trades.where((t) => !t.sold).fold(0.0, (s, t) => s + t.investedAmount);

  Future<void> _toggleNotifications(bool v) async {
    if (v) {
      final granted = await NotificationService.instance.requestPermission();
      if (!granted && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Enable notifications in device settings'),
          ),
        );
        return;
      }
    }
    await widget.storage.setNotificationsEnabled(v);
    setState(() {});
    HapticFeedback.lightImpact();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final accounts = _accounts;
    final trades = _trades;
    final now = DateTime.now();
    final notifEnabled = widget.storage.notificationsEnabled;
    final fmtMoney = NumberFormat('#,##0', 'en_US');
    final fmtDate = DateFormat('EEEE, MMMM d');

    return Scaffold(
      backgroundColor: context.appBg,
      body: RefreshIndicator(
        onRefresh: () => _fetch(isRefresh: true),
        color: context.appAccent,
        backgroundColor: context.appSurface,
        displacement: 60,
        child: CustomScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            SliverAppBar(
              expandedHeight: 96,
              pinned: true,
              backgroundColor: context.appBg,
              surfaceTintColor: Colors.transparent,
              flexibleSpace: FlexibleSpaceBar(
                titlePadding: const EdgeInsets.fromLTRB(20, 0, 56, 14),
                title: Column(
                  mainAxisAlignment: MainAxisAlignment.end,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'NEPSE IPO',
                      style: TextStyle(
                        fontSize: 21,
                        fontWeight: FontWeight.w800,
                        color: context.appInk,
                        letterSpacing: -0.4,
                        height: 1,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      fmtDate.format(now),
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w400,
                        color: context.appInkMuted,
                      ),
                    ),
                  ],
                ),
              ),
              actions: [
                IconButton(
                  icon: Icon(
                    notifEnabled
                        ? Icons.notifications_rounded
                        : Icons.notifications_off_outlined,
                    size: 22,
                    color: notifEnabled
                        ? context.appAccent
                        : context.appInkLight,
                  ),
                  onPressed: () => _toggleNotifications(!notifEnabled),
                ),
              ],
            ),

            if (_initialLoad)
              const SliverFillRemaining(child: _SkeletonLoader())
            else
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 100),
                sliver: SliverList(
                  delegate: SliverChildListDelegate([
                    // ── Notif banner ─────────────────────────────────────
                    if (!notifEnabled)
                      _NotifBanner(onEnable: () => _toggleNotifications(true)),
                    if (!notifEnabled) const SizedBox(height: 14),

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
                    const SizedBox(height: 14),

                    // ── Stats row ────────────────────────────────────────
                    Row(
                      children: [
                        _StatCard(
                          label: 'Accounts',
                          value: '${accounts.length}',
                          icon: Icons.people_outline_rounded,
                        ),
                        const SizedBox(width: 10),
                        _StatCard(
                          label: 'Open IPOs',
                          value: '${_openIpos.length}',
                          icon: Icons.trending_up_rounded,
                          highlight: _openIpos.isNotEmpty,
                        ),
                        const SizedBox(width: 10),
                        _StatCard(
                          label: 'Results',
                          value: '${_resultIpos.length}',
                          icon: Icons.checklist_rounded,
                          highlight: _resultIpos.isNotEmpty,
                          highlightColor: context.appSuccess,
                        ),
                      ],
                    ),
                    const SizedBox(height: 28),

                    // ── Urgency banners ───────────────────────────────────
                    ..._openIpos
                        .where((i) => i.closingUrgent)
                        .map(
                          (ipo) => Padding(
                            padding: const EdgeInsets.only(bottom: 10),
                            child: _UrgentBanner(ipo: ipo),
                          ),
                        ),

                    // ── Open IPOs ─────────────────────────────────────────
                    const SectionHeader(title: 'Open for Application'),
                    const SizedBox(height: 10),
                    if (_error != null && _openIpos.isEmpty)
                      _InlineError(onRetry: () => _fetch())
                    else if (_openIpos.isEmpty)
                      _EmptyCard(
                        icon: Icons.inbox_outlined,
                        label: 'No IPOs open right now',
                      )
                    else
                      ..._openIpos.map(
                        (ipo) => Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: _IpoCard(ipo: ipo, isResult: false),
                        ),
                      ),
                    const SizedBox(height: 28),

                    // ── Results ──────────────────────────────────────────
                    const SectionHeader(title: 'Results Available'),
                    const SizedBox(height: 10),
                    if (_resultIpos.isEmpty)
                      _EmptyCard(
                        icon: Icons.hourglass_empty_rounded,
                        label: 'No results published yet',
                      )
                    else
                      ..._resultIpos.map(
                        (ipo) => Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: _IpoCard(ipo: ipo, isResult: true),
                        ),
                      ),
                    const SizedBox(height: 28),

                    // ── Accounts quick view ──────────────────────────────
                    SectionHeader(
                      title: 'Your Accounts',
                      trailing: Text(
                        '${accounts.length} saved',
                        style: TextStyle(
                          fontSize: 12,
                          color: context.appInkMuted,
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    if (accounts.isEmpty)
                      _EmptyCard(
                        icon: Icons.person_add_outlined,
                        label: 'No accounts yet — add one in Accounts tab',
                      )
                    else
                      Container(
                        decoration: BoxDecoration(
                          color: context.appSurface,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: context.appBorder),
                        ),
                        child: Column(
                          children: accounts
                              .asMap()
                              .entries
                              .map(
                                (e) => Column(
                                  children: [
                                    if (e.key > 0) FlatDivider(indent: 16),
                                    _AccountRow(account: e.value),
                                  ],
                                ),
                              )
                              .toList(),
                        ),
                      ),

                    if (_refreshing)
                      Padding(
                        padding: const EdgeInsets.only(top: 20),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            AppSpinner(size: 12),
                            const SizedBox(width: 8),
                            Text(
                              'Refreshing...',
                              style: TextStyle(
                                fontSize: 12,
                                color: context.appInkLight,
                              ),
                            ),
                          ],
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

// ── Revenue card ──────────────────────────────────────────────────────────────
class _RevenueCard extends StatelessWidget {
  final double totalRevenue, totalInvested;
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
    final isPos = totalRevenue >= 0;
    final hasData = tradeCount > 0;

    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: context.isDark
              ? const Color(0xFF1A1A18)
              : const Color(0xFF1A1917),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Total Revenue',
                    style: const TextStyle(
                      fontSize: 12,
                      color: Colors.white60,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    hasData
                        ? 'Rs. ${fmtMoney.format(totalRevenue.abs())}'
                        : 'Rs. 0',
                    style: TextStyle(
                      fontSize: 26,
                      fontWeight: FontWeight.w800,
                      height: 1,
                      color: !hasData
                          ? Colors.white
                          : isPos
                          ? const Color(0xFF4ADE80)
                          : const Color(0xFFF87171),
                    ),
                  ),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      if (hasData && totalInvested > 0) ...[
                        Text(
                          'Rs. ${fmtMoney.format(totalInvested)} invested',
                          style: const TextStyle(
                            fontSize: 11,
                            color: Colors.white38,
                          ),
                        ),
                        const Text(
                          '  ·  ',
                          style: TextStyle(color: Colors.white24),
                        ),
                      ],
                      Text(
                        '$tradeCount trade${tradeCount != 1 ? 's' : ''}',
                        style: const TextStyle(
                          fontSize: 11,
                          color: Colors.white38,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: const Icon(
                    Icons.bar_chart_rounded,
                    size: 20,
                    color: Colors.white54,
                  ),
                ),
                const SizedBox(height: 6),
                const Text(
                  'View',
                  style: TextStyle(
                    fontSize: 10,
                    color: Colors.white38,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

// ── Skeleton ──────────────────────────────────────────────────────────────────
class _SkeletonLoader extends StatefulWidget {
  const _SkeletonLoader();
  @override
  State<_SkeletonLoader> createState() => _SkeletonLoaderState();
}

class _SkeletonLoaderState extends State<_SkeletonLoader>
    with SingleTickerProviderStateMixin {
  late AnimationController _c;
  late Animation<double> _a;
  @override
  void initState() {
    super.initState();
    _c = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1200),
    )..repeat(reverse: true);
    _a = Tween(
      begin: 0.4,
      end: 1.0,
    ).animate(CurvedAnimation(parent: _c, curve: Curves.easeInOut));
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(
    opacity: _a,
    child: Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _Bone(height: 84, radius: 14),
          const SizedBox(height: 14),
          Row(
            children: List.generate(
              3,
              (_) => Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: _Bone(height: 76, radius: 12),
                ),
              ),
            ),
          ),
          const SizedBox(height: 28),
          _Bone(width: 140, height: 11, radius: 6),
          const SizedBox(height: 10),
          _Bone(height: 68, radius: 12),
          const SizedBox(height: 8),
          _Bone(height: 68, radius: 12),
        ],
      ),
    ),
  );
}

class _Bone extends StatelessWidget {
  final double? width;
  final double height, radius;
  const _Bone({this.width, required this.height, required this.radius});
  @override
  Widget build(BuildContext context) => Container(
    width: width,
    height: height,
    decoration: BoxDecoration(
      color: context.appBorder,
      borderRadius: BorderRadius.circular(radius),
    ),
  );
}

// ── Sub-widgets ───────────────────────────────────────────────────────────────
class _NotifBanner extends StatelessWidget {
  final VoidCallback onEnable;
  const _NotifBanner({required this.onEnable});
  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
    decoration: BoxDecoration(
      color: context.appAccentLight,
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: context.appAccent.withValues(alpha: 0.25)),
    ),
    child: Row(
      children: [
        Icon(Icons.notifications_outlined, size: 18, color: context.appAccent),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            'Get notified when IPOs open or results are out',
            style: TextStyle(
              fontSize: 13,
              color: context.appAccent,
              height: 1.3,
            ),
          ),
        ),
        const SizedBox(width: 10),
        GestureDetector(
          onTap: onEnable,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(
              color: context.appAccent,
              borderRadius: BorderRadius.circular(7),
            ),
            child: const Text(
              'Enable',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: Colors.white,
              ),
            ),
          ),
        ),
      ],
    ),
  );
}

class _UrgentBanner extends StatelessWidget {
  final Ipo ipo;
  const _UrgentBanner({required this.ipo});
  @override
  Widget build(BuildContext context) {
    final hrs = ipo.closeDate.difference(DateTime.now()).inHours;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: context.appWarningLight,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: context.appWarning.withValues(alpha: 0.3)),
      ),
      child: Row(
        children: [
          const Text('⏰', style: TextStyle(fontSize: 16)),
          const SizedBox(width: 10),
          Expanded(
            child: RichText(
              text: TextSpan(
                style: TextStyle(fontSize: 13, color: context.appWarning),
                children: [
                  TextSpan(
                    text: ipo.symbol,
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  TextSpan(
                    text:
                        ' closes in $hrs hour${hrs != 1 ? 's' : ''} — apply now',
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _StatCard extends StatelessWidget {
  final String label, value;
  final IconData icon;
  final bool highlight;
  final Color? highlightColor;
  const _StatCard({
    required this.label,
    required this.value,
    required this.icon,
    this.highlight = false,
    this.highlightColor,
  });

  @override
  Widget build(BuildContext context) {
    final hc = highlightColor ?? context.appAccent;
    return Expanded(
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 300),
        padding: const EdgeInsets.all(13),
        decoration: BoxDecoration(
          color: highlight ? hc : context.appSurface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: highlight ? hc : context.appBorder),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              icon,
              size: 17,
              color: highlight ? Colors.white54 : context.appInkMuted,
            ),
            const SizedBox(height: 8),
            Text(
              value,
              style: TextStyle(
                fontSize: 22,
                fontWeight: FontWeight.w800,
                color: highlight ? Colors.white : context.appInk,
                height: 1,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              label,
              style: TextStyle(
                fontSize: 10,
                color: highlight ? Colors.white60 : context.appInkMuted,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _IpoCard extends StatelessWidget {
  final Ipo ipo;
  final bool isResult;
  const _IpoCard({required this.ipo, required this.isResult});

  @override
  Widget build(BuildContext context) {
    final fmt = DateFormat('MMM d');
    final isUrgent = !isResult && ipo.closingUrgent;
    final daysLeft = ipo.daysLeft;
    final badgeLabel = isResult
        ? 'Result Out'
        : daysLeft <= 0
        ? 'Last day!'
        : daysLeft == 1
        ? 'Tomorrow'
        : fmt.format(ipo.closeDate);
    final badgeFg = isResult
        ? context.appSuccess
        : isUrgent
        ? context.appWarning
        : context.appAccent;
    final badgeBg = isResult
        ? context.appSuccessLight
        : isUrgent
        ? context.appWarningLight
        : context.appAccentLight;

    return Container(
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(
        color: context.appSurface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: isUrgent
              ? context.appWarning.withValues(alpha: 0.4)
              : context.appBorder,
        ),
      ),
      child: Row(
        children: [
          Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(
              color: isResult ? context.appSuccessLight : context.appSurfaceAlt,
              borderRadius: BorderRadius.circular(8),
            ),
            alignment: Alignment.center,
            child: Text(
              ipo.type.substring(0, ipo.type.length.clamp(0, 3)),
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w800,
                letterSpacing: 0.5,
                color: isResult ? context.appSuccess : context.appInkMuted,
              ),
            ),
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
                    color: context.appInk,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 2),
                Text(
                  '${ipo.symbol}  ·  Rs. ${ipo.sharePrice.toStringAsFixed(0)}',
                  style: TextStyle(fontSize: 12, color: context.appInkMuted),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
            decoration: BoxDecoration(
              color: badgeBg,
              borderRadius: BorderRadius.circular(7),
            ),
            child: Text(
              badgeLabel,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: badgeFg,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _AccountRow extends StatelessWidget {
  final Account account;
  const _AccountRow({required this.account});

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
    child: Row(
      children: [
        AppAvatar(name: account.name, size: 34),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                account.name,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w500,
                  color: context.appInk,
                ),
                overflow: TextOverflow.ellipsis,
              ),
              Text(
                account.maskedBoid,
                style: TextStyle(
                  fontSize: 11,
                  color: context.appInkMuted,
                  fontFamily: 'monospace',
                ),
              ),
            ],
          ),
        ),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
          decoration: BoxDecoration(
            color: context.appSurfaceAlt,
            borderRadius: BorderRadius.circular(5),
          ),
          child: Text(
            account.bankId,
            style: TextStyle(
              fontSize: 10,
              fontWeight: FontWeight.w600,
              color: context.appInkMuted,
            ),
          ),
        ),
      ],
    ),
  );
}

class _EmptyCard extends StatelessWidget {
  final IconData icon;
  final String label;
  const _EmptyCard({required this.icon, required this.label});
  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(17),
    decoration: BoxDecoration(
      color: context.appSurface,
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: context.appBorder),
    ),
    child: Row(
      children: [
        Icon(icon, size: 16, color: context.appInkLight),
        const SizedBox(width: 10),
        Text(label, style: TextStyle(fontSize: 13, color: context.appInkMuted)),
      ],
    ),
  );
}

class _InlineError extends StatelessWidget {
  final VoidCallback onRetry;
  const _InlineError({required this.onRetry});
  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
    decoration: BoxDecoration(
      color: context.appErrorLight,
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: context.appError.withValues(alpha: 0.2)),
    ),
    child: Row(
      children: [
        Icon(Icons.wifi_off_rounded, size: 16, color: context.appError),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            'Could not load — using cached data',
            style: TextStyle(fontSize: 13, color: context.appError),
          ),
        ),
        GestureDetector(
          onTap: onRetry,
          child: Text(
            'Retry',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: context.appError,
            ),
          ),
        ),
      ],
    ),
  );
}

/// One share held in a MeroShare (demat) account.
class Holding {
  final String symbol;
  final String companyName;
  final double units;
  final double lastPrice;

  /// Average cost from the MeroShare WACC report, or null if it has none.
  final double? syncedWacc;

  /// Units covered by [syncedWacc]; can be fewer than [units] when newer
  /// purchases have not been confirmed in MeroShare yet.
  final double? waccUnits;

  /// Average cost typed in by the user; used only without [syncedWacc].
  final double? manualWacc;

  const Holding({
    required this.symbol,
    required this.companyName,
    required this.units,
    required this.lastPrice,
    this.syncedWacc,
    this.waccUnits,
    this.manualWacc,
  });

  double? get wacc => syncedWacc ?? manualWacc;

  double get value => units * lastPrice;
  double? get cost => wacc == null ? null : units * wacc!;

  /// Gain before selling charges and tax; null when cost or price is unknown.
  double? get gain =>
      cost == null || lastPrice <= 0 ? null : value - cost!;

  bool get waccIsPartial =>
      syncedWacc != null && waccUnits != null && waccUnits! < units;

  Holding withSyncedWacc(double? wacc, double? units) => _copy(
    syncedWacc: wacc,
    waccUnits: units,
    manualWacc: manualWacc,
  );

  Holding withManualWacc(double? wacc) => _copy(
    syncedWacc: syncedWacc,
    waccUnits: waccUnits,
    manualWacc: wacc,
  );

  Holding _copy({
    required double? syncedWacc,
    required double? waccUnits,
    required double? manualWacc,
  }) => Holding(
    symbol: symbol,
    companyName: companyName,
    units: units,
    lastPrice: lastPrice,
    syncedWacc: syncedWacc,
    waccUnits: waccUnits,
    manualWacc: manualWacc,
  );

  Map<String, dynamic> toJson() => {
    'symbol': symbol,
    'companyName': companyName,
    'units': units,
    'lastPrice': lastPrice,
    'syncedWacc': syncedWacc,
    'waccUnits': waccUnits,
    'manualWacc': manualWacc,
  };

  factory Holding.fromJson(Map<String, dynamic> j) => Holding(
    symbol: j['symbol'] as String,
    companyName: j['companyName'] as String? ?? '',
    units: (j['units'] as num).toDouble(),
    lastPrice: (j['lastPrice'] as num?)?.toDouble() ?? 0,
    syncedWacc: (j['syncedWacc'] as num?)?.toDouble(),
    waccUnits: (j['waccUnits'] as num?)?.toDouble(),
    manualWacc: (j['manualWacc'] as num?)?.toDouble(),
  );
}

/// The last synced holdings of one account.
class AccountHoldings {
  final String accountId;
  final DateTime syncedAt;

  /// False when MeroShare returned the shares but not their average costs.
  final bool waccLoaded;
  final List<Holding> holdings;

  const AccountHoldings({
    required this.accountId,
    required this.syncedAt,
    required this.holdings,
    this.waccLoaded = true,
  });

  /// How many shares have an average cost typed in by the user.
  int get typedCostCount => holdings.where((h) => h.manualWacc != null).length;

  /// Keeps costs from [previous] that this sync could not provide: always the
  /// typed-in ones, and MeroShare's own when its WACC report failed to load.
  AccountHoldings carryCostsFrom(AccountHoldings? previous) {
    if (previous == null) return this;
    final old = {for (final h in previous.holdings) h.symbol: h};
    return withHoldings([
      for (final h in holdings)
        if (old[h.symbol] case final before?)
          (waccLoaded
                  ? h
                  : h.withSyncedWacc(before.syncedWacc, before.waccUnits))
              .withManualWacc(before.manualWacc)
        else
          h,
    ]);
  }

  AccountHoldings withHoldings(List<Holding> next) => AccountHoldings(
    accountId: accountId,
    syncedAt: syncedAt,
    waccLoaded: waccLoaded,
    holdings: next,
  );

  Map<String, dynamic> toJson() => {
    'accountId': accountId,
    'syncedAt': syncedAt.toIso8601String(),
    'waccLoaded': waccLoaded,
    'holdings': holdings.map((h) => h.toJson()).toList(),
  };

  factory AccountHoldings.fromJson(Map<String, dynamic> j) => AccountHoldings(
    accountId: j['accountId'] as String,
    syncedAt: DateTime.parse(j['syncedAt'] as String),
    waccLoaded: j['waccLoaded'] as bool? ?? true,
    holdings: (j['holdings'] as List)
        .map((e) => Holding.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList(),
  );
}

/// Totals over a set of holdings. Gain covers only shares whose cost and price
/// are both known; [withoutCost] counts the rest.
class HoldingsSummary {
  final double knownCost;
  final double gain;
  final int withoutCost;

  const HoldingsSummary({
    required this.knownCost,
    required this.gain,
    required this.withoutCost,
  });

  factory HoldingsSummary.of(Iterable<Holding> holdings) {
    var knownCost = 0.0, gain = 0.0;
    var withoutCost = 0;
    for (final h in holdings) {
      final g = h.gain;
      if (g == null) {
        withoutCost++;
      } else {
        gain += g;
        knownCost += h.cost!;
      }
    }
    return HoldingsSummary(
      knownCost: knownCost,
      gain: gain,
      withoutCost: withoutCost,
    );
  }

  double get gainPercent => knownCost <= 0 ? 0 : gain / knownCost * 100;
}

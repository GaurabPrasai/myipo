import 'dart:math' as math;

/// NEPSE trading charges and Nepal capital gains tax (CGT) for listed ordinary
/// shares sold by individuals resident in Nepal.
///
/// Rates checked on 2026-12-28 against secondary sources (not the Gazette):
/// - CGT: https://www.sharesansar.com/newsdetail/capital-gains-tax-rates-reduced-decision-published-in-gazette-2026-09-22
///   and https://careerkyt.com/guides/capital-gains-tax-on-shares-nepal/
/// - Charges: https://nepseiq.com/learn/nepse-broker-commission-sebon-fee-dp-charge
const double sebonFeeRate = 0.00015;
const double dpCharge = 25;
const double minBrokerCommission = 10;

/// Usual cost of a bonus share: its face value, which is how it is taxed.
const double bonusShareCost = 100;

/// A sale is long term when the shares were held for more than this many days.
const int longTermHoldingDays = 365;

/// Oldest sale date [cgtRatesOn] knows the rates for (start of FY 2082/83).
final DateTime earliestSupportedSaleDate = DateTime(2025, 7, 17);

/// Broker commission slabs. The rate applies to the whole amount, not band by
/// band.
const List<({double upTo, double rate})> _commissionSlabs = [
  (upTo: 50000, rate: 0.0036),
  (upTo: 500000, rate: 0.0033),
  (upTo: 2000000, rate: 0.0031),
  (upTo: 10000000, rate: 0.0027),
  (upTo: double.infinity, rate: 0.0024),
];

double brokerCommission(double amount) {
  if (amount <= 0) return 0;
  final slab = _commissionSlabs.firstWhere((s) => amount <= s.upTo);
  return math.max(minBrokerCommission, amount * slab.rate);
}

double sebonFee(double amount) => amount <= 0 ? 0 : amount * sebonFeeRate;

/// All charges on one buy or sell order of [amount].
double tradingCharges(double amount) => amount <= 0
    ? 0
    : brokerCommission(amount) + sebonFee(amount) + dpCharge;

class CgtRates {
  final double shortTerm;
  final double longTerm;
  const CgtRates({required this.shortTerm, required this.longTerm});

  double rateFor({required bool longTermHolding}) =>
      longTermHolding ? longTerm : shortTerm;
}

/// CGT rates by date of sale.
CgtRates cgtRatesOn(DateTime saleDate) {
  final day = DateTime(saleDate.year, saleDate.month, saleDate.day);
  if (!day.isBefore(DateTime(2026, 9, 22))) {
    return const CgtRates(shortTerm: 0.05, longTerm: 0.0375);
  }
  if (!day.isBefore(DateTime(2026, 7, 17))) {
    return const CgtRates(shortTerm: 0.10, longTerm: 0.075);
  }
  return const CgtRates(shortTerm: 0.075, longTerm: 0.05);
}

enum PurchaseKind {
  /// Bought on the market: broker commission, SEBON fee and DP charge apply.
  market,

  /// IPO, FPO, right share or auctioned issue: only the price is paid.
  issue,

  /// Bonus share.
  bonus,
}

class PurchaseLot {
  final PurchaseKind kind;
  final double units;
  final double price;

  const PurchaseLot({
    required this.kind,
    required this.units,
    required this.price,
  });

  double get cost {
    final amount = units * price;
    return kind == PurchaseKind.market
        ? amount + tradingCharges(amount)
        : amount;
  }
}

class WaccResult {
  final double units;
  final double totalCost;
  const WaccResult({required this.units, required this.totalCost});

  /// Weighted average cost of capital: average cost of one share.
  double get wacc => units <= 0 ? 0 : totalCost / units;
}

WaccResult calculateWacc(Iterable<PurchaseLot> lots) {
  var units = 0.0;
  var cost = 0.0;
  for (final lot in lots) {
    units += lot.units;
    cost += lot.cost;
  }
  return WaccResult(units: units, totalCost: cost);
}

class SaleEstimate {
  final double amount;
  final double commission;
  final double sebon;
  final double dp;
  final double cost;
  final double taxRate;

  const SaleEstimate({
    required this.amount,
    required this.commission,
    required this.sebon,
    required this.dp,
    required this.cost,
    required this.taxRate,
  });

  double get charges => commission + sebon + dp;

  /// Gain that is taxed; negative for a loss.
  double get gain => amount - charges - cost;

  /// A loss is not taxed.
  double get tax => gain > 0 ? gain * taxRate : 0;

  /// Money that reaches the seller.
  double get receivable => amount - charges - tax;

  double get profit => receivable - cost;

  double get profitPercent => cost <= 0 ? 0 : profit / cost * 100;
}

SaleEstimate estimateSale({
  required double units,
  required double wacc,
  required double salePrice,
  required bool longTermHolding,
  required DateTime saleDate,
}) {
  final amount = units * salePrice;
  return SaleEstimate(
    amount: amount,
    commission: brokerCommission(amount),
    sebon: sebonFee(amount),
    dp: amount > 0 ? dpCharge : 0,
    cost: units * wacc,
    taxRate: cgtRatesOn(saleDate).rateFor(longTermHolding: longTermHolding),
  );
}

/// Lowest price per share, rounded up to a paisa, at which selling [units]
/// covers their cost and the selling charges.
double breakEvenPrice({required double units, required double wacc}) {
  if (units <= 0 || wacc < 0) return 0;
  final cost = units * wacc;
  // Net proceeds only ever rise with the amount, so bisect.
  var low = cost;
  var high = cost * 1.01 + 100;
  for (var i = 0; i < 80; i++) {
    final mid = (low + high) / 2;
    if (mid - tradingCharges(mid) >= cost) {
      high = mid;
    } else {
      low = mid;
    }
  }
  return (high / units * 100 - 1e-6).ceilToDouble() / 100;
}

import '../models/portfolio.dart';

/// Aggregated portfolio metrics.
///
/// ROI is computed on **realized** (sold) trades only: realized profit divided
/// by the cost basis of sold trades. Unsold invested capital is tracked
/// separately and never enters the ROI denominator.
class PortfolioSummary {
  final double realizedProfit;
  final double realizedCostBasis;
  final double unrealizedInvested;
  final int soldTradeCount;
  final int totalTradeCount;

  const PortfolioSummary({
    required this.realizedProfit,
    required this.realizedCostBasis,
    required this.unrealizedInvested,
    required this.soldTradeCount,
    required this.totalTradeCount,
  });

  /// Realized ROI percentage, guarded against divide-by-zero.
  double get realizedRoiPercent =>
      realizedCostBasis <= 0 ? 0.0 : (realizedProfit / realizedCostBasis) * 100;
}

PortfolioSummary summarizePortfolio(Iterable<AllotedTrade> trades) {
  double profit = 0;
  double soldCost = 0;
  double unrealized = 0;
  int soldCount = 0;
  int total = 0;

  for (final trade in trades) {
    total++;
    if (trade.sold && trade.soldPrice != null) {
      soldCount++;
      soldCost += trade.investedAmount;
      profit += (trade.soldPrice! - trade.issuePrice) * trade.sharesAllotted;
    } else if (!trade.sold) {
      unrealized += trade.investedAmount;
    }
  }

  return PortfolioSummary(
    realizedProfit: profit,
    realizedCostBasis: soldCost,
    unrealizedInvested: unrealized,
    soldTradeCount: soldCount,
    totalTradeCount: total,
  );
}

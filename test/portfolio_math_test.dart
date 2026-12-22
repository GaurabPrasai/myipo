import 'package:flutter_test/flutter_test.dart';
import 'package:myipo/models/portfolio.dart';
import 'package:myipo/utils/portfolio_math.dart';

AllotedTrade _trade({
  required String id,
  required int shares,
  required double issuePrice,
  bool sold = false,
  double? soldPrice,
}) {
  return AllotedTrade(
    id: id,
    accountId: 'acc',
    accountName: 'Ram',
    ipoId: 'ipo',
    companyName: 'Company',
    symbol: 'CMP',
    ipoType: 'IPO',
    sharesAllotted: shares,
    issuePrice: issuePrice,
    allotedDate: DateTime(2026, 1, 1),
    sold: sold,
    soldPrice: soldPrice,
    soldDate: sold ? DateTime(2026, 2, 1) : null,
  );
}

void main() {
  group('summarizePortfolio', () {
    test('ROI uses sold-trade cost basis, not unsold invested cost', () {
      final summary = summarizePortfolio([
        // Sold: cost 10*100 = 1000, profit (150-100)*10 = 500
        _trade(id: '1', shares: 10, issuePrice: 100, sold: true, soldPrice: 150),
        // Unsold: invested 100*100 = 10000 — must NOT dilute ROI
        _trade(id: '2', shares: 100, issuePrice: 100),
      ]);

      expect(summary.realizedProfit, 500);
      expect(summary.realizedCostBasis, 1000);
      expect(summary.unrealizedInvested, 10000);
      expect(summary.realizedRoiPercent, 50.0);
      expect(summary.soldTradeCount, 1);
      expect(summary.totalTradeCount, 2);
    });

    test('ROI handles zero sold cost basis (no divide by zero)', () {
      final summary = summarizePortfolio([
        _trade(id: '1', shares: 10, issuePrice: 100),
      ]);
      expect(summary.realizedProfit, 0);
      expect(summary.realizedCostBasis, 0);
      expect(summary.realizedRoiPercent, 0.0);
    });

    test('empty portfolio returns zeros', () {
      final summary = summarizePortfolio(const []);
      expect(summary.realizedProfit, 0);
      expect(summary.realizedCostBasis, 0);
      expect(summary.unrealizedInvested, 0);
      expect(summary.realizedRoiPercent, 0.0);
      expect(summary.totalTradeCount, 0);
    });

    test('loss trade yields negative ROI over its cost basis', () {
      final summary = summarizePortfolio([
        _trade(id: '1', shares: 20, issuePrice: 200, sold: true, soldPrice: 150),
      ]);
      expect(summary.realizedProfit, -1000);
      expect(summary.realizedCostBasis, 4000);
      expect(summary.realizedRoiPercent, -25.0);
    });

    test('sold trade without soldPrice is ignored for realized math', () {
      final summary = summarizePortfolio([
        _trade(id: '1', shares: 10, issuePrice: 100, sold: true),
      ]);
      expect(summary.realizedProfit, 0);
      expect(summary.realizedCostBasis, 0);
      expect(summary.realizedRoiPercent, 0.0);
      expect(summary.soldTradeCount, 0);
      expect(summary.totalTradeCount, 1);
    });
  });
}

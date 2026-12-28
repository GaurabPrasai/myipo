import 'package:flutter_test/flutter_test.dart';
import 'package:myipo/utils/share_tax.dart';

void main() {
  test('broker commission applies one slab rate to the whole amount', () {
    expect(brokerCommission(0), 0);
    expect(brokerCommission(1000), 10); // minimum
    expect(brokerCommission(50000), closeTo(180, 1e-6));
    expect(brokerCommission(50001), closeTo(165.0033, 1e-6));
    expect(brokerCommission(500000), closeTo(1650, 1e-6));
    expect(brokerCommission(560000), closeTo(1736, 1e-6));
    expect(brokerCommission(2000000), closeTo(6200, 1e-6));
    expect(brokerCommission(10000000), closeTo(27000, 1e-6));
    expect(brokerCommission(20000000), closeTo(48000, 1e-6));
  });

  test('tax rates follow the sale date', () {
    void check(DateTime d, double short, double long) {
      final r = cgtRatesOn(d);
      expect((r.shortTerm, r.longTerm), (short, long), reason: '$d');
    }

    check(DateTime(2026, 7, 16, 23, 59), 0.075, 0.05);
    check(DateTime(2026, 7, 17), 0.10, 0.075);
    check(DateTime(2026, 9, 21, 23, 59), 0.10, 0.075);
    check(DateTime(2026, 9, 22), 0.05, 0.0375);
    check(DateTime(2026, 12, 28), 0.05, 0.0375);
  });

  test('WACC adds charges to market purchases only', () {
    final r = calculateWacc(const [
      PurchaseLot(kind: PurchaseKind.market, units: 100, price: 1000),
      PurchaseLot(kind: PurchaseKind.issue, units: 10, price: 100),
      PurchaseLot(kind: PurchaseKind.bonus, units: 20, price: 100),
    ]);
    // 1,00,000 + 330 commission + 15 SEBON + 25 DP, then 1,000 and 2,000.
    expect(r.totalCost, closeTo(103370, 1e-6));
    expect(r.units, 130);
    expect(r.wacc, closeTo(103370 / 130, 1e-9));
    expect(calculateWacc(const []).wacc, 0);
  });

  test('a gain is taxed after charges and cost', () {
    // Published worked example: bought for 4,50,000 and sold for 5,60,000,
    // taxable gain 1,06,577.50.
    final cost = const PurchaseLot(
      kind: PurchaseKind.market,
      units: 1000,
      price: 450,
    ).cost;
    final s = estimateSale(
      units: 1000,
      wacc: cost / 1000,
      salePrice: 560,
      longTermHolding: false,
      saleDate: DateTime(2026, 12, 28),
    );
    expect(s.gain, closeTo(106577.5, 0.01));
    expect(s.tax, closeTo(5328.88, 0.01));
    expect(s.receivable, closeTo(560000 - 1736 - 84 - 25 - 5328.875, 0.01));
    expect(s.profit, closeTo(s.gain - s.tax, 0.01));
  });

  test('a loss is not taxed', () {
    final s = estimateSale(
      units: 10,
      wacc: 500,
      salePrice: 400,
      longTermHolding: true,
      saleDate: DateTime(2026, 12, 28),
    );
    expect(s.gain, lessThan(-1000));
    expect(s.tax, 0);
    expect(s.profit, s.gain);
  });

  test('break-even price is the lowest paisa that avoids a loss', () {
    for (final (units, wacc) in [
      (10.0, 100.0),
      (100.0, 499.0), // near the 50,000 slab edge
      (1000.0, 498.4), // near the 5,00,000 slab edge
      (25000.0, 450.0),
    ]) {
      double gainAt(double p) => estimateSale(
        units: units,
        wacc: wacc,
        salePrice: p,
        longTermHolding: false,
        saleDate: DateTime(2026, 12, 28),
      ).gain;
      final p = breakEvenPrice(units: units, wacc: wacc);
      expect(gainAt(p), greaterThanOrEqualTo(-1e-3), reason: '$units@$wacc');
      expect(gainAt(p - 0.01), lessThan(0), reason: '$units@$wacc');
    }
  });
}

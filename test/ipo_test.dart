import 'package:flutter_test/flutter_test.dart';
import 'package:myipo/models/ipo.dart';

Ipo _ipo({
  required String id,
  required String status,
  required DateTime closeDate,
  String name = 'Test IPO',
  DateTime? openDate,
}) {
  return Ipo(
    id: id,
    companyName: name,
    symbol: 'TST',
    type: 'IPO',
    openDate: openDate ?? DateTime(2026, 12, 1),
    closeDate: closeDate,
    sharePrice: 100,
    minShares: 10,
    status: status,
  );
}

void main() {
  group('Ipo open-state filtering', () {
    test('drops stale cached open IPO whose close date has passed', () {
      final now = DateTime(2026, 12, 19, 16);
      final stale = _ipo(
        id: '790',
        status: 'open',
        closeDate: DateTime(2026, 6, 21, 14, 22),
        name: 'Mount Everest Power Development Limited',
      );
      final result = Ipo.filterOpenAt([stale], now);
      expect(result, isEmpty);
      expect(stale.isOpenAt(now), isFalse);
    });

    test('keeps an issue closing today through end of day', () {
      final now = DateTime(2026, 12, 19, 23, 30);
      final closesToday = _ipo(
        id: '1',
        status: 'open',
        closeDate: DateTime(2026, 12, 19),
      );
      expect(closesToday.isOpenAt(now), isTrue);
      expect(closesToday.daysLeftAt(now), 0);
      expect(closesToday.closingUrgentAt(now), isTrue);
    });

    test('excludes result_out entries from open listings', () {
      final now = DateTime(2026, 12, 19);
      final resultOut = _ipo(
        id: '2',
        status: 'result_out',
        closeDate: DateTime(2026, 12, 25),
      );
      expect(resultOut.isOpenAt(now), isFalse);
    });

    test('dedupes by id and sorts soonest closing first', () {
      final now = DateTime(2026, 12, 19);
      final later = _ipo(
        id: 'b',
        status: 'open',
        closeDate: DateTime(2026, 12, 28),
      );
      final sooner = _ipo(
        id: 'a',
        status: 'open',
        closeDate: DateTime(2026, 12, 22),
      );
      final duplicate = _ipo(
        id: 'a',
        status: 'open',
        closeDate: DateTime(2026, 12, 23),
      );
      final filtered = Ipo.filterOpenAt([later, sooner, duplicate], now);
      expect(filtered.map((e) => e.id), ['a', 'b']);
      expect(filtered.first.closeDate, DateTime(2026, 12, 22));
    });

    test('calendar daysLeft does not go negative a day early', () {
      // close date is Dec 20; now is Dec 19 -> 1 day left even late in the day.
      final ipo = _ipo(
        id: '3',
        status: 'open',
        closeDate: DateTime(2026, 12, 20),
      );
      final now = DateTime(2026, 12, 19, 23, 59);
      expect(ipo.daysLeftAt(now), 1);
      expect(ipo.closingUrgentAt(now), isTrue);
      expect(ipo.daysLeftAt(DateTime(2026, 12, 18, 8, 0)), 2);
      expect(ipo.closingUrgentAt(DateTime(2026, 12, 18, 8, 0)), isFalse);
    });
  });

  group('Ipo serialization', () {
    test('round-trips all fields', () {
      final ipo = Ipo(
        id: '42',
        companyName: 'Example Power Ltd',
        symbol: 'EXPL',
        type: 'FPO',
        openDate: DateTime(2026, 12, 15),
        closeDate: DateTime(2026, 12, 22),
        sharePrice: 125.5,
        minShares: 10,
        status: 'open',
        resultAvailable: true,
      );
      final restored = Ipo.fromJson(ipo.toJson());
      expect(restored.id, ipo.id);
      expect(restored.companyName, ipo.companyName);
      expect(restored.symbol, ipo.symbol);
      expect(restored.type, ipo.type);
      expect(restored.openDate, ipo.openDate);
      expect(restored.closeDate, ipo.closeDate);
      expect(restored.sharePrice, ipo.sharePrice);
      expect(restored.minShares, ipo.minShares);
      expect(restored.status, ipo.status);
      expect(restored.resultAvailable, isTrue);
    });

    test('tolerates missing legacy fields', () {
      final restored = Ipo.fromJson({'id': '7', 'companyName': 'X'});
      expect(restored.id, '7');
      expect(restored.symbol, '');
      expect(restored.minShares, 10);
      expect(restored.status, 'open');
      expect(restored.datesConfirmed, isFalse);
    });

    test('undated upcoming and open issues sort after dated issues', () {
      final now = DateTime(2026, 12, 23);
      final undatedOpen = Ipo.fromJson({
        'id': 'u1',
        'companyName': 'Undated Right',
        'symbol': 'UR',
        'type': 'RIGHT',
        'status': 'open',
        'openDate': '',
        'closeDate': '',
      });
      expect(undatedOpen.datesConfirmed, isFalse);
      expect(undatedOpen.isOpenAt(now), isTrue);
      expect(undatedOpen.closingUrgentAt(now), isFalse);

      final datedUpcoming = Ipo.fromJson({
        'id': 'd1',
        'companyName': 'Dated IPO',
        'symbol': 'DI',
        'type': 'IPO',
        'status': 'upcoming',
        'openDate': '2027-01-01',
        'closeDate': '2027-01-05',
      });
      final undatedUpcoming = Ipo.fromJson({
        'id': 'u2',
        'companyName': 'Pipeline Debenture',
        'symbol': 'PD',
        'type': 'DEBENTURE',
        'status': 'upcoming',
        'openDate': '',
        'closeDate': '',
      });
      final sorted = Ipo.filterUpcomingAt(
        [undatedUpcoming, datedUpcoming],
        now,
      );
      expect(sorted.map((e) => e.id), ['d1', 'u2']);
    });
  });
}

import 'package:flutter_test/flutter_test.dart';
import 'package:myipo/models/apply_journal.dart';
import 'package:myipo/models/ipo.dart';

void main() {
  final ipo = Ipo(
    id: '790',
    companyName: 'Test Hydropower Ltd',
    symbol: 'THL',
    type: 'IPO',
    openDate: DateTime(2026, 12, 15),
    closeDate: DateTime(2026, 12, 22),
    sharePrice: 100,
    minShares: 10,
    status: 'open',
  );

  group('ApplyJournal', () {
    test('round-trips pending accounts and completed results', () {
      final journal = ApplyJournal(
        ipo: ipo,
        appliedKitta: 20,
        pendingAccountIds: ['acc-2', 'acc-3'],
        results: {
          'acc-1': const ApplyResult(
            accountId: 'acc-1',
            success: false,
            message: 'Insufficient balance',
            errorCode: 'E1',
          ),
        },
        paused: true,
        updatedAt: DateTime(2026, 12, 19, 12, 30),
      );

      final restored = ApplyJournal.fromJson(journal.toJson());
      expect(restored.ipo.id, '790');
      expect(restored.ipo.companyName, 'Test Hydropower Ltd');
      expect(restored.appliedKitta, 20);
      expect(restored.pendingAccountIds, ['acc-2', 'acc-3']);
      expect(restored.results.keys, ['acc-1']);
      expect(restored.results['acc-1']!.success, isFalse);
      expect(restored.results['acc-1']!.message, 'Insufficient balance');
      expect(restored.paused, isTrue);
      expect(restored.updatedAt, DateTime(2026, 12, 19, 12, 30));
      expect(restored.totalCount, 3);
    });

    test('tracks completion and success/failure counts', () {
      final journal = ApplyJournal(
        ipo: ipo,
        appliedKitta: 10,
        pendingAccountIds: const ['acc-3'],
        results: {
          'acc-1': const ApplyResult(accountId: 'acc-1', success: true),
          'acc-2': const ApplyResult(
            accountId: 'acc-2',
            success: false,
            message: 'Failed',
          ),
        },
        paused: false,
      );
      expect(journal.isComplete, isFalse);
      expect(journal.successCount, 1);
      expect(journal.failedCount, 1);

      final finished = journal.copyWith(pendingAccountIds: const []);
      expect(finished.isComplete, isTrue);
    });

    test('invalid journal throws FormatException', () {
      expect(
        () => ApplyJournal.fromJson({'appliedKitta': 10}),
        throwsFormatException,
      );
    });

    test('falls back to IPO minShares when stored kitta is missing', () {
      final restored = ApplyJournal.fromJson({
        'ipo': ipo.toJson(),
        'pendingAccountIds': ['acc-1'],
        'results': <String, dynamic>{},
      });
      expect(restored.appliedKitta, 10);
      expect(restored.paused, isTrue);
    });

    test('round-trips per-account kitta overrides', () {
      final journal = ApplyJournal(
        ipo: ipo,
        appliedKitta: 10,
        kittaOverrides: const {'acc-1': 20, 'acc-2': 30},
        pendingAccountIds: const ['acc-3'],
        results: const {},
        paused: true,
      );

      final restored = ApplyJournal.fromJson(journal.toJson());

      expect(restored.appliedKitta, 10);
      expect(restored.kittaOverrides, {'acc-1': 20, 'acc-2': 30});
      expect(restored.kittaFor('acc-1'), 20);
      expect(restored.kittaFor('acc-2'), 30);
      expect(restored.kittaFor('acc-3'), 10);
      expect(restored.totalKitta(['acc-1', 'acc-2', 'acc-3']), 60);
    });

    test('kittaFor falls back to appliedKitta without overrides', () {
      final journal = ApplyJournal.fromJson({
        'ipo': ipo.toJson(),
        'appliedKitta': 25,
        'pendingAccountIds': ['acc-1', 'acc-2'],
        'results': <String, dynamic>{},
      });

      expect(journal.kittaOverrides, isEmpty);
      expect(journal.kittaFor('acc-1'), 25);
      expect(journal.totalKitta(['acc-1', 'acc-2']), 50);
      expect(journal.toJson().containsKey('kittaOverrides'), isFalse);
    });

    test('ignores invalid kitta overrides from corrupt JSON', () {
      final restored = ApplyJournal.fromJson({
        'ipo': ipo.toJson(),
        'appliedKitta': 10,
        'kittaOverrides': {
          'acc-1': 20,
          'acc-2': 0,
          'acc-3': -5,
          'acc-4': 'nope',
          'acc-5': null,
        },
        'pendingAccountIds': ['acc-1'],
        'results': <String, dynamic>{},
      });

      expect(restored.kittaOverrides, {'acc-1': 20});
    });

    test('copyWith preserves overrides unless replaced', () {
      final journal = ApplyJournal(
        ipo: ipo,
        appliedKitta: 10,
        kittaOverrides: const {'acc-1': 20},
        pendingAccountIds: const ['acc-2'],
        results: const {},
      );

      final updated = journal.copyWith(paused: false);
      expect(updated.kittaOverrides, {'acc-1': 20});
      expect(updated.appliedKitta, 10);
      expect(updated.paused, isFalse);

      final replaced = journal.copyWith(kittaOverrides: const {'acc-2': 40});
      expect(replaced.kittaOverrides, {'acc-2': 40});
      expect(replaced.kittaFor('acc-1'), 10);
      expect(replaced.kittaFor('acc-2'), 40);
    });
  });
}

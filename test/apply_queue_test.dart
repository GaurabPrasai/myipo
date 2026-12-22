import 'dart:async';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:myipo/models/account.dart';
import 'package:myipo/models/ipo.dart';
import 'package:myipo/services/apply_queue.dart';

Account _account(String id) => Account(
  id: id,
  name: 'Account $id',
  boid: '12345678',
  demat: '1301234567890123',
  dpClientId: '146',
  username: 'user$id',
  crn: '1234567890',
  pin: '1234',
  password: 'password',
  isVerified: true,
);

ApplyResult _ok(String id) => ApplyResult(
  accountId: id,
  success: true,
  message: 'Applied successfully',
);

void main() {
  group('ApplyQueue', () {
    test('applies accounts sequentially in order with per-account kitta', () async {
      final applied = <String>[];
      final delayed = <Duration>[];
      final queue = ApplyQueue(
        accounts: [_account('a1'), _account('a2'), _account('a3')],
        kittaFor: (account) => account.id == 'a2' ? 30 : 10,
        apply: (account, kitta) async {
          applied.add('${account.id}:$kitta');
          return _ok(account.id);
        },
        delay: (duration) async {
          delayed.add(duration);
        },
        random: Random(7),
      );

      final outcome = await queue.run();

      expect(applied, ['a1:10', 'a2:30', 'a3:10']);
      expect(delayed.length, 2);
      expect(outcome.status, ApplyQueueStatus.completed);
      expect(outcome.isComplete, isTrue);
      expect(outcome.isPaused, isFalse);
      expect(outcome.isCancelled, isFalse);
      expect(outcome.total, 3);
      expect(outcome.completedAccountIds, ['a1', 'a2', 'a3']);
      expect(outcome.pendingAccountIds, isEmpty);
      expect(outcome.results.keys, ['a1', 'a2', 'a3']);
      expect(outcome.successCount, 3);
      expect(outcome.failedCount, 0);
    });

    test('keeps every jittered delay within 2500–3500ms', () async {
      for (var seed = 0; seed < 12; seed++) {
        final delayed = <Duration>[];
        final queue = ApplyQueue(
          accounts: [
            _account('a1'),
            _account('a2'),
            _account('a3'),
            _account('a4'),
          ],
          kittaFor: (_) => 10,
          apply: (account, _) async => _ok(account.id),
          delay: (duration) async {
            delayed.add(duration);
          },
          random: Random(seed),
        );

        final outcome = await queue.run();

        expect(outcome.status, ApplyQueueStatus.completed);
        expect(delayed.length, 3, reason: 'one delay between each pair');
        for (final duration in delayed) {
          expect(
            duration.inMilliseconds,
            inInclusiveRange(2500, 3500),
            reason: 'seed $seed produced ${duration.inMilliseconds}ms',
          );
        }
      }
    });

    test('does not delay after the final account', () async {
      final delayed = <Duration>[];
      final applied = <String>[];
      final queue = ApplyQueue(
        accounts: [_account('only')],
        kittaFor: (_) => 10,
        apply: (account, _) async {
          applied.add(account.id);
          return _ok(account.id);
        },
        delay: (duration) async {
          delayed.add(duration);
        },
        random: Random(3),
      );

      final outcome = await queue.run();

      expect(applied, ['only']);
      expect(delayed, isEmpty);
      expect(outcome.status, ApplyQueueStatus.completed);
    });

    test('completes an empty account list without applying or delaying', () async {
      var applyCalls = 0;
      var delayCalls = 0;
      final queue = ApplyQueue(
        accounts: const [],
        kittaFor: (_) => 10,
        apply: (account, _) async {
          applyCalls++;
          return _ok(account.id);
        },
        delay: (_) async {
          delayCalls++;
        },
      );

      final outcome = await queue.run();

      expect(outcome.status, ApplyQueueStatus.completed);
      expect(outcome.isComplete, isTrue);
      expect(outcome.total, 0);
      expect(applyCalls, 0);
      expect(delayCalls, 0);
    });

    test('pause waits for the in-flight account and resume continues remaining', () async {
      final firstGate = Completer<ApplyResult>();
      final applied = <String>[];
      final delayed = <Duration>[];

      final queue = ApplyQueue(
        accounts: [_account('a1'), _account('a2'), _account('a3')],
        kittaFor: (_) => 10,
        apply: (account, _) {
          applied.add(account.id);
          if (account.id == 'a1') return firstGate.future;
          return Future.value(_ok(account.id));
        },
        delay: (duration) async {
          delayed.add(duration);
        },
        random: Random(1),
      );

      final runFuture = queue.run();
      queue.pause();
      firstGate.complete(_ok('a1'));

      final pausedOutcome = await runFuture;
      expect(pausedOutcome.status, ApplyQueueStatus.paused);
      expect(pausedOutcome.isPaused, isTrue);
      expect(pausedOutcome.isComplete, isFalse);
      expect(applied, ['a1']);
      expect(pausedOutcome.completedAccountIds, ['a1']);
      expect(pausedOutcome.pendingAccountIds, ['a2', 'a3']);
      expect(pausedOutcome.results.keys, ['a1']);
      expect(delayed, isEmpty, reason: 'no delay once a pause is pending');
      expect(queue.status, ApplyQueueStatus.paused);

      final resumedOutcome = await queue.run();
      expect(resumedOutcome.status, ApplyQueueStatus.completed);
      expect(applied, ['a1', 'a2', 'a3']);
      expect(resumedOutcome.completedAccountIds, ['a1', 'a2', 'a3']);
      expect(resumedOutcome.pendingAccountIds, isEmpty);
      expect(
        delayed.length,
        1,
        reason: 'only the gap between a2 and a3 should be delayed on resume',
      );
    });

    test('cancel stops after the in-flight account and keeps completed results', () async {
      final firstGate = Completer<ApplyResult>();
      final applied = <String>[];
      final delayed = <Duration>[];

      final queue = ApplyQueue(
        accounts: [_account('a1'), _account('a2'), _account('a3')],
        kittaFor: (_) => 10,
        apply: (account, _) {
          applied.add(account.id);
          if (account.id == 'a1') return firstGate.future;
          return Future.value(_ok(account.id));
        },
        delay: (duration) async {
          delayed.add(duration);
        },
        random: Random(2),
      );

      final runFuture = queue.run();
      queue.cancel();
      firstGate.complete(_ok('a1'));

      final outcome = await runFuture;
      expect(outcome.status, ApplyQueueStatus.cancelled);
      expect(outcome.isCancelled, isTrue);
      expect(outcome.isComplete, isFalse);
      expect(applied, ['a1']);
      expect(outcome.completedAccountIds, ['a1']);
      expect(outcome.pendingAccountIds, ['a2', 'a3']);
      expect(outcome.results['a1']!.success, isTrue);
      expect(delayed, isEmpty);
      expect(queue.status, ApplyQueueStatus.cancelled);

      // A cancelled queue never applies the remaining accounts.
      final again = await queue.run();
      expect(again.status, ApplyQueueStatus.cancelled);
      expect(applied, ['a1']);
    });

    test('cancel while paused marks the queue cancelled', () async {
      final firstGate = Completer<ApplyResult>();
      final applied = <String>[];
      final queue = ApplyQueue(
        accounts: [_account('a1'), _account('a2')],
        kittaFor: (_) => 10,
        apply: (account, _) {
          applied.add(account.id);
          if (account.id == 'a1') return firstGate.future;
          return Future.value(_ok(account.id));
        },
        delay: (_) async {},
      );

      final runFuture = queue.run();
      queue.pause();
      firstGate.complete(_ok('a1'));
      final pausedOutcome = await runFuture;
      expect(pausedOutcome.status, ApplyQueueStatus.paused);

      queue.cancel();
      expect(queue.status, ApplyQueueStatus.cancelled);
      final afterCancel = await queue.run();
      expect(afterCancel.status, ApplyQueueStatus.cancelled);
      expect(applied, ['a1']);
      expect(afterCancel.pendingAccountIds, ['a2']);
    });

    test('apply exceptions become failed results and the queue continues', () async {
      final applied = <String>[];
      final queue = ApplyQueue(
        accounts: [_account('a1'), _account('a2'), _account('a3')],
        kittaFor: (_) => 10,
        apply: (account, _) async {
          applied.add(account.id);
          if (account.id == 'a2') {
            throw StateError('network down');
          }
          if (account.id == 'a3') {
            return const ApplyResult(
              accountId: '',
              success: false,
              message: 'Already applied',
            );
          }
          return _ok(account.id);
        },
        delay: (_) async {},
      );

      final outcome = await queue.run();

      expect(outcome.status, ApplyQueueStatus.completed);
      expect(applied, ['a1', 'a2', 'a3']);
      expect(outcome.successCount, 1);
      expect(outcome.failedCount, 2);
      expect(outcome.results['a1']!.success, isTrue);
      expect(outcome.results['a2']!.success, isFalse);
      expect(outcome.results['a2']!.accountId, 'a2');
      expect(outcome.results['a2']!.message, contains('network down'));
      expect(outcome.results['a3']!.success, isFalse);
      expect(outcome.results['a3']!.accountId, 'a3');
      expect(outcome.results['a3']!.message, 'Already applied');
    });

    test('rejects overlapping run calls', () async {
      final gate = Completer<ApplyResult>();
      final queue = ApplyQueue(
        accounts: [_account('a1')],
        kittaFor: (_) => 10,
        apply: (_, _) => gate.future,
        delay: (_) async {},
      );

      final firstRun = queue.run();
      await expectLater(queue.run(), throwsStateError);
      gate.complete(_ok('a1'));
      final outcome = await firstRun;
      expect(outcome.status, ApplyQueueStatus.completed);
    });

    test('checkpoints after each account and on terminal status', () async {
      final snapshots = <ApplyQueueSnapshot>[];
      final queue = ApplyQueue(
        accounts: [_account('a1'), _account('a2')],
        kittaFor: (_) => 10,
        apply: (account, _) async => _ok(account.id),
        delay: (_) async {},
        onCheckpoint: (snapshot) async {
          snapshots.add(snapshot);
        },
      );

      await queue.run();

      expect(snapshots.length, 3);
      expect(snapshots[0].status, ApplyQueueStatus.running);
      expect(snapshots[0].results.keys, ['a1']);
      expect(snapshots[0].pendingAccountIds, ['a2']);
      expect(snapshots[1].status, ApplyQueueStatus.running);
      expect(snapshots[1].results.keys, ['a1', 'a2']);
      expect(snapshots[1].pendingAccountIds, isEmpty);
      expect(snapshots[2].status, ApplyQueueStatus.completed);
      expect(snapshots[2].isComplete, isTrue);
    });

    test('pause or cancel during the final account still completes the run', () async {
      for (final requestCancel in [false, true]) {
        final gate = Completer<ApplyResult>();
        final delayed = <Duration>[];
        final queue = ApplyQueue(
          accounts: [_account('only')],
          kittaFor: (_) => 10,
          apply: (_, _) => gate.future,
          delay: (duration) async {
            delayed.add(duration);
          },
        );

        final runFuture = queue.run();
        if (requestCancel) {
          queue.cancel();
        } else {
          queue.pause();
        }
        gate.complete(_ok('only'));
        final outcome = await runFuture;

        expect(
          outcome.status,
          ApplyQueueStatus.completed,
          reason: requestCancel ? 'cancel' : 'pause',
        );
        expect(outcome.isComplete, isTrue);
        expect(outcome.pendingAccountIds, isEmpty);
        expect(outcome.results['only']!.success, isTrue);
        expect(delayed, isEmpty);
      }
    });

    test('reports status transitions and account start callbacks', () async {
      final statuses = <ApplyQueueStatus>[];
      final started = <String>[];
      final reported = <String>[];
      final queue = ApplyQueue(
        accounts: [_account('a1'), _account('a2')],
        kittaFor: (_) => 10,
        apply: (account, _) async => _ok(account.id),
        delay: (_) async {},
        onAccountStart: (account) => started.add(account.id),
        onResult: (account, result) => reported.add('${account.id}:${result.success}'),
        onStatusChanged: statuses.add,
      );

      await queue.run();

      expect(statuses, [
        ApplyQueueStatus.running,
        ApplyQueueStatus.completed,
      ]);
      expect(started, ['a1', 'a2']);
      expect(reported, ['a1:true', 'a2:true']);
    });
  });
}

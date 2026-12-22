import 'dart:math';

import '../models/account.dart';
import '../models/ipo.dart';

/// Lifecycle of a sequential bulk-apply run.
enum ApplyQueueStatus { idle, running, paused, cancelled, completed }

/// Immutable view of an [ApplyQueue] at a point in time.
///
/// Used for persistence checkpoints and for the UI to render progress without
/// reaching into the queue's mutable internals.
class ApplyQueueSnapshot {
  const ApplyQueueSnapshot({
    required this.status,
    required this.results,
    required this.pendingAccountIds,
    required this.completedAccountIds,
    required this.total,
  });

  final ApplyQueueStatus status;
  final Map<String, ApplyResult> results;
  final List<String> pendingAccountIds;
  final List<String> completedAccountIds;
  final int total;

  bool get isComplete => status == ApplyQueueStatus.completed;
  bool get isPaused => status == ApplyQueueStatus.paused;
  bool get isCancelled => status == ApplyQueueStatus.cancelled;

  int get successCount => results.values.where((r) => r.success).length;
  int get failedCount => results.values.where((r) => !r.success).length;
}

/// Final result of a [ApplyQueue.run] invocation.
class ApplyQueueOutcome extends ApplyQueueSnapshot {
  const ApplyQueueOutcome({
    required super.status,
    required super.results,
    required super.pendingAccountIds,
    required super.completedAccountIds,
    required super.total,
  });
}

/// Applies accounts one at a time with a jittered pacing delay between them.
///
/// The queue is deliberately free of Flutter and network dependencies so it can
/// be unit tested with fake apply/delay callbacks:
///
/// * exactly one account is submitted at a time, in the supplied order;
/// * a jittered [minDelay]–[maxDelay] pause happens *between* accounts and never
///   after the final account;
/// * [pause] lets the in-flight account finish, then stops before submitting
///   the remaining accounts; [run] again resumes from that point;
/// * [cancel] stops at the next safe boundary and keeps completed results;
/// * an exception thrown by [apply] is recorded as a failed [ApplyResult] and
///   the queue continues with the remaining accounts.
class ApplyQueue {
  static const Duration defaultMinDelay = Duration(milliseconds: 2500);
  static const Duration defaultMaxDelay = Duration(milliseconds: 3500);

  final List<Account> _accounts;
  final int Function(Account account) _kittaFor;
  final Future<ApplyResult> Function(Account account, int kitta) _apply;
  final Future<void> Function(Duration duration) _delay;
  final Random _random;

  /// Lower bound of the jittered inter-account delay.
  final Duration minDelay;

  /// Upper bound of the jittered inter-account delay.
  final Duration maxDelay;

  /// Called after every completed account (success or failure).
  final void Function(Account account, ApplyResult result)? onResult;

  /// Called immediately before an account is submitted.
  final void Function(Account account)? onAccountStart;

  /// Called whenever the queue transitions between statuses.
  final void Function(ApplyQueueStatus status)? onStatusChanged;

  /// Called after each account and on pause/cancel/completion so the caller can
  /// persist a resumable checkpoint.
  final Future<void> Function(ApplyQueueSnapshot snapshot)? onCheckpoint;

  final Map<String, ApplyResult> _results = {};
  int _nextIndex = 0;
  ApplyQueueStatus _status = ApplyQueueStatus.idle;
  bool _running = false;
  bool _pauseRequested = false;
  bool _cancelRequested = false;

  ApplyQueue({
    required List<Account> accounts,
    required int Function(Account account) kittaFor,
    required Future<ApplyResult> Function(Account account, int kitta) apply,
    Future<void> Function(Duration duration)? delay,
    Random? random,
    this.minDelay = defaultMinDelay,
    this.maxDelay = defaultMaxDelay,
    this.onResult,
    this.onAccountStart,
    this.onStatusChanged,
    this.onCheckpoint,
  }) : _accounts = List<Account>.of(accounts),
       // ignore: prefer_initializing_formals
       _kittaFor = kittaFor,
       // ignore: prefer_initializing_formals
       _apply = apply,
       _delay = delay ?? _defaultDelay,
       _random = random ?? Random();

  static Future<void> _defaultDelay(Duration duration) =>
      Future<void>.delayed(duration);

  ApplyQueueStatus get status => _status;
  bool get isRunning => _running;
  int get total => _accounts.length;
  int get completedCount => _nextIndex;

  List<String> get completedAccountIds =>
      List<String>.unmodifiable(_accounts.take(_nextIndex).map((a) => a.id));

  List<String> get pendingAccountIds =>
      List<String>.unmodifiable(_accounts.skip(_nextIndex).map((a) => a.id));

  Map<String, ApplyResult> get results => Map<String, ApplyResult>.unmodifiable(
    _results,
  );

  ApplyQueueSnapshot get snapshot => ApplyQueueSnapshot(
    status: _status,
    results: results,
    pendingAccountIds: pendingAccountIds,
    completedAccountIds: completedAccountIds,
    total: total,
  );

  /// Requests a pause. The account currently being submitted is allowed to
  /// finish; remaining accounts stay pending until [run] is called again.
  void pause() {
    if (!_running) return;
    _pauseRequested = true;
  }

  /// Requests cancellation. Completed results are retained; remaining accounts
  /// are not submitted.
  void cancel() {
    _cancelRequested = true;
    if (!_running && _status != ApplyQueueStatus.cancelled) {
      _setStatus(ApplyQueueStatus.cancelled);
    }
  }

  /// Runs (or resumes) the queue until it completes, pauses, or is cancelled.
  ///
  /// Throws a [StateError] if a previous invocation is still in flight.
  Future<ApplyQueueOutcome> run() async {
    if (_running) {
      throw StateError('Apply queue is already running.');
    }
    if (_status == ApplyQueueStatus.cancelled) {
      return _outcome();
    }
    if (_accounts.isEmpty) {
      _setStatus(ApplyQueueStatus.completed);
      return _outcome();
    }
    if (_status == ApplyQueueStatus.completed) {
      return _outcome();
    }

    _running = true;
    _pauseRequested = false;
    _cancelRequested = false;
    _setStatus(ApplyQueueStatus.running);

    try {
      while (_nextIndex < _accounts.length) {
        if (_cancelRequested) {
          _setStatus(ApplyQueueStatus.cancelled);
          break;
        }
        if (_pauseRequested) {
          _setStatus(ApplyQueueStatus.paused);
          break;
        }

        final account = _accounts[_nextIndex];
        onAccountStart?.call(account);

        ApplyResult result;
        try {
          result = await _apply(account, _kittaFor(account));
          if (result.accountId.isEmpty) {
            result = ApplyResult(
              accountId: account.id,
              success: result.success,
              message: result.message,
              errorCode: result.errorCode,
            );
          }
        } catch (error) {
          result = ApplyResult(
            accountId: account.id,
            success: false,
            message: 'Apply failed: $error',
          );
        }

        _results[account.id] = result;
        _nextIndex++;
        onResult?.call(account, result);
        await _checkpoint();

        if (_nextIndex >= _accounts.length) {
          // All accounts finished: no delay, and the run is complete even if a
          // pause/cancel was requested while the final account was in flight.
          break;
        }
        if (_cancelRequested) {
          _setStatus(ApplyQueueStatus.cancelled);
          break;
        }
        if (_pauseRequested) {
          _setStatus(ApplyQueueStatus.paused);
          break;
        }

        try {
          await _delay(_nextDelay());
        } catch (_) {
          // A failing delay callback must never abort the run.
        }
      }

      if (_status == ApplyQueueStatus.running) {
        _setStatus(
          _nextIndex >= _accounts.length
              ? ApplyQueueStatus.completed
              : ApplyQueueStatus.paused,
        );
      }

      // Final checkpoint captures the terminal status
      // (completed/paused/cancelled) while `_running` still blocks re-entry.
      await _checkpoint();
    } finally {
      _running = false;
    }

    return _outcome();
  }

  Duration _nextDelay() {
    final minMs = minDelay.inMilliseconds;
    final maxMs = maxDelay.inMilliseconds;
    final lower = minMs <= maxMs ? minMs : maxMs;
    final upper = minMs <= maxMs ? maxMs : minMs;
    if (upper <= lower) return Duration(milliseconds: lower);
    return Duration(milliseconds: lower + _random.nextInt(upper - lower + 1));
  }

  Future<void> _checkpoint() async {
    final callback = onCheckpoint;
    if (callback == null) return;
    try {
      await callback(snapshot);
    } catch (_) {
      // Persistence failures must not abort an in-flight run.
    }
  }

  void _setStatus(ApplyQueueStatus status) {
    if (_status == status) return;
    _status = status;
    onStatusChanged?.call(status);
  }

  ApplyQueueOutcome _outcome() => ApplyQueueOutcome(
    status: _status,
    results: results,
    pendingAccountIds: pendingAccountIds,
    completedAccountIds: completedAccountIds,
    total: total,
  );
}

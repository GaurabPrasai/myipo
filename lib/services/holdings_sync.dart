import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/account.dart';
import 'ipo_api_service.dart';
import 'storage_service.dart';

/// Syncs MeroShare holdings one account at a time and tracks progress.
class HoldingsSync extends ChangeNotifier {
  final StorageService storage;
  final IpoApiService api;

  /// Pause between accounts, to go easy on MeroShare.
  final Duration pacing;

  HoldingsSync({
    required this.storage,
    IpoApiService? api,
    this.pacing = const Duration(seconds: 1),
  }) : api = api ?? IpoApiService.instance;

  bool _running = false;
  bool _disposed = false;
  String? _currentAccountId;
  final Map<String, String> _errors = {};

  /// Login details MeroShare refused, by account. They are not tried again
  /// until they change, because repeated failures can lock the account.
  final Map<String, String> _rejectedLogins = {};

  bool get running => _running;
  String? get currentAccountId => _currentAccountId;

  /// Why the last sync failed for an account, if it did.
  String? errorFor(String accountId) => _errors[accountId];

  static bool canSync(Account a) =>
      a.isActive && a.isVerified && a.hasCredentials;

  /// Syncs every ready account, or just [accountId].
  Future<void> run({String? accountId}) async {
    if (_running) return;
    _running = true;
    _errors.removeWhere((id, _) => accountId == null || id == accountId);
    final epoch = storage.dataResetEpoch;
    try {
      final accounts = storage
          .getAccounts()
          .where((a) => canSync(a) && (accountId == null || a.id == accountId))
          .toList();
      for (var i = 0; i < accounts.length; i++) {
        if (i > 0) await Future<void>.delayed(pacing);
        if (_disposed || storage.dataResetEpoch != epoch) return;
        final account = storage.getAccount(accounts[i].id);
        if (account == null) continue;
        if (_rejectedLogins[account.id] == account.authStateKey) {
          _errors[account.id] =
              'MeroShare refused this login, so it was not tried again. '
              'Check the password in Accounts first.';
          continue;
        }
        _currentAccountId = account.id;
        _notify();
        try {
          final synced = await api.fetchHoldings(account: account);
          if (storage.dataResetEpoch != epoch) return;
          await storage.saveHoldings(synced);
        } catch (e) {
          if (e is LoginRejectedException) {
            _rejectedLogins[account.id] = account.authStateKey;
          }
          _errors[account.id] = _describe(e);
        }
      }
    } finally {
      _running = false;
      _currentAccountId = null;
      _notify();
    }
  }

  static String _describe(Object e) => switch (e) {
    IpoApiException() ||
    WafChallengeException() ||
    SecureStorageException() => e.toString(),
    TimeoutException() => 'MeroShare took too long to answer. Try again.',
    _ => 'Could not reach MeroShare. Check your connection and try again.',
  };

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

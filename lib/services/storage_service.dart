import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';
import '../models/account.dart';
import '../models/apply_journal.dart';
import '../models/calendar_event.dart';
import '../models/guest_boid.dart';
import '../models/holding.dart';
import '../models/ipo.dart';
import '../models/portfolio.dart';
import 'backup_service.dart';

/// Raised when encrypted credential storage fails to persist secrets.
class SecureStorageException implements Exception {
  final String message;
  const SecureStorageException([
    this.message =
        'Could not save account credentials securely on this device. Please try again.',
  ]);

  @override
  String toString() => message;
}

/// How the contents of a backup compare with what is already on this device.
class RestoreSummary {
  final int newAccounts;
  final int existingAccounts;
  final int newGuestBoids;
  final int existingGuestBoids;
  final int newTrades;
  final int existingTrades;

  /// Typed-in average costs that this device does not have yet.
  final int newShareCosts;

  const RestoreSummary({
    required this.newAccounts,
    required this.existingAccounts,
    required this.newGuestBoids,
    required this.existingGuestBoids,
    required this.newTrades,
    required this.existingTrades,
    required this.newShareCosts,
  });

  int get existing => existingAccounts + existingGuestBoids + existingTrades;
}

class _RestorePlan {
  final List<Account> accounts;
  final List<Account> changedAccounts;
  final List<GuestBoid> guestBoids;
  final List<AllotedTrade> trades;
  final Map<String, AccountHoldings> holdings;
  final RestoreSummary summary;

  const _RestorePlan({
    required this.accounts,
    required this.changedAccounts,
    required this.guestBoids,
    required this.trades,
    required this.holdings,
    required this.summary,
  });
}

class StorageService extends ChangeNotifier {
  // Keys
  static const _accountsKey = 'nepse_accounts';
  static const _notifEnabledKey = 'notif_enabled';
  static const _cachedOpenIposKey = 'cached_open_ipos';
  static const _cachedUpcomingIposKey = 'cached_upcoming_ipos';
  static const _cachedResultIposKey = 'cached_result_ipos';
  static const _cachedCalendarKey = 'cached_calendar_events';
  static const _cachedCapitalsKey = 'cached_capitals';
  static const _lastFetchKey = 'last_fetch_ts';
  static const _darkModeKey = 'dark_mode';
  static const _darkModePreferenceSetKey = 'dark_mode_preference_set';
  static const _biometricKey = 'biometric_enabled';
  static const _tradesKey = 'portfolio_trades';
  static const _paymentMethodKey = 'preferred_payment';

  static const _secretKeyPrefix = 'myipo_account_secret_';
  static const _guestBoidsKey = 'myipo_guest_boids_v1';
  static const _applyJournalKey = 'myipo_apply_journal';
  static const _holdingsKey = 'myipo_holdings_v1';

  static StorageService? _instance;
  late SharedPreferences _prefs;
  late FlutterSecureStorage _secure;
  List<Account> _accounts = [];
  List<GuestBoid> _guestBoids = [];
  Map<String, AccountHoldings> _holdings = {};
  int _accountsRevision = 0;
  int _guestBoidsRevision = 0;
  int _tradesRevision = 0;
  int _dataResetEpoch = 0;

  int get accountsRevision => _accountsRevision;
  int get guestBoidsRevision => _guestBoidsRevision;
  int get tradesRevision => _tradesRevision;
  int get dataResetEpoch => _dataResetEpoch;

  StorageService._();

  static Future<StorageService> getInstance() async {
    if (_instance == null) {
      _instance = StorageService._();
      _instance!._prefs = await SharedPreferences.getInstance();
      _instance!._secure = const FlutterSecureStorage();
      await _instance!._loadAccounts();
      await _instance!._loadGuestBoids();
      await _instance!._loadHoldings();
    }
    return _instance!;
  }

  /// Creates an isolated instance for unit tests without touching [getInstance].
  @visibleForTesting
  static Future<StorageService> createForTesting({
    required SharedPreferences prefs,
    required FlutterSecureStorage secure,
  }) async {
    final service = StorageService._();
    service._prefs = prefs;
    service._secure = secure;
    await service._loadAccounts();
    await service._loadGuestBoids();
    await service._loadHoldings();
    return service;
  }

  static String _secretKey(String accountId) => '$_secretKeyPrefix$accountId';

  // ── Account persistence ───────────────────────────────────────────────────

  /// Loads accounts from SharedPreferences, merging secrets from secure
  /// storage. Migrates any legacy plaintext rows (including the old
  /// `merosharePIN` / `meorshareUsername` schema) into encrypted storage.
  Future<void> _loadAccounts() async {
    final raw = _prefs.getStringList(_accountsKey) ?? [];
    final loaded = <Account>[];
    var needsRewrite = false;
    var migrationFailed = false;

    for (final entry in raw) {
      try {
        final decoded = jsonDecode(entry);
        if (decoded is! Map<String, dynamic>) {
          needsRewrite = true;
          continue;
        }
        final id = (decoded['id'] ?? '').toString();
        if (id.isEmpty) {
          needsRewrite = true;
          continue;
        }

        Map<String, dynamic> secrets = {};
        String? secureRaw;
        try {
          secureRaw = await _secure.read(key: _secretKey(id));
          if (secureRaw != null && secureRaw.isNotEmpty) {
            final decodedSecret = jsonDecode(secureRaw);
            if (decodedSecret is Map<String, dynamic>) {
              secrets = decodedSecret;
            }
          }
        } catch (_) {
          // Secure storage unavailable — continue with metadata only.
        }

        final account = Account.fromJson(decoded, secure: secrets);
        loaded.add(account);

        final hasPlaintextSecrets = decoded.containsKey('pin') ||
            decoded.containsKey('crn') ||
            decoded.containsKey('password') ||
            decoded.containsKey('merosharePIN') ||
            decoded.containsKey('meroSharePIN') ||
            decoded.containsKey('meorshareUsername') ||
            decoded.containsKey('meroshareUsername');

        final hasAnySecret = account.password.isNotEmpty ||
            account.crn.isNotEmpty ||
            account.pin.isNotEmpty;

        if (hasPlaintextSecrets || (secureRaw == null && hasAnySecret)) {
          final stored = await _writeSecret(account);
          if (stored) {
            needsRewrite = true;
          } else {
            // Never strip plaintext secrets unless the encrypted copy saved.
            migrationFailed = true;
          }
        }
      } catch (_) {
        needsRewrite = true;
      }
    }

    _accounts = loaded;
    if (needsRewrite && !migrationFailed) {
      await _persistAccounts();
    }
  }

  Future<bool> _writeSecret(Account account) async {
    try {
      await _secure.write(
        key: _secretKey(account.id),
        value: jsonEncode(account.toSecureJson()),
      );
      return true;
    } catch (_) {
      // Secure storage unavailable — caller must avoid stripping secrets.
      return false;
    }
  }

  Future<void> _deleteSecret(String accountId) async {
    try {
      await _secure.delete(key: _secretKey(accountId));
    } catch (_) {}
  }

  /// Writes only non-secret metadata to SharedPreferences.
  Future<void> _persistAccounts() async {
    await _prefs.setStringList(
      _accountsKey,
      _accounts.map((a) => jsonEncode(a.toMetadataJson())).toList(),
    );
  }

  List<Account> getAccounts() => List<Account>.unmodifiable(_accounts);

  Account? getAccount(String id) {
    for (final a in _accounts) {
      if (a.id == id) return a;
    }
    return null;
  }

  Future<void> saveAccount(Account a) async {
    final stored = await _writeSecret(a);
    if (!stored) {
      throw const SecureStorageException();
    }
    final idx = _accounts.indexWhere((x) => x.id == a.id);
    if (idx >= 0) {
      _accounts[idx] = a;
    } else {
      _accounts.add(a);
    }
    await _persistAccounts();
    _accountsRevision++;
    notifyListeners();
  }

  Future<void> deleteAccount(String id) async {
    _accounts.removeWhere((a) => a.id == id);
    await _deleteSecret(id);
    await _persistAccounts();
    if (_holdings.containsKey(id)) {
      final next = Map.of(_holdings)..remove(id);
      _holdings = next;
      try {
        await _writeHoldings(next);
      } catch (_) {
        // Orphaned rows are dropped the next time holdings load.
      }
    }
    _accountsRevision++;
    notifyListeners();
  }

  Future<void> reorderAccounts(List<Account> ordered) async {
    _accounts = List<Account>.of(ordered);
    await _persistAccounts();
    _accountsRevision++;
    notifyListeners();
  }

  // ── Guest BOIDs (encrypted local storage only) ────────────────────────────

  Future<void> _loadGuestBoids() async {
    try {
      final raw = await _secure.read(key: _guestBoidsKey);
      if (raw == null || raw.isEmpty) {
        _guestBoids = [];
        return;
      }
      final decoded = jsonDecode(raw);
      if (decoded is! List) {
        _guestBoids = [];
        return;
      }
      _guestBoids = decoded
          .whereType<Map>()
          .map((e) => GuestBoid.fromJson(Map<String, dynamic>.from(e)))
          .where((g) => g.id.isNotEmpty && g.boid.isNotEmpty)
          .toList();
    } catch (_) {
      _guestBoids = [];
    }
  }

  List<GuestBoid> getGuestBoids() => List<GuestBoid>.unmodifiable(_guestBoids);

  Future<void> saveGuestBoid(GuestBoid item) async {
    final next = List<GuestBoid>.of(_guestBoids);
    final idx = next.indexWhere((g) => g.id == item.id || g.boid == item.boid);
    if (idx >= 0) {
      next[idx] = item;
    } else {
      next.add(item);
    }
    try {
      await _secure.write(
        key: _guestBoidsKey,
        value: jsonEncode(next.map((g) => g.toJson()).toList()),
      );
    } catch (_) {
      throw const SecureStorageException(
        'Could not save BOID securely on this device. Please try again.',
      );
    }
    _guestBoids = next;
    _guestBoidsRevision++;
    notifyListeners();
  }

  Future<void> deleteGuestBoid(String id) async {
    final next = _guestBoids.where((g) => g.id != id).toList();
    try {
      if (next.isEmpty) {
        await _secure.delete(key: _guestBoidsKey);
      } else {
        await _secure.write(
          key: _guestBoidsKey,
          value: jsonEncode(next.map((g) => g.toJson()).toList()),
        );
      }
    } catch (_) {
      throw const SecureStorageException(
        'Could not update saved BOIDs securely on this device. Please try again.',
      );
    }
    _guestBoids = next;
    _guestBoidsRevision++;
    notifyListeners();
  }

  // ── Settings ───────────────────────────────────────────────────────────────
  ThemeMode get themeMode {
    if (_prefs.getBool(_darkModePreferenceSetKey) != true) {
      return ThemeMode.system;
    }
    return (_prefs.getBool(_darkModeKey) ?? false)
        ? ThemeMode.dark
        : ThemeMode.light;
  }

  Future<void> setThemeMode(ThemeMode mode) async {
    if (mode == ThemeMode.system) {
      await _prefs.remove(_darkModeKey);
      await _prefs.remove(_darkModePreferenceSetKey);
    } else {
      await _prefs.setBool(_darkModeKey, mode == ThemeMode.dark);
      await _prefs.setBool(_darkModePreferenceSetKey, true);
    }
    notifyListeners();
  }

  bool get biometricEnabled => _prefs.getBool(_biometricKey) ?? false;
  Future<void> setBiometric(bool v) async {
    await _prefs.setBool(_biometricKey, v);
    notifyListeners();
  }

  bool get notificationsEnabled => _prefs.getBool(_notifEnabledKey) ?? false;
  Future<void> setNotificationsEnabled(bool v) async {
    await _prefs.setBool(_notifEnabledKey, v);
    notifyListeners();
  }

  String get preferredPayment => _prefs.getString(_paymentMethodKey) ?? '';
  Future<void> setPreferredPayment(String v) async {
    await _prefs.setString(_paymentMethodKey, v);
    notifyListeners();
  }

  // ── IPO Cache ──────────────────────────────────────────────────────────────

  /// Cached open issues, pruned to only those still open as of now.
  ///
  /// Stale entries (e.g. an old cached IPO left over from an earlier build)
  /// are removed from disk immediately so they can never resurface later.
  List<Ipo>? getCachedOpenIpos() {
    final raw = _readIpoList(_cachedOpenIposKey);
    if (raw == null) return null;
    final valid = Ipo.filterOpenAt(raw, DateTime.now());
    if (valid.length != raw.length) {
      unawaited(_writeIpoList(_cachedOpenIposKey, valid));
    }
    return valid;
  }

  Future<void> cacheOpenIpos(List<Ipo> ipos) async {
    final openOnly = Ipo.filterOpenAt(ipos, DateTime.now());
    await _writeIpoList(_cachedOpenIposKey, openOnly);
    await _prefs.setInt(_lastFetchKey, DateTime.now().millisecondsSinceEpoch);
  }

  List<Ipo>? getCachedUpcomingIpos() {
    final raw = _readIpoList(_cachedUpcomingIposKey);
    if (raw == null) return null;
    return Ipo.filterUpcomingAt(raw, DateTime.now());
  }

  Future<void> cacheUpcomingIpos(List<Ipo> ipos) async {
    final upcoming = Ipo.filterUpcomingAt(ipos, DateTime.now());
    await _writeIpoList(_cachedUpcomingIposKey, upcoming);
  }

  List<Ipo>? getCachedResultIpos() => _readIpoList(_cachedResultIposKey);
  Future<void> cacheResultIpos(List<Ipo> ipos) =>
      _writeIpoList(_cachedResultIposKey, ipos);

  List<CalendarEvent>? getCachedCalendarEvents() {
    final raw = _prefs.getStringList(_cachedCalendarKey);
    if (raw == null) return null;
    try {
      return raw
          .map(
            (s) => CalendarEvent.fromJson(
              Map<String, dynamic>.from(jsonDecode(s) as Map),
            ),
          )
          .toList();
    } catch (_) {
      return null;
    }
  }

  Future<void> cacheCalendarEvents(List<CalendarEvent> events) async {
    await _prefs.setStringList(
      _cachedCalendarKey,
      events.map((e) => jsonEncode(e.toJson())).toList(),
    );
  }

  List<Ipo>? _readIpoList(String key) {
    final raw = _prefs.getStringList(key);
    if (raw == null) return null;
    try {
      return raw.map((s) => Ipo.fromJson(jsonDecode(s))).toList();
    } catch (_) {
      return null;
    }
  }

  Future<void> _writeIpoList(String key, List<Ipo> ipos) =>
      _prefs.setStringList(key, ipos.map((i) => jsonEncode(i.toJson())).toList());

  bool get cacheIsStale {
    final ts = _prefs.getInt(_lastFetchKey);
    if (ts == null) return true;
    return DateTime.now()
            .difference(DateTime.fromMillisecondsSinceEpoch(ts))
            .inMinutes >
        10;
  }

  // ── Capital (DP) cache ────────────────────────────────────────────────────
  List<Map<String, dynamic>>? getCachedCapitals() {
    final raw = _prefs.getString(_cachedCapitalsKey);
    if (raw == null || raw.isEmpty) return null;
    try {
      final list = jsonDecode(raw);
      if (list is! List) return null;
      return list
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
    } catch (_) {
      return null;
    }
  }

  Future<void> cacheCapitals(List<Map<String, dynamic>> capitals) async {
    await _prefs.setString(_cachedCapitalsKey, jsonEncode(capitals));
  }

  // ── Portfolio trades ───────────────────────────────────────────────────────
  List<AllotedTrade> getTrades() {
    final raw = _prefs.getStringList(_tradesKey) ?? [];
    try {
      return raw.map((s) => AllotedTrade.fromJson(jsonDecode(s))).toList();
    } catch (_) {
      return [];
    }
  }

  Future<void> saveTrade(AllotedTrade t) async {
    final list = getTrades();
    final idx = list.indexWhere((x) => x.id == t.id);
    if (idx >= 0) {
      list[idx] = t;
    } else {
      list.insert(0, t);
    }
    await _prefs.setStringList(
      _tradesKey,
      list.map((x) => jsonEncode(x.toJson())).toList(),
    );
    _tradesRevision++;
    notifyListeners();
  }

  Future<void> deleteTrade(String id) async {
    final list = getTrades()..removeWhere((t) => t.id == id);
    await _prefs.setStringList(
      _tradesKey,
      list.map((x) => jsonEncode(x.toJson())).toList(),
    );
    _tradesRevision++;
    notifyListeners();
  }

  // ── MeroShare holdings (encrypted local storage only) ──────────────────────

  Future<void> _loadHoldings() async {
    try {
      final raw = await _secure.read(key: _holdingsKey);
      if (raw == null || raw.isEmpty) return;
      final rows = (jsonDecode(raw) as List).map(
        (e) => AccountHoldings.fromJson(Map<String, dynamic>.from(e as Map)),
      );
      _holdings = {
        for (final row in rows)
          if (getAccount(row.accountId) != null) row.accountId: row,
      };
    } catch (_) {
      _holdings = {};
    }
  }

  Future<void> _writeHoldings(Map<String, AccountHoldings> next) =>
      _secure.write(
        key: _holdingsKey,
        value: jsonEncode(next.values.map((h) => h.toJson()).toList()),
      );

  AccountHoldings? getHoldings(String accountId) => _holdings[accountId];

  /// Saves a sync, keeping costs the user typed in. Does nothing if the
  /// account was deleted while the sync was running.
  Future<void> saveHoldings(AccountHoldings synced) =>
      _putHoldings(synced.carryCostsFrom(_holdings[synced.accountId]));

  /// Sets the user's own average cost for a share, or clears it with null.
  Future<void> setManualWacc(
    String accountId,
    String symbol,
    double? wacc,
  ) async {
    final current = _holdings[accountId];
    if (current == null) return;
    await _putHoldings(
      current.withHoldings([
        for (final h in current.holdings)
          h.symbol == symbol ? h.withManualWacc(wacc) : h,
      ]),
    );
  }

  Future<void> _putHoldings(AccountHoldings row) async {
    if (getAccount(row.accountId) == null) return;
    final next = {..._holdings, row.accountId: row};
    try {
      await _writeHoldings(next);
    } catch (_) {
      throw const SecureStorageException(
        'Could not save holdings securely on this device. Please try again.',
      );
    }
    _holdings = next;
    notifyListeners();
  }

  // ── Apply journal (encrypted local checkpoint) ─────────────────────────────

  /// Loads the encrypted bulk-apply journal, or null if none/invalid.
  Future<ApplyJournal?> getApplyJournal() async {
    try {
      final raw = await _secure.read(key: _applyJournalKey);
      if (raw == null || raw.isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      return ApplyJournal.fromJson(Map<String, dynamic>.from(decoded));
    } catch (_) {
      return null;
    }
  }

  Future<bool> saveApplyJournal(ApplyJournal journal) async {
    try {
      await _secure.write(
        key: _applyJournalKey,
        value: jsonEncode(journal.toJson()),
      );
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> clearApplyJournal() async {
    try {
      await _secure.delete(key: _applyJournalKey);
    } catch (_) {}
  }

  // ── Backup, restore and import ─────────────────────────────────────────────

  BackupData exportBackupData() => BackupData(
    accounts: getAccounts(),
    guestBoids: getGuestBoids(),
    trades: getTrades(),
    holdings: _holdings.values.toList(),
  );

  /// The saved account that [candidate] stands for. Falls back to the DEMAT or
  /// login because re-adding an account by hand gives it a new id.
  Account? _matchingAccount(Account candidate) {
    for (final a in _accounts) {
      if (a.id == candidate.id) return a;
    }
    for (final a in _accounts) {
      final sameDemat = a.demat.isNotEmpty && a.demat == candidate.demat;
      final sameLogin =
          a.username.isNotEmpty &&
          a.dpClientId.isNotEmpty &&
          a.username == candidate.username &&
          a.dpClientId == candidate.dpClientId;
      if (sameDemat || sameLogin) return a;
    }
    return null;
  }

  static String _tradeKey(String accountId, String ipoId) =>
      '$accountId|$ipoId';

  /// Compares [data] with this device without changing anything.
  RestoreSummary previewRestore(BackupData data) => _planRestore(data).summary;

  _RestorePlan _planRestore(BackupData data, {bool overwrite = false}) {
    final accounts = List<Account>.of(_accounts);
    final changedAccounts = <Account>[];
    final localIds = <String, String>{};
    var newAccounts = 0;
    for (final incoming in data.accounts) {
      final existing = _matchingAccount(incoming);
      if (existing == null) {
        if (localIds.containsKey(incoming.id)) continue;
        localIds[incoming.id] = incoming.id;
        accounts.add(incoming);
        changedAccounts.add(incoming);
        newAccounts++;
        continue;
      }
      localIds[incoming.id] = existing.id;
      if (overwrite) {
        final merged = incoming.copyWith(id: existing.id);
        accounts[accounts.indexOf(existing)] = merged;
        changedAccounts.add(merged);
      }
    }

    final guestBoids = List<GuestBoid>.of(_guestBoids);
    var newGuestBoids = 0;
    for (final incoming in data.guestBoids) {
      final index = guestBoids.indexWhere((g) => g.boid == incoming.boid);
      if (index < 0) {
        final idTaken = guestBoids.any((g) => g.id == incoming.id);
        guestBoids.add(
          idTaken
              ? GuestBoid(
                  id: const Uuid().v4(),
                  label: incoming.label,
                  boid: incoming.boid,
                )
              : incoming,
        );
        newGuestBoids++;
      } else if (overwrite) {
        guestBoids[index] = GuestBoid(
          id: guestBoids[index].id,
          label: incoming.label,
          boid: incoming.boid,
        );
      }
    }

    final trades = getTrades();
    var newTrades = 0;
    for (final incoming in data.trades) {
      final accountId = localIds[incoming.accountId] ?? incoming.accountId;
      final trade = accountId == incoming.accountId
          ? incoming
          : AllotedTrade.fromJson({
              ...incoming.toJson(),
              'accountId': accountId,
            });
      final key = _tradeKey(trade.accountId, trade.ipoId);
      final index = trades.indexWhere(
        (t) => t.id == trade.id || _tradeKey(t.accountId, t.ipoId) == key,
      );
      if (index < 0) {
        trades.add(trade);
        newTrades++;
      } else if (overwrite) {
        trades[index] = trade;
      }
    }

    // MeroShare can sync shares again but not the costs typed in by the user,
    // so an account that already has shares here only takes those costs.
    final holdings = Map.of(_holdings);
    var newShareCosts = 0;
    for (final incoming in data.holdings) {
      final accountId = localIds[incoming.accountId];
      if (accountId == null) continue;
      final existing = holdings[accountId];
      if (existing == null) {
        holdings[accountId] = AccountHoldings(
          accountId: accountId,
          syncedAt: incoming.syncedAt,
          waccLoaded: incoming.waccLoaded,
          holdings: incoming.holdings,
        );
        newShareCosts += incoming.typedCostCount;
        continue;
      }
      final typed = {
        for (final h in incoming.holdings) h.symbol: ?h.manualWacc,
      };
      final merged = existing.withHoldings([
        for (final h in existing.holdings)
          h.withManualWacc(
            overwrite
                ? typed[h.symbol] ?? h.manualWacc
                : h.manualWacc ?? typed[h.symbol],
          ),
      ]);
      newShareCosts += merged.typedCostCount - existing.typedCostCount;
      holdings[accountId] = merged;
    }

    return _RestorePlan(
      accounts: accounts,
      changedAccounts: changedAccounts,
      guestBoids: guestBoids,
      trades: trades,
      holdings: holdings,
      summary: RestoreSummary(
        newAccounts: newAccounts,
        existingAccounts: data.accounts.length - newAccounts,
        newGuestBoids: newGuestBoids,
        existingGuestBoids: data.guestBoids.length - newGuestBoids,
        newTrades: newTrades,
        existingTrades: data.trades.length - newTrades,
        newShareCosts: newShareCosts,
      ),
    );
  }

  /// Merges a backup into this device. Nothing already saved is removed; items
  /// in both places keep the device's copy unless [overwrite] is true.
  ///
  /// Encrypted writes happen first and are undone if one fails, so a failed
  /// restore leaves the saved accounts as they were.
  Future<RestoreSummary> restoreBackup(
    BackupData data, {
    bool overwrite = false,
  }) async {
    final plan = _planRestore(data, overwrite: overwrite);
    final written = <Account>[];
    try {
      for (final account in plan.changedAccounts) {
        written.add(account);
        if (!await _writeSecret(account)) throw const SecureStorageException();
      }
      await _writeGuestBoids(plan.guestBoids);
      await _writeHoldings(plan.holdings);
    } catch (_) {
      try {
        await _writeGuestBoids(_guestBoids);
      } catch (_) {}
      for (final account in written) {
        final previous = getAccount(account.id);
        if (previous == null) {
          await _deleteSecret(account.id);
        } else {
          await _writeSecret(previous);
        }
      }
      throw const SecureStorageException(
        'Could not save the backup securely on this device. Nothing was restored.',
      );
    }

    _accounts = plan.accounts;
    _guestBoids = plan.guestBoids;
    _holdings = plan.holdings;
    await _persistAccounts();
    await _prefs.setStringList(
      _tradesKey,
      plan.trades.map((t) => jsonEncode(t.toJson())).toList(),
    );
    _accountsRevision++;
    _guestBoidsRevision++;
    _tradesRevision++;
    notifyListeners();
    return plan.summary;
  }

  /// Saves several BOIDs in one write, skipping any that are already saved.
  /// Returns how many were added.
  Future<int> addGuestBoids(Iterable<GuestBoid> items) async {
    final next = List<GuestBoid>.of(_guestBoids);
    final known = {for (final g in next) g.boid};
    for (final item in items) {
      if (known.add(item.boid)) next.add(item);
    }
    final added = next.length - _guestBoids.length;
    if (added == 0) return 0;
    await _writeGuestBoids(next);
    _guestBoids = next;
    _guestBoidsRevision++;
    notifyListeners();
    return added;
  }

  Future<void> _writeGuestBoids(List<GuestBoid> items) async {
    try {
      await _secure.write(
        key: _guestBoidsKey,
        value: jsonEncode(items.map((g) => g.toJson()).toList()),
      );
    } catch (_) {
      throw const SecureStorageException(
        'Could not save BOIDs securely on this device. Please try again.',
      );
    }
  }

  // ── Clear ──────────────────────────────────────────────────────────────────
  Future<void> clearAll() async {
    for (final a in _accounts) {
      await _deleteSecret(a.id);
    }
    try {
      await _secure.delete(key: _guestBoidsKey);
    } catch (_) {}
    try {
      await _secure.delete(key: _holdingsKey);
    } catch (_) {}
    await clearApplyJournal();
    _accounts = [];
    _holdings = {};
    _guestBoids = [];
    await _prefs.clear();
    _accountsRevision++;
    _guestBoidsRevision++;
    _tradesRevision++;
    _dataResetEpoch++;
    notifyListeners();
  }
}

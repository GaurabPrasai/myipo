import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/account.dart';
import '../models/ipo.dart';
import '../models/portfolio.dart';
import 'credential_store.dart';

class StorageService {
  // Keys
  static const _accountsKey        = 'nepse_accounts';
  static const _notifEnabledKey    = 'notif_enabled';
  static const _seenIpoIdsKey      = 'seen_ipo_ids';
  static const _cachedOpenIposKey  = 'cached_open_ipos';
  static const _cachedResultIposKey= 'cached_result_ipos';
  static const _lastFetchKey       = 'last_fetch_ts';
  static const _darkModeKey        = 'dark_mode';
  static const _darkModePreferenceSetKey = 'dark_mode_preference_set';
  static const _biometricKey       = 'biometric_enabled';
  static const _tradesKey          = 'portfolio_trades';
  static const _paymentMethodKey   = 'preferred_payment';

  static StorageService? _instance;
  late SharedPreferences _prefs;
  StorageService._();

  static Future<StorageService> getInstance() async {
    if (_instance == null) {
      _instance = StorageService._();
      _instance!._prefs = await SharedPreferences.getInstance();
    }
    return _instance!;
  }

  // ── Accounts ───────────────────────────────────────────────────────────────
  List<Account> getAccounts() {
    final raw = _prefs.getStringList(_accountsKey) ?? [];
    return raw.map((s) => Account.fromJson(jsonDecode(s))).toList();
  }
  Future<void> saveAccount(Account a) async {
    final list = getAccounts();
    final idx = list.indexWhere((x) => x.id == a.id);
    idx >= 0 ? list[idx] = a : list.add(a);
    await _persistAccounts(list);
  }
  Future<void> deleteAccount(String id) async {
    final list = getAccounts()..removeWhere((a) => a.id == id);
    await CredentialStore.instance.deletePassword(id);
    await _persistAccounts(list);
  }
  Future<void> reorderAccounts(List<Account> ordered) => _persistAccounts(ordered);
  Future<void> _persistAccounts(List<Account> list) async =>
      _prefs.setStringList(_accountsKey, list.map((a) => jsonEncode(a.toJson())).toList());

  // ── Settings ───────────────────────────────────────────────────────────────
  bool get isDarkMode         => _prefs.getBool(_darkModeKey)    ?? false;
  bool hasDarkModePreference() => _prefs.getBool(_darkModePreferenceSetKey) ?? false;
  
  Future<void> setDarkMode(bool v) async {
    await _prefs.setBool(_darkModeKey, v);
    await _prefs.setBool(_darkModePreferenceSetKey, true);
  }

  bool get biometricEnabled   => _prefs.getBool(_biometricKey)   ?? false;
  Future<void> setBiometric(bool v) => _prefs.setBool(_biometricKey, v);

  bool get notificationsEnabled => _prefs.getBool(_notifEnabledKey) ?? false;
  Future<void> setNotificationsEnabled(bool v) => _prefs.setBool(_notifEnabledKey, v);

  String get preferredPayment => _prefs.getString(_paymentMethodKey) ?? '';
  Future<void> setPreferredPayment(String v) => _prefs.setString(_paymentMethodKey, v);

  // ── Notification seen-IDs ──────────────────────────────────────────────────
  Set<String> get seenIpoIds => (_prefs.getStringList(_seenIpoIdsKey) ?? []).toSet();
  Future<void> markIpoSeen(String id) async {
    final ids = seenIpoIds..add(id);
    await _prefs.setStringList(_seenIpoIdsKey, ids.toList());
  }
  Future<void> clearSeenIpos() => _prefs.remove(_seenIpoIdsKey);

  // ── IPO Cache ──────────────────────────────────────────────────────────────
  List<Ipo>? getCachedOpenIpos() => _readIpoList(_cachedOpenIposKey);
  Future<void> cacheOpenIpos(List<Ipo> ipos) async {
    await _writeIpoList(_cachedOpenIposKey, ipos);
    await _prefs.setInt(_lastFetchKey, DateTime.now().millisecondsSinceEpoch);
  }
  List<Ipo>? getCachedResultIpos() => _readIpoList(_cachedResultIposKey);
  Future<void> cacheResultIpos(List<Ipo> ipos) => _writeIpoList(_cachedResultIposKey, ipos);

  List<Ipo>? _readIpoList(String key) {
    final raw = _prefs.getStringList(key);
    if (raw == null) return null;
    try { return raw.map((s) => Ipo.fromJson(jsonDecode(s))).toList(); }
    catch (_) { return null; }
  }
  Future<void> _writeIpoList(String key, List<Ipo> ipos) =>
      _prefs.setStringList(key, ipos.map((i) => jsonEncode(i.toJson())).toList());

  bool get cacheIsStale {
    final ts = _prefs.getInt(_lastFetchKey);
    if (ts == null) return true;
    return DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(ts)).inMinutes > 10;
  }

  // ── Portfolio trades ───────────────────────────────────────────────────────
  List<AllotedTrade> getTrades() {
    final raw = _prefs.getStringList(_tradesKey) ?? [];
    try { return raw.map((s) => AllotedTrade.fromJson(jsonDecode(s))).toList(); }
    catch (_) { return []; }
  }
  Future<void> saveTrade(AllotedTrade t) async {
    final list = getTrades();
    final idx = list.indexWhere((x) => x.id == t.id);
    idx >= 0 ? list[idx] = t : list.insert(0, t);
    await _prefs.setStringList(_tradesKey, list.map((x) => jsonEncode(x.toJson())).toList());
  }
  Future<void> deleteTrade(String id) async {
    final list = getTrades()..removeWhere((t) => t.id == id);
    await _prefs.setStringList(_tradesKey, list.map((x) => jsonEncode(x.toJson())).toList());
  }

  // ── Clear ──────────────────────────────────────────────────────────────────
  Future<void> clearAll() async {
    for (final a in getAccounts()) {
      await CredentialStore.instance.deletePassword(a.id);
    }
    await _prefs.clear();
  }
}
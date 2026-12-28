import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;
import '../capitals.dart';
import '../models/account.dart';
import '../models/account_verification.dart';
import '../models/capital.dart';
import '../models/holding.dart';
import '../models/ipo.dart';
import '../utils/cdsc_json.dart';
import 'cdsc_exceptions.dart';
import 'storage_service.dart';

export 'cdsc_exceptions.dart';

/// Callback invoked when MeroShare login returns expiry flags for an account.
typedef AccountExpiryCallback = Future<void> Function(
  Account account, {
  required bool passwordExpired,
  required bool accountExpired,
  required bool dematExpired,
});

/// Applied/published issue record returned by `applicantForm/active/search/`.
class AppliedIssueRecord {
  final Ipo ipo;
  final String? applicantFormId;

  const AppliedIssueRecord({required this.ipo, this.applicantFormId});
}

class _TokenSession {
  final String token;
  final DateTime expiresAt;
  final bool passwordExpired;
  final bool accountExpired;
  final bool dematExpired;

  const _TokenSession({
    required this.token,
    required this.expiresAt,
    required this.passwordExpired,
    required this.accountExpired,
    required this.dematExpired,
  });
}

class IpoApiService {
  static const _baseUrl = 'https://webbackend.cdsc.com.np/api';
  static const tokenTtl = Duration(milliseconds: 150000); // 2.5 minutes
  static const _requestTimeout = Duration(seconds: 25);
  static const _defaultWafRetryDelay = Duration(milliseconds: 1200);

  static IpoApiService? _instance;
  static IpoApiService get instance => _instance ??= IpoApiService();

  final http.Client _client;
  final DateTime Function() _now;
  final Duration _wafRetryDelay;
  StorageService? _storage;
  final AccountExpiryCallback? _onExpiryFlags;

  IpoApiService({
    http.Client? client,
    DateTime Function()? now,
    this._wafRetryDelay = _defaultWafRetryDelay,
    this._storage,
    this._onExpiryFlags,
  })  : _client = client ?? http.Client(),
        _now = now ?? DateTime.now;

  /// Attaches app storage so expiry flags returned on login are persisted.
  void attachStorage(StorageService storage) {
    _storage = storage;
  }

  /// RAM-only JWT cache keyed by `"{dpClientId}|{username}"`.
  final Map<String, _TokenSession> _tokenCache = {};

  /// In-memory DP list cache.
  List<Capital>? _capitalsCache;

  String _cacheKey(Account account) =>
      '${account.dpClientId}|${account.username}';

  String _formatIsoDate(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  // ── Networking helpers ─────────────────────────────────────────────────────

  /// Detects CDSC WAF/HTML responses before attempting JSON decoding.
  dynamic _decodeJson(String body) => decodeCdscJson(body);

  /// Sends a request, pausing once and retrying if a CDSC WAF page is returned.
  /// Any remaining WAF page becomes a typed [WafChallengeException].
  Future<http.Response> _withWafRetry(
    Future<http.Response> Function() send,
  ) async {
    var response = await send();
    if (isCdscWafBody(response.body)) {
      await Future<void>.delayed(_wafRetryDelay);
      response = await send();
    }
    if (isCdscWafBody(response.body)) {
      throw const WafChallengeException();
    }
    return response;
  }

  String _parseErrorMessage(String body, {int? statusCode}) {
    try {
      final json = jsonDecode(body);
      if (json is Map) {
        final message = json['message'] ?? json['error'] ?? json['errorMessage'];
        if (message != null && message.toString().trim().isNotEmpty) {
          return message.toString();
        }
      }
    } catch (_) {
      // Fall through to generic message below.
    }
    if (body.trim().isNotEmpty && body.length < 300 && !body.contains('<')) {
      return body.trim();
    }
    return statusCode != null
        ? 'MeroShare request failed ($statusCode)'
        : 'MeroShare request failed';
  }

  // ── Auth ───────────────────────────────────────────────────────────────────

  /// Authenticates [account] and caches the JWT in RAM for [_tokenTtl].
  Future<_TokenSession> _authenticate(
    Account account, {
    bool forceRefresh = false,
  }) async {
    if (!account.hasCredentials) {
      throw const IpoApiException(
        'Account is missing MeroShare credentials. Edit the account and re-verify.',
      );
    }
    final key = _cacheKey(account);
    final cached = _tokenCache[key];
    if (!forceRefresh &&
        cached != null &&
        _now().isBefore(cached.expiresAt)) {
      return cached;
    }

    final clientId = int.tryParse(account.dpClientId) ?? account.dpClientId;
    final http.Response response;
    try {
      response = await _withWafRetry(
        () => _client
            .post(
              Uri.parse('$_baseUrl/meroShare/auth/'),
              headers: const {
                'Content-Type': 'application/json',
                'Accept': 'application/json',
              },
              body: jsonEncode({
                'clientId': clientId,
                'username': account.username,
                'password': account.password,
              }),
            )
            .timeout(_requestTimeout),
      );
    } on TimeoutException {
      throw const IpoApiException(
        'MeroShare login timed out. Check your connection and retry.',
      );
    }

    if (response.statusCode != 200) {
      final message = _parseErrorMessage(
        response.body,
        statusCode: response.statusCode,
      );
      final status = response.statusCode;
      throw status >= 400 && status < 500 && status != 408 && status != 429
          ? LoginRejectedException(message)
          : IpoApiException(message);
    }

    final token = response.headers['authorization'];
    if (token == null || token.isEmpty) {
      throw const IpoApiException('MeroShare login succeeded without a token.');
    }

    dynamic data;
    try {
      data = _decodeJson(response.body);
    } on IpoApiException {
      // Some auth responses have an empty/non-JSON body but still return a
      // valid Authorization header. Tolerate that; only WAF pages are fatal.
      data = null;
    } on WafChallengeException {
      rethrow;
    }

    bool flag(String name) {
      if (data is Map) return data[name] == true;
      return false;
    }

    final session = _TokenSession(
      token: token,
      expiresAt: _now().add(tokenTtl),
      passwordExpired: flag('passwordExpired'),
      accountExpired: flag('accountExpired'),
      dematExpired: flag('dematExpired'),
    );
    _tokenCache[key] = session;
    await _persistExpiryFlags(account, session);
    return session;
  }

  Future<void> _persistExpiryFlags(
    Account account,
    _TokenSession session,
  ) async {
    try {
      final callback = _onExpiryFlags;
      if (callback != null) {
        final changed = account.passwordExpired != session.passwordExpired ||
            account.accountExpired != session.accountExpired ||
            account.dematExpired != session.dematExpired;
        if (changed) {
          await callback(
            account,
            passwordExpired: session.passwordExpired,
            accountExpired: session.accountExpired,
            dematExpired: session.dematExpired,
          );
        }
        return;
      }

      final storage = _storage;
      if (storage == null) return;
      final existing = storage.getAccount(account.id);
      if (existing == null) return;
      final changed = existing.passwordExpired != session.passwordExpired ||
          existing.accountExpired != session.accountExpired ||
          existing.dematExpired != session.dematExpired;
      if (!changed) return;
      await storage.saveAccount(
        existing.copyWith(
          passwordExpired: session.passwordExpired,
          accountExpired: session.accountExpired,
          dematExpired: session.dematExpired,
        ),
      );
    } catch (_) {
      // Do not fail an authenticated API call if persistence fails.
    }
  }

  /// Clears any cached token for [account] (call after editing credentials).
  void invalidateToken(Account account) {
    _tokenCache.remove(_cacheKey(account));
  }

  /// Clears all cached RAM tokens (call on Clear All Data).
  void clearAllTokens() {
    _tokenCache.clear();
  }

  // ── Capitals / DP list ─────────────────────────────────────────────────────

  /// Offline fallback DP list compiled from `lib/capitals.dart`.
  List<Capital> offlineCapitals() => offlineCapitalsData
      .map((e) => Capital(
            id: (e['id'] as num).toInt(),
            code: e['code']?.toString() ?? '',
            name: e['name']?.toString() ?? '',
          ))
      .toList()
    ..sort((a, b) => a.name.compareTo(b.name));

  /// Fetches DP/Capital list from `GET /meroShare/capital/`, falling back to
  /// cached data and then `lib/capitals.dart`.
  Future<List<Capital>> fetchCapitals({StorageService? storage}) async {
    if (_capitalsCache != null && _capitalsCache!.isNotEmpty) {
      return _capitalsCache!;
    }
    try {
      final response = await _withWafRetry(
        () => _client
            .get(
              Uri.parse('$_baseUrl/meroShare/capital/'),
              headers: const {'Accept': 'application/json'},
            )
            .timeout(const Duration(seconds: 12)),
      );
      if (response.statusCode == 200) {
        final data = _decodeJson(response.body);
        if (data is List && data.isNotEmpty) {
          final capitals = data
              .whereType<Map>()
              .map((e) => Capital.fromJson(Map<String, dynamic>.from(e)))
              .where((c) => c.id != 0 && c.name.isNotEmpty)
              .toList()
            ..sort((a, b) => a.name.compareTo(b.name));
          if (capitals.isNotEmpty) {
            _capitalsCache = capitals;
            if (storage != null) {
              try {
                await storage.cacheCapitals(
                  capitals.map((c) => c.toJson()).toList(),
                );
              } catch (_) {}
            }
            return capitals;
          }
        }
      }
    } catch (_) {
      // Fall through to cache / offline list.
    }

    final cached = storage?.getCachedCapitals();
    if (cached != null && cached.isNotEmpty) {
      try {
        final capitals = cached
            .map((e) => Capital.fromJson(e))
            .where((c) => c.id != 0 && c.name.isNotEmpty)
            .toList()
          ..sort((a, b) => a.name.compareTo(b.name));
        if (capitals.isNotEmpty) {
          _capitalsCache = capitals;
          return capitals;
        }
      } catch (_) {}
    }

    return offlineCapitals();
  }

  // ── Account verification ───────────────────────────────────────────────────

  String? _findStringByKeys(dynamic node, Set<String> keys) {
    if (node is Map) {
      for (final entry in node.entries) {
        final key = entry.key.toString().toLowerCase();
        if (keys.contains(key) && entry.value != null) {
          final value = entry.value;
          if (value is String && value.trim().isNotEmpty) {
            return value.trim();
          }
          if (value is num) return value.toString();
        }
      }
      for (final value in node.values) {
        final found = _findStringByKeys(value, keys);
        if (found != null) return found;
      }
    } else if (node is List) {
      for (final value in node) {
        final found = _findStringByKeys(value, keys);
        if (found != null) return found;
      }
    }
    return null;
  }

  Map<String, dynamic>? _findLinkedBank(
    List<dynamic> banks,
    String preferredBankId,
  ) {
    if (banks.isEmpty) return null;
    final maps = banks
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
    if (maps.isEmpty) return null;
    if (preferredBankId.isNotEmpty) {
      for (final bank in maps) {
        if (bank['id']?.toString() == preferredBankId) return bank;
      }
    }
    return maps.first;
  }

  /// Logs in with [account]'s credentials, fetches the canonical 16-digit
  /// DEMAT + 8-digit BOID from `/meroShare/ownDetail/` and resolves the linked
  /// C-ASBA bank via `/meroShare/bank/`.
  Future<AccountVerification> verifyAccount(Account account) async {
    final session = await _authenticate(account, forceRefresh: true);
    final token = session.token;

    final http.Response detailResp;
    try {
      detailResp = await _withWafRetry(
        () => _client
            .get(
              Uri.parse('$_baseUrl/meroShare/ownDetail/'),
              headers: {'Accept': 'application/json', 'Authorization': token},
            )
            .timeout(_requestTimeout),
      );
    } on TimeoutException {
      throw const IpoApiException(
        'Fetching MeroShare profile timed out. Please retry.',
      );
    }

    if (detailResp.statusCode != 200) {
      throw IpoApiException(
        _parseErrorMessage(detailResp.body, statusCode: detailResp.statusCode),
      );
    }

    final detail = _decodeJson(detailResp.body);
    final rawDemat = _findStringByKeys(detail, const {
      'demat',
      'dematid',
      'dematno',
      'dematnumber',
      'demataccount',
      'demat_account',
      'dematidno',
    });
    final rawBoid = _findStringByKeys(detail, const {
      'boid',
      'boidno',
      'boidnumber',
      'bo_id',
      'boid_id',
    });

    final demat = (rawDemat ?? '').trim();
    if (!Account.isValidDemat(demat)) {
      throw IpoApiException(
        'Could not read a valid 16-digit DEMAT from MeroShare'
        '${demat.isEmpty ? '' : ' (got "$demat")'}.',
      );
    }

    var boid = (rawBoid ?? '').trim();
    if (!Account.isValidBoid(boid)) {
      // Fall back to a user-supplied BOID only if it is already valid.
      if (Account.isValidBoid(account.boid)) {
        boid = account.boid;
      } else {
        throw IpoApiException(
          'Could not read a valid 8-digit BOID from MeroShare'
          '${boid.isEmpty ? '' : ' (got "$boid")'}. Enter your BOID and retry.',
        );
      }
    }

    // Resolve linked C-ASBA bank dynamically.
    String bankId = '';
    String bankName = '';
    try {
      final bankResp = await _withWafRetry(
        () => _client
            .get(
              Uri.parse('$_baseUrl/meroShare/bank/'),
              headers: {'Accept': 'application/json', 'Authorization': token},
            )
            .timeout(_requestTimeout),
      );
      if (bankResp.statusCode == 200) {
        final bankData = _decodeJson(bankResp.body);
        if (bankData is List) {
          final bank = _findLinkedBank(bankData, account.bankId);
          if (bank != null) {
            bankId = bank['id']?.toString() ?? '';
            bankName = (bank['name'] ??
                    bank['bankName'] ??
                    bank['bank'] ??
                    '')
                .toString();
          }
        }
      }
    } catch (_) {
      // Verification can still succeed without a resolved bank; applying will
      // fail with a clear message if no bank is linked.
    }

    return AccountVerification(
      demat: demat,
      boid: boid,
      bankId: bankId,
      bankName: bankName,
      passwordExpired: session.passwordExpired,
      accountExpired: session.accountExpired,
      dematExpired: session.dematExpired,
    );
  }

  // ── Branch / bank info ─────────────────────────────────────────────────────

  /// Fetches branch info needed for the apply payload.
  Future<Map<String, dynamic>> _getBranchInfo(
    Account account,
    String token,
  ) async {
    final bankResp = await _withWafRetry(
      () => _client
          .get(
            Uri.parse('$_baseUrl/meroShare/bank/'),
            headers: {'Accept': 'application/json', 'Authorization': token},
          )
          .timeout(_requestTimeout),
    );
    if (bankResp.statusCode < 200 || bankResp.statusCode >= 300) {
      throw IpoApiException(
        'Failed to fetch linked bank: '
        '${_parseErrorMessage(bankResp.body, statusCode: bankResp.statusCode)}',
      );
    }
    final banks = _decodeJson(bankResp.body);
    if (banks is! List || banks.isEmpty) {
      throw const IpoApiException('No C-ASBA bank linked to this account.');
    }
    final bank = _findLinkedBank(banks, account.bankId);
    if (bank == null) {
      throw const IpoApiException('No C-ASBA bank linked to this account.');
    }
    final bankId = bank['id']?.toString() ?? '';
    if (bankId.isEmpty) {
      throw const IpoApiException('Linked bank is missing an id.');
    }

    final branchResp = await _withWafRetry(
      () => _client
          .get(
            Uri.parse('$_baseUrl/meroShare/bank/$bankId'),
            headers: {'Accept': 'application/json', 'Authorization': token},
          )
          .timeout(_requestTimeout),
    );
    if (branchResp.statusCode < 200 || branchResp.statusCode >= 300) {
      throw IpoApiException(
        'Failed to fetch bank branch: '
        '${_parseErrorMessage(branchResp.body, statusCode: branchResp.statusCode)}',
      );
    }
    final branches = _decodeJson(branchResp.body);
    if (branches is! List || branches.isEmpty) {
      throw IpoApiException('No branch found for bank $bankId.');
    }
    final branch = Map<String, dynamic>.from(branches.first as Map);
    branch['bankId'] = bankId;
    return branch;
  }

  // ── IPO Listings ───────────────────────────────────────────────────────────

  /// Returns issues currently open for application for [account].
  Future<List<Ipo>> fetchOpenIpos({required Account account}) async {
    return _fetchIssueList(
      account: account,
      endpoint: 'companyShare/applicableIssue/',
      searchRoleView: 'VIEW_APPLICABLE_SHARE',
      filterKeyPrefix: 'companyIssue.',
      status: 'open',
      mapper: _ipoFromApiItem,
      label: 'open issues',
    );
  }

  /// Returns issues whose results have been published for [account], including
  /// `applicantFormId` so follow-up allotment checks can skip re-searching.
  Future<List<AppliedIssueRecord>> fetchResultIssueRecords({
    required Account account,
  }) async {
    final session = await _authenticate(account);
    final payload = _activeSearchPayload();
    final response = await _withWafRetry(
      () => _client
          .post(
            Uri.parse('$_baseUrl/meroShare/applicantForm/active/search/'),
            headers: {
              'Content-Type': 'application/json',
              'Accept': 'application/json',
              'Authorization': session.token,
            },
            body: jsonEncode(payload),
          )
          .timeout(_requestTimeout),
    );

    if (response.statusCode != 200) {
      throw IpoApiException(
        'Failed to fetch results: '
        '${_parseErrorMessage(response.body, statusCode: response.statusCode)}',
      );
    }
    final data = _decodeJson(response.body);
    final objects = data is Map ? (data['object'] as List? ?? []) : <dynamic>[];
    return objects.whereType<Map>().map((raw) {
      final map = Map<String, dynamic>.from(raw);
      final formId = map['applicantFormId']?.toString().trim();
      return AppliedIssueRecord(
        ipo: _resultIpoFromApiItem(map),
        applicantFormId:
            formId != null && formId.isNotEmpty ? formId : null,
      );
    }).toList();
  }

  /// Returns issues whose results have been published for [account].
  Future<List<Ipo>> fetchResultIpos({required Account account}) async {
    final records = await fetchResultIssueRecords(account: account);
    return records.map((r) => r.ipo).toList();
  }

  static const List<Map<String, String>> _searchFilterFieldParams = [
    {
      'key': 'companyShare.companyIssue.companyISIN.script',
      'alias': 'Scrip',
    },
    {
      'key': 'companyShare.companyIssue.companyISIN.company.name',
      'alias': 'Company Name',
    },
  ];

  Map<String, dynamic> _activeSearchPayload() {
    final today = _now();
    final sixMonthsAgo = DateTime(today.year, today.month - 6, today.day);
    return {
      'filterFieldParams': _searchFilterFieldParams,
      'page': 1,
      'size': 50,
      'searchRoleViewConstants': 'VIEW_APPLICANT_FORM_COMPLETE',
      'filterDateParams': [
        {
          'key': 'appliedDate',
          'condition': '',
          'alias': '',
          'value':
              "BETWEEN '${_formatIsoDate(sixMonthsAgo)}' AND '${_formatIsoDate(today)}'",
        },
      ],
    };
  }

  Map<String, dynamic> _migratedSearchPayload() => {
    'filterFieldParams': _searchFilterFieldParams,
    'page': 1,
    'size': 200,
    'searchRoleViewConstants': 'VIEW',
    'filterDateParams': [
      {
        'key': 'appliedDate',
        'condition': '',
        'alias': '',
        'value': '',
      },
    ],
  };

  Future<List<Ipo>> _fetchIssueList({
    required Account account,
    required String endpoint,
    required String searchRoleView,
    required String filterKeyPrefix,
    required String status,
    required Ipo Function(Map<String, dynamic>) mapper,
    required String label,
  }) async {
    final payload = {
      'filterFieldParams': [
        {
          'key': '${filterKeyPrefix}companyISIN.script',
          'alias': 'Scrip',
        },
        {
          'key': '${filterKeyPrefix}companyISIN.company.name',
          'alias': 'Company Name',
        },
        {
          'key': '${filterKeyPrefix}assignedToClient.name',
          'value': '',
          'alias': 'Issue Manager',
        },
      ],
      'page': 1,
      'size': 20,
      'searchRoleViewConstants': searchRoleView,
      'filterDateParams': [
        {'key': 'minIssueOpenDate', 'condition': '', 'alias': '', 'value': ''},
        {'key': 'maxIssueCloseDate', 'condition': '', 'alias': '', 'value': ''},
      ],
    };

    return _postAuthorizedList(
      account: account,
      path: endpoint,
      payload: payload,
      mapper: (e) => mapper(e),
      label: label,
    );
  }

  Future<List<Ipo>> _postAuthorizedList({
    required Account account,
    required String path,
    required Map<String, dynamic> payload,
    required Ipo Function(Map<String, dynamic>) mapper,
    required String label,
  }) async {
    final session = await _authenticate(account);
    final response = await _withWafRetry(
      () => _client
          .post(
            Uri.parse('$_baseUrl/meroShare/$path'),
            headers: {
              'Content-Type': 'application/json',
              'Accept': 'application/json',
              'Authorization': session.token,
            },
            body: jsonEncode(payload),
          )
          .timeout(_requestTimeout),
    );

    if (response.statusCode != 200) {
      throw IpoApiException(
        'Failed to fetch $label: '
        '${_parseErrorMessage(response.body, statusCode: response.statusCode)}',
      );
    }
    final data = _decodeJson(response.body);
    final objects = data is Map ? (data['object'] as List? ?? []) : <dynamic>[];
    return objects
        .whereType<Map>()
        .map((e) => mapper(Map<String, dynamic>.from(e)))
        .toList();
  }

  // ── Holdings (read-only) ───────────────────────────────────────────────────

  static const _holdingsPageSize = 200;
  static const _maxHoldingsPages = 10;

  /// Fetches the shares held in [account] with MeroShare's last traded prices
  /// and, when its WACC report loads, their average costs.
  Future<AccountHoldings> fetchHoldings({required Account account}) async {
    if (!account.hasValidDemat) {
      throw const IpoApiException(
        'This account has no valid DEMAT number. Edit it and verify again.',
      );
    }
    final holdings = <String, Holding>{};
    var received = 0;
    for (var page = 1; page <= _maxHoldingsPages; page++) {
      final data = await _postForMap(account, 'meroShareView/myPortfolio/', {
        'sortBy': 'script',
        'demat': [account.demat],
        // The DP code is digits 4-8 of the DEMAT number.
        'clientCode': account.demat.substring(3, 8),
        'page': page,
        'size': _holdingsPageSize,
        'sortAsc': true,
      });
      final rows = data['meroShareMyPortfolio'];
      // An account without shares returns null or an empty list here, but the
      // key itself is always there. Without it, keep the last good sync.
      if (!data.containsKey('meroShareMyPortfolio') ||
          (rows != null && rows is! List)) {
        throw const IpoApiException(
          'MeroShare returned an unexpected response. Please retry.',
        );
      }
      final list = rows as List? ?? const [];
      received += list.length;
      for (final row in list.whereType<Map>()) {
        final symbol = _symbolOf(row['script']);
        final units = _toDouble(row['currentBalance']);
        if (symbol.isEmpty || units == null) {
          throw const IpoApiException(
            'MeroShare sent shares in a format this app cannot read.',
          );
        }
        if (units <= 0) continue;
        holdings[symbol] = Holding(
          symbol: symbol,
          companyName: (row['scriptDesc'] ?? '').toString().trim(),
          units: units,
          lastPrice: _toDouble(row['lastTransactionPrice']) ?? 0,
        );
      }
      final total = _toDouble(data['totalItems']) ?? 0;
      if (list.isEmpty && received < total) {
        // Never report "no shares" when MeroShare says there are some.
        throw const IpoApiException(
          'MeroShare did not send all the shares in this account. '
          'Please retry.',
        );
      }
      if (list.isEmpty || received >= total) break;
    }

    final costs = holdings.isEmpty
        ? const <String, ({double wacc, double? units})>{}
        : await _fetchWaccReport(account);
    return AccountHoldings(
      accountId: account.id,
      syncedAt: _now(),
      waccLoaded: costs != null,
      holdings: [
        for (final h in holdings.values)
          h.withSyncedWacc(costs?[h.symbol]?.wacc, costs?[h.symbol]?.units),
      ],
    );
  }

  /// Average costs by symbol, or null if the report could not be read. The
  /// holdings are still useful without it, so this never throws.
  Future<Map<String, ({double wacc, double? units})>?> _fetchWaccReport(
    Account account,
  ) async {
    try {
      final data = await _postForMap(account, 'myPurchase/waccReport/', {
        'demat': account.demat,
      });
      if (!data.containsKey('waccReportResponse')) return null;
      final rows = data['waccReportResponse'] as List? ?? const [];
      final costs = <String, ({double wacc, double? units})>{};
      for (final row in rows.whereType<Map>()) {
        final wacc = _toDouble(row['averageBuyRate']) ?? 0;
        final symbol = _symbolOf(row['scrip']);
        if (symbol.isEmpty || wacc <= 0) continue;
        costs[symbol] = (wacc: wacc, units: _toDouble(row['totalQuantity']));
      }
      return costs;
    } catch (_) {
      return null;
    }
  }

  Future<Map<String, dynamic>> _postForMap(
    Account account,
    String path,
    Map<String, dynamic> payload,
  ) async {
    final session = await _authenticate(account);
    final response = await _withWafRetry(
      () => _client
          .post(
            Uri.parse('$_baseUrl/$path'),
            headers: {
              'Content-Type': 'application/json',
              'Accept': 'application/json',
              'Authorization': session.token,
            },
            body: jsonEncode(payload),
          )
          .timeout(_requestTimeout),
    );
    if (response.statusCode != 200) {
      throw IpoApiException(
        _parseErrorMessage(response.body, statusCode: response.statusCode),
      );
    }
    final data = _decodeJson(response.body);
    if (data is! Map) {
      throw const IpoApiException(
        'MeroShare returned an unexpected response. Please retry.',
      );
    }
    return Map<String, dynamic>.from(data);
  }

  static String _symbolOf(dynamic raw) =>
      (raw ?? '').toString().trim().toUpperCase();

  static double? _toDouble(dynamic raw) {
    final value = raw is num
        ? raw.toDouble()
        : double.tryParse((raw ?? '').toString().replaceAll(',', '').trim());
    return value != null && value.isFinite ? value : null;
  }

  // ── Application ────────────────────────────────────────────────────────────

  /// Applies [account] to [ipo]. Handles auth and branch-info internally.
  Future<ApplyResult> applyIpo({
    required Account account,
    required Ipo ipo,
    int? appliedKitta,
  }) async {
    try {
      if (!Account.isValidDemat(account.demat)) {
        return ApplyResult(
          accountId: account.id,
          success: false,
          message: 'Account needs verification — edit it and verify again.',
        );
      }
      if (!Account.isValidBoid(account.boid)) {
        return ApplyResult(
          accountId: account.id,
          success: false,
          message: 'Account has an invalid BOID — edit it and verify again.',
        );
      }

      final session = await _authenticate(
        account,
        forceRefresh: account.hasExpiryWarning,
      );
      final expiryError = _expiryErrorMessage(session);
      if (expiryError != null) {
        return ApplyResult(
          accountId: account.id,
          success: false,
          errorCode: _expiryErrorCode(session),
          message: expiryError,
        );
      }

      final token = session.token;
      final branchInfo = await _getBranchInfo(account, token);

      final demat = account.demat;
      final kitta = appliedKitta ?? ipo.minShares;
      if (kitta <= 0) {
        return ApplyResult(
          accountId: account.id,
          success: false,
          message: 'Invalid number of units to apply',
        );
      }

      // Pre-flight eligibility check.
      final canApplyResp = await _withWafRetry(
        () => _client
            .get(
              Uri.parse(
                '$_baseUrl/meroShare/applicantForm/customerType/${ipo.id}/$demat',
              ),
              headers: {'Accept': 'application/json', 'Authorization': token},
            )
            .timeout(_requestTimeout),
      );

      if (canApplyResp.statusCode >= 200 && canApplyResp.statusCode < 300) {
        final decoded = _decodeJson(canApplyResp.body);
        final msg = decoded is Map
            ? (decoded['message']?.toString() ?? '')
            : '';
        if (msg.isNotEmpty && !msg.toLowerCase().contains('can apply')) {
          return ApplyResult(
            accountId: account.id,
            success: false,
            message: msg,
          );
        }
      }

      final payload = {
        'demat': demat,
        'boid': account.boid,
        'accountNumber': branchInfo['accountNumber'],
        'customerId': branchInfo['id'],
        'accountBranchId': branchInfo['accountBranchId'],
        'accountTypeId': branchInfo['accountTypeId'],
        'appliedKitta': kitta.toString(), // MeroShare expects a string
        'crnNumber': account.crn,
        'transactionPIN': account.pin,
        'companyShareId': ipo.id,
        'bankId': branchInfo['bankId'],
      };

      final response = await _withWafRetry(
        () => _client
            .post(
              Uri.parse('$_baseUrl/meroShare/applicantForm/share/apply'),
              headers: {
                'Content-Type': 'application/json',
                'Accept': 'application/json',
                'Authorization': token,
              },
              body: jsonEncode(payload),
            )
            .timeout(_requestTimeout),
      );

      final success = response.statusCode >= 200 && response.statusCode < 300;
      return ApplyResult(
        accountId: account.id,
        success: success,
        message: success
            ? 'Applied successfully'
            : _parseErrorMessage(response.body, statusCode: response.statusCode),
      );
    } catch (e) {
      return ApplyResult(
        accountId: account.id,
        success: false,
        message: e is IpoApiException || e is WafChallengeException
            ? e.toString()
            : 'Apply failed: $e',
      );
    }
  }

  String? _expiryErrorMessage(_TokenSession session) {
    final reasons = <String>[
      if (session.passwordExpired) 'MeroShare password',
      if (session.accountExpired) 'MeroShare account',
      if (session.dematExpired) 'DEMAT account',
    ];
    if (reasons.isEmpty) return null;
    final list = reasons.length == 1
        ? reasons.first
        : '${reasons.sublist(0, reasons.length - 1).join(', ')} and ${reasons.last}';
    return '$list expired. Update or renew in MeroShare, then edit and re-verify this account.';
  }

  String? _expiryErrorCode(_TokenSession session) {
    if (session.passwordExpired) return 'password_expired';
    if (session.accountExpired) return 'account_expired';
    if (session.dematExpired) return 'demat_expired';
    return null;
  }

  // ── Results ────────────────────────────────────────────────────────────────

  static final RegExp _statusSeparatorPattern = RegExp(r'[\s_-]+');
  static final RegExp _allottedStatusPattern = RegExp(r'^allott?ed$');
  static final RegExp _notAllottedStatusPattern =
      RegExp(r'^(not|un) ?allott?ed$');

  static int? _parseReceivedKitta(dynamic raw) {
    if (raw is int) return raw;
    if (raw is num) return raw.toInt();
    if (raw is String) {
      final trimmed = raw.trim();
      return int.tryParse(trimmed) ?? double.tryParse(trimmed)?.toInt();
    }
    return null;
  }

  static IpoResult _classifyDetail({
    required Account account,
    required Ipo ipo,
    required Map<String, dynamic> detail,
  }) {
    final rawStatus = (detail['statusName']?.toString() ?? '').trim();
    final normalized =
        rawStatus.toLowerCase().replaceAll(_statusSeparatorPattern, ' ').trim();

    if (_allottedStatusPattern.hasMatch(normalized)) {
      return IpoResult(
        accountId: account.id,
        ipoId: ipo.id,
        isAllotted: true,
        allottedShares: _parseReceivedKitta(detail['receivedKitta']),
        status: 'allotted',
      );
    }
    if (_notAllottedStatusPattern.hasMatch(normalized)) {
      return IpoResult(
        accountId: account.id,
        ipoId: ipo.id,
        isAllotted: false,
        status: 'not_allotted',
      );
    }
    if (normalized.contains('reject')) {
      return IpoResult(
        accountId: account.id,
        ipoId: ipo.id,
        isAllotted: false,
        status: 'not_allotted',
        message: 'Application was rejected.',
      );
    }
    return IpoResult(
      accountId: account.id,
      ipoId: ipo.id,
      isAllotted: false,
      status: 'pending',
      message: rawStatus.isEmpty
          ? 'No result in MeroShare yet.'
          : 'No result in MeroShare yet (status: $rawStatus).',
    );
  }

  /// Checks IPO allotment for [account] in [ipo] (Tier 1 — no CAPTCHA).
  ///
  /// If [applicantFormId] is supplied from an earlier `active/search/` call,
  /// both search requests are skipped. Set [skipActiveSearch] to `true` when
  /// the active list was already loaded and had no match for [ipo].
  Future<IpoResult> checkResult({
    required Account account,
    required Ipo ipo,
    String? applicantFormId,
    bool skipActiveSearch = false,
  }) async {
    try {
      final session = await _authenticate(account);
      final token = session.token;

      String? formId = applicantFormId?.trim();
      var isMigrated = false;

      if (formId == null || formId.isEmpty) {
        if (!skipActiveSearch) {
          final searchPayload = _activeSearchPayload();
          final searchResp = await _withWafRetry(
            () => _client
                .post(
                  Uri.parse('$_baseUrl/meroShare/applicantForm/active/search/'),
                  headers: {
                    'Content-Type': 'application/json',
                    'Accept': 'application/json',
                    'Authorization': token,
                  },
                  body: jsonEncode(searchPayload),
                )
                .timeout(_requestTimeout),
          );

          if (searchResp.statusCode != 200) {
            throw IpoApiException(
              'Failed to fetch application history: '
              '${searchResp.statusCode}',
            );
          }

          final searchData = _decodeJson(searchResp.body);
          final items =
              (searchData is Map ? searchData['object'] as List? : null) ?? [];
          final match = items
              .whereType<Map>()
              .cast<Map<String, dynamic>>()
              .where((e) => e['companyShareId']?.toString() == ipo.id)
              .toList();

          if (match.isNotEmpty) {
            formId = match.first['applicantFormId']?.toString().trim();
            if (formId == null || formId.isEmpty) {
              throw const IpoApiException(
                'MeroShare did not return an application form ID.',
              );
            }
          }
        }

        if (formId == null || formId.isEmpty) {
          try {
            final migratedPayload = _migratedSearchPayload();
            final migratedResp = await _withWafRetry(
              () => _client
                  .post(
                    Uri.parse(
                      '$_baseUrl/meroShare/migrated/applicantForm/search/',
                    ),
                    headers: {
                      'Content-Type': 'application/json',
                      'Accept': 'application/json',
                      'Authorization': token,
                    },
                    body: jsonEncode(migratedPayload),
                  )
                  .timeout(_requestTimeout),
            );

            if (migratedResp.statusCode != 200) {
              throw IpoApiException(
                'Failed to fetch older application history: '
                '${migratedResp.statusCode}',
              );
            }

            final migratedData = _decodeJson(migratedResp.body);
            if (migratedData is! Map || migratedData['object'] is! List) {
              throw const IpoApiException(
                'Unexpected older application history response.',
              );
            }

            final migratedItems = migratedData['object'] as List;
            final migratedMatch = migratedItems
                .whereType<Map>()
                .cast<Map<String, dynamic>>()
                .where((e) => e['companyShareId']?.toString() == ipo.id)
                .toList();

            if (migratedMatch.isEmpty) {
              return IpoResult(
                accountId: account.id,
                ipoId: ipo.id,
                isAllotted: false,
                status: 'not_applied',
              );
            }

            formId =
                migratedMatch.first['applicantFormId']?.toString().trim();
            if (formId == null || formId.isEmpty) {
              throw const IpoApiException(
                'MeroShare did not return an application form ID.',
              );
            }
            isMigrated = true;
          } catch (_) {
            return IpoResult(
              accountId: account.id,
              ipoId: ipo.id,
              isAllotted: false,
              status: 'not_applied',
              message:
                  'No recent application found. Older ones could not be checked.',
            );
          }
        }
      }

      final detailUrl = isMigrated
          ? '$_baseUrl/meroShare/migrated/applicantForm/report/$formId'
          : '$_baseUrl/meroShare/applicantForm/report/detail/$formId';
      final detailResp = await _withWafRetry(
        () => _client
            .get(
              Uri.parse(detailUrl),
              headers: {'Accept': 'application/json', 'Authorization': token},
            )
            .timeout(_requestTimeout),
      );

      if (detailResp.statusCode != 200) {
        throw IpoApiException(
          'Failed to fetch allotment detail: ${detailResp.statusCode}',
        );
      }

      final detail = _decodeJson(detailResp.body) as Map<String, dynamic>;
      return _classifyDetail(account: account, ipo: ipo, detail: detail);
    } catch (e) {
      return IpoResult(
        accountId: account.id,
        ipoId: ipo.id,
        isAllotted: false,
        status: 'error',
        message: e is IpoApiException || e is WafChallengeException
            ? e.toString()
            : 'Could not check result right now.',
      );
    }
  }

  // ── Helpers ────────────────────────────────────────────────────────────────

  Ipo _ipoFromApiItem(Map<String, dynamic> e) {
    return Ipo(
      id: e['companyShareId'].toString(),
      companyName: e['companyName'] as String? ?? '',
      symbol: e['scrip'] as String? ?? '',
      type: (e['shareTypeName'] as String? ?? 'IPO'),
      openDate: _parseDate(e['issueOpenDate'] as String?),
      closeDate: _parseDate(e['issueCloseDate'] as String?),
      sharePrice: (e['minPrice'] as num?)?.toDouble() ?? 100.0,
      minShares: (e['minUnit'] as num?)?.toInt() ?? 10,
      status: 'open',
    );
  }

  Ipo _resultIpoFromApiItem(Map<String, dynamic> e) {
    return Ipo(
      id: e['companyShareId']?.toString() ?? '',
      companyName: e['companyName'] as String? ?? '',
      symbol: e['scrip'] as String? ?? '',
      type: e['shareTypeName'] as String? ?? 'IPO',
      openDate: _parseDate(e['issueOpenDate'] as String?),
      closeDate: _parseDate(e['issueCloseDate'] as String?),
      sharePrice: (e['minPrice'] as num?)?.toDouble() ?? 100.0,
      minShares: (e['minUnit'] as num?)?.toInt() ?? 10,
      status: 'result_out',
      resultAvailable: true,
    );
  }

  DateTime _parseDate(String? s) {
    if (s == null || s.isEmpty) return _now();
    try {
      return DateTime.parse(s.split(' ').first);
    } catch (_) {
      return _now();
    }
  }
}

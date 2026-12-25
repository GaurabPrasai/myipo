import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../capitals.dart';
import '../models/account.dart';
import '../models/ipo.dart';

/// A problem with one account's check, worded for the user.
class ResultCheckException implements Exception {
  final String message;
  const ResultCheckException(this.message);

  @override
  String toString() => message;
}

/// Checks IPO allotment for many accounts in one go, without a webview.
///
/// The public result site asks for a captcha on every single lookup, so it
/// can't be used for a one-click bulk check. MeroShare itself doesn't, so each
/// account is signed in with its own login and its own application is read.
class ResultChecker {
  static const _base = 'https://webbackend.cdsc.com.np/api/meroShare';
  static const _timeout = Duration(seconds: 20);

  final http.Client _client;
  final Future<String?> Function(String accountId) _readPassword;

  /// DP code (digits 4-8 of the BOID) to the client id MeroShare logs in with.
  final Map<String, int> _clientIds = {
    for (final c in CAPITALS) c['code'] as String: c['id'] as int,
  };

  ResultChecker({
    required Future<String?> Function(String accountId) readPassword,
    http.Client? client,
  }) : _readPassword = readPassword,
       _client = client ?? http.Client();

  void close() => _client.close();

  /// Checks every account, a few at a time, calling [onResult] as each one
  /// finishes. One account failing never stops the others.
  Future<void> checkAll({
    required List<Account> accounts,
    required Ipo ipo,
    required void Function(IpoResult result) onResult,
    int concurrency = 3,
  }) async {
    final queue = List.of(accounts);
    Future<void> worker() async {
      while (queue.isNotEmpty) {
        onResult(await check(account: queue.removeAt(0), ipo: ipo));
      }
    }

    await Future.wait([for (var i = 0; i < concurrency; i++) worker()]);
  }

  /// Checks one account. Never throws: problems come back as status 'error'
  /// with a message.
  Future<IpoResult> check({required Account account, required Ipo ipo}) async {
    IpoResult result(String status, {int? shares, String? message}) =>
        IpoResult(
          accountId: account.id,
          ipoId: ipo.id,
          isAllotted: status == 'allotted',
          allottedShares: shares,
          status: status,
          message: message,
        );

    try {
      final token = await _login(account);

      var migrated = false;
      var application = findApplication(await _applications(token), ipo);
      if (application == null) {
        // MeroShare moves older applications to a separate list.
        try {
          application = findApplication(
            await _applications(token, migrated: true),
            ipo,
          );
          migrated = application != null;
        } catch (_) {
          return result(
            'not_applied',
            message: 'Not in recent applications. Older ones did not load',
          );
        }
      }
      if (application == null) return result('not_applied');

      final formId = application['applicantFormId'];
      final detail = await _getJson(
        migrated
            ? '$_base/migrated/applicantForm/report/$formId'
            : '$_base/applicantForm/report/detail/$formId',
        token,
      );

      final statusName = (detail['statusName'] ?? '').toString().trim();
      final shares = num.tryParse('${detail['receivedKitta']}')?.toInt() ?? 0;
      // MeroShare spells it "Alloted" / "Not Alloted".
      final normalized = statusName.toLowerCase();
      if (RegExp(r'^allott?ed$').hasMatch(normalized)) {
        return result('allotted', shares: shares);
      }
      if (RegExp(r'^not allott?ed$').hasMatch(normalized)) {
        return result('not_allotted');
      }
      if (normalized.contains('reject')) {
        return result('not_allotted', message: 'Application was rejected');
      }
      return result('pending', message: 'Result not in MeroShare yet');
    } on ResultCheckException catch (e) {
      return result('error', message: e.message);
    } on TimeoutException {
      return result('error', message: 'MeroShare took too long to respond');
    } on http.ClientException {
      return result('error', message: 'Could not reach MeroShare');
    } catch (_) {
      return result('error', message: 'Unexpected reply from MeroShare');
    }
  }

  /// Signs in once. A failed login is deliberately not retried, because
  /// repeated wrong passwords can lock a MeroShare account.
  Future<String> _login(Account account) async {
    final boid = account.boid;
    if (!RegExp(r'^130\d{13}$').hasMatch(boid)) {
      throw const ResultCheckException('BOID should be 16 digits, from 130');
    }
    final password = await _readPassword(account.id);
    if (password == null) {
      throw const ResultCheckException('Add MeroShare password in Accounts');
    }

    final response = await _client
        .post(
          Uri.parse('$_base/auth/'),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({
            'clientId': '${await _clientId(boid.substring(3, 8))}',
            'username': boid.substring(8),
            'password': password,
          }),
        )
        .timeout(_timeout);

    if (response.statusCode == 401 || response.statusCode == 403) {
      throw const ResultCheckException('MeroShare rejected this login');
    }
    if (response.statusCode != 200) {
      throw ResultCheckException('Login failed (${response.statusCode})');
    }

    Object? body;
    try {
      body = jsonDecode(response.body);
    } on FormatException {
      body = null; // Only the token header is required.
    }
    if (body is Map) {
      if (body['passwordExpired'] == true) {
        throw const ResultCheckException('MeroShare password has expired');
      }
      if (body['accountExpired'] == true) {
        throw const ResultCheckException('MeroShare account has expired');
      }
      if (body['dematExpired'] == true) {
        throw const ResultCheckException('Demat account has expired');
      }
    }

    final token = response.headers['authorization'];
    if (token == null || token.isEmpty) {
      throw const ResultCheckException('MeroShare did not complete the login');
    }
    return token;
  }

  Future<int> _clientId(String dpCode) async {
    final known = _clientIds[dpCode];
    if (known != null) return known;

    // Newer DPs are missing from the bundled list, so ask MeroShare.
    final response = await _client
        .get(Uri.parse('$_base/capital/'))
        .timeout(_timeout);
    if (response.statusCode == 200) {
      for (final c in jsonDecode(response.body) as List) {
        _clientIds['${c['code']}'] = (c['id'] as num).toInt();
      }
    }
    return _clientIds[dpCode] ??
        (throw const ResultCheckException('Unknown DP in this BOID'));
  }

  Future<List<Map<String, dynamic>>> _applications(
    String token, {
    bool migrated = false,
  }) async {
    const noDate = {
      'key': 'appliedDate',
      'condition': '',
      'alias': '',
      'value': '',
    };
    final response = await _client
        .post(
          Uri.parse(
            migrated
                ? '$_base/migrated/applicantForm/search/'
                : '$_base/applicantForm/active/search/',
          ),
          headers: {'Content-Type': 'application/json', 'Authorization': token},
          body: jsonEncode({
            'filterFieldParams': [
              {
                'key': 'companyShare.companyIssue.companyISIN.script',
                'alias': 'Scrip',
              },
              {
                'key': 'companyShare.companyIssue.companyISIN.company.name',
                'alias': 'Company Name',
              },
            ],
            'page': 1,
            'size': 200,
            'searchRoleViewConstants': migrated
                ? 'VIEW'
                : 'VIEW_APPLICANT_FORM_COMPLETE',
            'filterDateParams': [noDate, noDate],
          }),
        )
        .timeout(_timeout);
    if (response.statusCode != 200) {
      throw ResultCheckException(
        'Could not load applications (${response.statusCode})',
      );
    }
    final items = (jsonDecode(response.body) as Map)['object'] as List? ?? [];
    return items.cast<Map<String, dynamic>>();
  }

  Future<Map<String, dynamic>> _getJson(String url, String token) async {
    final response = await _client
        .get(Uri.parse(url), headers: {'Authorization': token})
        .timeout(_timeout);
    if (response.statusCode != 200) {
      throw ResultCheckException(
        'Could not load the result (${response.statusCode})',
      );
    }
    return jsonDecode(response.body) as Map<String, dynamic>;
  }
}

/// Finds the application that belongs to [ipo], which comes from the public
/// result site.
///
/// The two sites number the same issue differently, so ids can't be compared.
/// Symbol is matched first, then company name (the result site sometimes uses
/// a different symbol), and the reserved category must not contradict.
Map<String, dynamic>? findApplication(
  List<Map<String, dynamic>> applications,
  Ipo ipo,
) {
  final symbol = ipo.symbol.trim().toUpperCase();
  final name = _companyKey(ipo.companyName);
  final category = _category(ipo.companyName);

  bool sameCategory(Map<String, dynamic> a) {
    final applied = _category(
      '${a['subGroup'] ?? ''} ${a['shareGroupName'] ?? ''}',
    );
    return category == null || applied == null || category == applied;
  }

  final candidates = applications.where(sameCategory);
  for (final a in candidates) {
    if (symbol.isNotEmpty &&
        '${a['scrip'] ?? ''}'.trim().toUpperCase() == symbol) {
      return a;
    }
  }
  for (final a in candidates) {
    if (name.isNotEmpty && _companyKey('${a['companyName'] ?? ''}') == name) {
      return a;
    }
  }
  return null;
}

String _companyKey(String name) => name
    .toLowerCase()
    .replaceAll(RegExp(r'\(.*?\)'), ' ')
    .replaceAll(RegExp(r'\b(limited|ltd)\b'), ' ')
    .replaceAll(RegExp(r'[^a-z0-9.%]+|\.(?!\d)'), '');

String? _category(String text) {
  final t = text.toLowerCase();
  if (t.contains('foreign')) return 'foreign';
  if (t.contains('local') || t.contains('affected')) return 'local';
  if (t.contains('general public')) return 'general';
  return null;
}

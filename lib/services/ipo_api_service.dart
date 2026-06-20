import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:http/http.dart' as http;
import 'dart:convert';
import '../models/account.dart';
import '../models/ipo.dart';
import '../capitals.dart';


class IpoApiService {
  static IpoApiService? _instance;

  String token = "";
  IpoApiService._();
  static IpoApiService get instance => _instance ??= IpoApiService._();
  
  /// Initialize the singleton with token. Call this once on app startup.
  static Future<void> initialize() async {
    if (_instance == null) {
      _instance = IpoApiService._();
      await _instance!._setToken();
    }
  }



  /// Logs in and returns the Bearer token from the Authorization header.
  Future<String> _setToken({Account? account}) async {
    try {
      final response = await http.post(
        Uri.parse('https://webbackend.cdsc.com.np/api/meroShare/auth/'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'clientId': "146", // bankId stores the capital/DP client id
          'username': dotenv.env['USERNAME'],
          'password': dotenv.env['PASSWORD'],
        }),
      );

      if (response.statusCode == 200) {
        final token = response.headers['authorization'];
        if (token == null) {
          throw Exception('Auth succeeded but no token in header');
        }
        this.token = token;
        return token;
      } else {
        throw Exception('Auth failed: ${response.statusCode} - ${response.body}');
      }
    } catch (e) {
      print('❌ _setToken error: $e');
      rethrow;
    }
  }

  /// Gets the token, initializing if needed.
  Future<String> _getToken({Account? account}) async {
    if (token.isNotEmpty) {
      return token;
    }
    await _setToken(account: account);
    return token;
  }

  /// Fetches branch info needed for the apply payload.
  Future<Map<String, dynamic>> _getBranchInfo(String token) async {
    try {
      // Step 1: get the first linked bank
      final bankResp = await http.get(
        Uri.parse('https://webbackend.cdsc.com.np/api/meroShare/bank/'),
        headers: {'Authorization': token},
      );
      if (!bankResp.statusCode.toString().startsWith('2')) {
        throw Exception('Failed to fetch bank: ${bankResp.statusCode}');
      }
      final banks = jsonDecode(bankResp.body) as List;
      if (banks.isEmpty) throw Exception('No bank linked to this account');
      final bank = banks.first as Map<String, dynamic>;
      final bankId = bank['id'];

      // Step 2: get branch details for that bank
      final branchResp = await http.get(
        Uri.parse('https://webbackend.cdsc.com.np/api/meroShare/bank/$bankId'),
        headers: {'Authorization': token},
      );
      if (!branchResp.statusCode.toString().startsWith('2')) {
        throw Exception('Failed to fetch branch: ${branchResp.statusCode}');
      }
      final branches = jsonDecode(branchResp.body) as List;
      if (branches.isEmpty) throw Exception('No branch found for bank $bankId');
      final branch = Map<String, dynamic>.from(branches.first);
      branch['bankId'] = bankId; // tack on bankId so apply payload has it
      return branch;
    } catch (e) {
      print('❌ _getBranchInfo error: $e');
      rethrow;
    }
  }

  // ── IPO Listings ──────────────────────────────────────────────────────────

  /// Returns IPOs currently open for application.
  Future<List<Ipo>> fetchOpenIpos({String? token}) async {
    try {
      // Ensure token is available
      if (this.token.isEmpty) {
        await _getToken();
      }

      final payload = {
        "filterFieldParams": [
          {"key": "companyIssue.companyISIN.script", "alias": "Scrip"},
          {
            "key": "companyIssue.companyISIN.company.name",
            "alias": "Company Name",
          },
          {
            "key": "companyIssue.assignedToClient.name",
            "value": "",
            "alias": "Issue Manager",
          },
        ],
        "page": 1,
        "size": 20,
        "searchRoleViewConstants": "VIEW_APPLICABLE_SHARE",
        "filterDateParams": [
          {"key": "minIssueOpenDate", "condition": "", "alias": "", "value": ""},
          {"key": "maxIssueCloseDate", "condition": "", "alias": "", "value": ""},
        ],
      };

      final headers = {
        'Content-Type': 'application/json',
        'Accept': 'application/json',
        'Authorization': this.token,
      };

      final response = await http.post(
        Uri.parse(
          'https://webbackend.cdsc.com.np/api/meroShare/companyShare/applicableIssue/',
        ),
        headers: headers,
        body: jsonEncode(payload),
      );

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body) as Map<String, dynamic>;
        final objects = data['object'] as List? ?? [];
        return objects
            .map((e) => _ipoFromApiItem(e as Map<String, dynamic>))
            .toList();
      }
      throw Exception('fetchOpenIpos failed: ${response.statusCode} - ${response.body}');
    } catch (e) {
      rethrow;
    }
  }

  /// Returns IPOs whose results have been published.
  Future<List<Ipo>> fetchResultIpos({String? token}) async {
    try {
      // Ensure token is available
      if (this.token.isEmpty) {
        await _getToken();
      }

      final today = DateTime.now();
      final twoMonthsAgo = DateTime(today.year, today.month - 2, today.day);
      final fmt = (DateTime d) =>
          '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

      final payload = {
        "filterFieldParams": [
          {
            "key": "companyShare.companyIssue.companyISIN.script",
            "alias": "Scrip",
          },
          {
            "key": "companyShare.companyIssue.companyISIN.company.name",
            "alias": "Company Name",
          },
        ],
        "page": 1,
        "size": 20,
        "searchRoleViewConstants": "VIEW_APPLICANT_FORM_COMPLETE",
        "filterDateParams": [
          {
            "key": "appliedDate",
            "condition": "",
            "alias": "",
            "value": "BETWEEN '${fmt(twoMonthsAgo)}' AND '${fmt(today)}'",
          },
        ],
      };

      final headers = {
        'Content-Type': 'application/json',
        'Accept': 'application/json',
        'Authorization': this.token,
      };

      final response = await http.post(
        Uri.parse(
          'https://webbackend.cdsc.com.np/api/meroShare/applicantForm/active/search/',
        ),
        headers: headers,
        body: jsonEncode(payload),
      );

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body) as Map<String, dynamic>;
        final objects = data['object'] as List? ?? [];
        return objects
            .map((e) => _resultIpoFromApiItem(e as Map<String, dynamic>))
            .toList();
      }
      throw Exception('fetchResultIpos failed: ${response.statusCode} - ${response.body}');
    } catch (e) {
      rethrow;
    }
  }

  // ── Application ───────────────────────────────────────────────────────────

  /// Applies [account] to [ipo]. Handles auth and branch-info internally.
  Future<ApplyResult> applyIpo({
    required Account account,
    required Ipo ipo,
  }) async {
    try {
      print("✅ applyIpo started for ${account.name} to ${ipo.companyName}");
      
      final token = await _getToken();
      final branchInfo = await _getBranchInfo(token);

      // Guard: check if account is eligible
      final demat = '130${account.boid}';
      final canApplyResp = await http.get(
        Uri.parse(
          'https://webbackend.cdsc.com.np/api/meroShare/applicantForm/customerType/${ipo.id}/$demat',
        ),
        headers: {'Authorization': token},
      );
      
      if (canApplyResp.statusCode == 200) {
        final msg =
            (jsonDecode(canApplyResp.body) as Map)['message'] as String? ?? '';
        if (!msg.contains('can apply')) {
          print("❌ Account not eligible: $msg");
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
        'appliedKitta': '10', // MeroShare expects this as a string
        'crnNumber': account.crn,
        'transactionPIN': account.pin,
        'companyShareId': ipo.id,
        'bankId': branchInfo['bankId'],
      };

      final response = await http.post(
        Uri.parse(
          'https://webbackend.cdsc.com.np/api/meroShare/applicantForm/share/apply',
        ),
        headers: {'Content-Type': 'application/json', 'Authorization': token},
        body: jsonEncode(payload),
      );

      final success = response.statusCode == 200;
      if (success) {
        print("✅ Applied successfully for ${account.name}");
      } else {
        print("❌ Apply failed: ${response.statusCode}");
      }

      return ApplyResult(
        accountId: account.id,
        success: success,
        message: success
            ? 'Applied successfully'
            : _parseErrorMessage(response.body),
      );
    } catch (e) {
      print("❌ applyIpo error: $e");
      return ApplyResult(
        accountId: account.id,
        success: false,
        message: e.toString(),
      );
    }
  }

  // ── Results ───────────────────────────────────────────────────────────────

  /// Checks IPO allotment for [account] in [ipo].
  Future<IpoResult> checkResult({
    required Account account,
    required Ipo ipo,
  }) async {
    try {
      print("✅ checkResult started for ${account.name} - ${ipo.symbol}");
      
      final token = await _getToken();

      // Step 1: find the applicantFormId for this IPO in the account's history
      final today = DateTime.now();
      final twoMonthsAgo = DateTime(today.year, today.month - 2, today.day);
      final fmt = (DateTime d) =>
          '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

      final searchPayload = {
        "filterFieldParams": [
          {
            "key": "companyShare.companyIssue.companyISIN.script",
            "alias": "Scrip",
          },
          {
            "key": "companyShare.companyIssue.companyISIN.company.name",
            "alias": "Company Name",
          },
        ],
        "page": 1,
        "size": 20,
        "searchRoleViewConstants": "VIEW_APPLICANT_FORM_COMPLETE",
        "filterDateParams": [
          {
            "key": "appliedDate",
            "condition": "",
            "alias": "",
            "value": "BETWEEN '${fmt(twoMonthsAgo)}' AND '${fmt(today)}'",
          },
        ],
      };

      final searchResp = await http.post(
        Uri.parse(
          'https://webbackend.cdsc.com.np/api/meroShare/applicantForm/active/search/',
        ),
        headers: {'Content-Type': 'application/json', 'Authorization': token},
        body: jsonEncode(searchPayload),
      );

      if (searchResp.statusCode != 200) {
        throw Exception(
          'Failed to fetch application history: ${searchResp.statusCode}',
        );
      }

      final items = (jsonDecode(searchResp.body)['object'] as List?) ?? [];
      final match = items.cast<Map<String, dynamic>>().firstWhere(
        (e) => e['companyShareId']?.toString() == ipo.id,
        orElse: () => {},
      );

      if (match.isEmpty) {
        print("ℹ️ Not applied for this IPO");
        return IpoResult(
          accountId: account.id,
          ipoId: ipo.id,
          isAllotted: false,
          status: 'not_applied',
        );
      }

      // Step 2: get allotment detail
      final formId = match['applicantFormId'];
      final detailResp = await http.get(
        Uri.parse(
          'https://webbackend.cdsc.com.np/api/meroShare/applicantForm/report/detail/$formId',
        ),
        headers: {'Authorization': token},
      );

      if (detailResp.statusCode != 200) {
        throw Exception(
          'Failed to fetch allotment detail: ${detailResp.statusCode}',
        );
      }

      final detail = jsonDecode(detailResp.body) as Map<String, dynamic>;
      final statusName = detail['statusName'] as String? ?? '';
      final allotted = statusName == 'ALLOTED'; // MeroShare spells it this way
      final allottedShares = allotted ? (detail['receivedKitta'] as int?) : null;

      if (allotted) {
        print("✅ Allotted! Shares: $allottedShares");
      } else {
        print("ℹ️ Not allotted");
      }

      return IpoResult(
        accountId: account.id,
        ipoId: ipo.id,
        isAllotted: allotted,
        allottedShares: allottedShares,
        status: allotted ? 'allotted' : 'not_allotted',
      );
    } catch (e) {
      print("❌ checkResult error: $e");
      return IpoResult(
        accountId: account.id,
        ipoId: ipo.id,
        isAllotted: false,
        status: 'error',
      );
    }
  }

  // ── Helpers ───────────────────────────────────────────────────────────────

  /// Maps the MeroShare API item shape to our [Ipo] model.
  Ipo _ipoFromApiItem(Map<String, dynamic> e) {
    return Ipo(
      id: e['companyShareId'].toString(),
      companyName: e['companyName'] as String? ?? '',
      symbol: e['scrip'] as String? ?? '',
      type: e['shareTypeName'] as String? ?? 'IPO',
      openDate: _parseDate(e['issueOpenDate'] as String?),
      closeDate: _parseDate(e['issueCloseDate'] as String?),
      sharePrice: (e['minPrice'] as num?)?.toDouble() ?? 100.0,
      minShares: (e['minUnit'] as num?)?.toInt() ?? 10,
      status: 'open',
    );
  }

  /// Maps the application-history API item to an [Ipo] with result status.
  Ipo _resultIpoFromApiItem(Map<String, dynamic> e) {
    return Ipo(
      id: e['companyShareId']?.toString() ?? '',
      companyName: e['companyName'] as String? ?? '',
      symbol: e['scrip'] as String? ?? '',
      type: e['shareTypeName'] as String? ?? 'IPO',
      openDate: _parseDate(e['issueOpenDate'] as String?),
      closeDate: _parseDate(e['issueCloseDate'] as String?),
      sharePrice: (e['minPrice'] as num?)?.toDouble() ?? 100.0,
      minShares: 10,
      status: 'result_out',
      resultAvailable: true,
    );
  }

  DateTime _parseDate(String? s) {
    if (s == null || s.isEmpty) return DateTime.now();
    try {
      // MeroShare format: "2024-01-15" or "2024-01-15 00:00:00.0"
      return DateTime.parse(s.split(' ').first);
    } catch (_) {
      return DateTime.now();
    }
  }

  String _parseErrorMessage(String body) {
    try {
      final json = jsonDecode(body) as Map<String, dynamic>;
      return json['message'] as String? ?? json['error'] as String? ?? body;
    } catch (_) {
      return body;
    }
  }
}
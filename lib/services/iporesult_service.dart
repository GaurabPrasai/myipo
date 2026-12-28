import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../utils/cdsc_json.dart';
import 'cdsc_exceptions.dart';

export 'cdsc_exceptions.dart';

/// One issue listed by CDSC's public result portal (`iporesult.cdsc.com.np`).
class GuestIssue {
  final String id;
  final String name;
  final String scrip;
  final bool resultAvailable;

  const GuestIssue({
    required this.id,
    required this.name,
    this.scrip = '',
    this.resultAvailable = false,
  });
}

/// Initial response for the guest result portal: published issues + CAPTCHA.
class GuestResultSession {
  final List<GuestIssue> issues;
  final String captchaIdentifier;
  final String? captchaData;

  const GuestResultSession({
    required this.issues,
    this.captchaIdentifier = '',
    this.captchaData,
  });
}

/// Fresh CAPTCHA returned by `POST /result/captcha/reload`.
class GuestCaptcha {
  final String captchaIdentifier;
  final String? captchaData;

  const GuestCaptcha({this.captchaIdentifier = '', this.captchaData});
}

/// Parsed guest allotment check response.
class GuestResult {
  final bool? isAllotted;
  final int? allottedKitta;
  final String? message;
  final String? rawMessage;

  const GuestResult({
    this.isAllotted,
    this.allottedKitta,
    this.message,
    this.rawMessage,
  });

  bool? get allotted => isAllotted;
  bool get hasKnownStatus => isAllotted != null;

  /// Most useful user-readable message available.
  String? get displayMessage {
    final primary = message?.trim();
    if (primary != null && primary.isNotEmpty) return primary;
    final raw = rawMessage?.trim();
    if (raw != null && raw.isNotEmpty) return raw;
    return null;
  }
}

/// Safely decodes a base64/data-URI CAPTCHA payload into image bytes.
///
/// Returns `null` for empty, invalid, or obvious markup payloads (e.g. SVG)
/// so callers can show a graceful fallback and refresh the CAPTCHA.
Uint8List? decodeCaptchaImage(String? data) {
  if (data == null) return null;
  var raw = data.trim();
  if (raw.isEmpty) return null;
  if (raw.length > 1 &&
      ((raw.startsWith('"') && raw.endsWith('"')) ||
          (raw.startsWith("'") && raw.endsWith("'")))) {
    raw = raw.substring(1, raw.length - 1).trim();
  }
  if (raw.toLowerCase().startsWith('data:')) {
    final comma = raw.indexOf(',');
    if (comma < 0) return null;
    final header = raw.substring(0, comma).toLowerCase();
    if (!header.startsWith('data:image/') || !header.contains(';base64')) {
      return null;
    }
    raw = raw.substring(comma + 1);
  }
  raw = raw.replaceAll(RegExp(r'\s+'), '');
  if (raw.isEmpty) return null;

  raw = raw.replaceAll('-', '+').replaceAll('_', '/');
  raw = raw.replaceAll('=', '');
  if (raw.isEmpty || !RegExp(r'^[A-Za-z0-9+/]+$').hasMatch(raw)) return null;
  final remainder = raw.length % 4;
  if (remainder == 1) return null;
  if (remainder > 0) {
    raw = raw.padRight(raw.length + (4 - remainder), '=');
  }

  try {
    final bytes = base64Decode(raw);
    if (bytes.isEmpty) return null;
    // Image.memory cannot render markup; treat SVG/HTML text as unavailable.
    final head = utf8
        .decode(bytes.take(32).toList(), allowMalformed: true)
        .trimLeft()
        .toLowerCase();
    if (head.startsWith('<')) return null;
    return bytes;
  } catch (_) {
    return null;
  }
}

/// Parses the decoded `GET /result/companyShares/fileUploaded` payload into a
/// [GuestResultSession].
GuestResultSession parseGuestResultSession(dynamic decoded) {
  if (decoded is! Map) {
    throw const IpoApiException(
      'CDSC result portal returned an unexpected response. Please retry.',
    );
  }
  final root = Map<String, dynamic>.from(decoded);
  final sources = <Map<String, dynamic>>[root];
  if (root['body'] is Map) {
    sources.add(Map<String, dynamic>.from(root['body'] as Map));
  }
  if (root['data'] is Map) {
    sources.add(Map<String, dynamic>.from(root['data'] as Map));
  }
  final maps = _responseMaps(decoded);

  List<dynamic>? rawList;
  for (final source in sources) {
    final candidate = source['companyShareList'] ?? source['companyShares'];
    if (candidate is List) {
      rawList = candidate;
      break;
    }
  }
  if (rawList == null) {
    final message = _pickString(
      sources,
      const {'message', 'messagedesc', 'error'},
    );
    throw IpoApiException(
      message ??
          'CDSC result portal returned an unexpected response. Please retry.',
    );
  }

  final issues = <GuestIssue>[];
  for (final item in rawList) {
    if (item is! Map) continue;
    final map = Map<String, dynamic>.from(item);
    final list = <Map<String, dynamic>>[map];
    final id =
        _pickString(list, const {'id', 'companyshareid', 'companyid'}) ?? '';
    if (id.isEmpty) continue;
    issues.add(
      GuestIssue(
        id: id,
        name:
            _pickString(list, const {'name', 'companyname', 'company'}) ?? '',
        scrip: _pickString(list, const {'scrip', 'symbol', 'ticker'}) ?? '',
        resultAvailable:
            _pickBool(
              list,
              const {'isfileuploaded', 'resultavailable', 'uploaded'},
            ) ??
            false,
      ),
    );
  }

  return GuestResultSession(
    issues: issues,
    captchaIdentifier:
        _pickString(
          maps,
          const {'captchaidentifier', 'captchaid', 'identifier'},
        ) ??
        '',
    captchaData: _pickCaptchaData(maps),
  );
}

/// Parses the decoded `POST /result/captcha/reload` payload.
GuestCaptcha parseGuestCaptcha(dynamic decoded, {String fallbackIdentifier = ''}) {
  if (decoded is! Map) {
    throw const IpoApiException(
      'CDSC result portal returned an unexpected response. Please retry.',
    );
  }
  final maps = _responseMaps(decoded);
  final freshIdentifier =
      _pickString(maps, const {
        'captchaidentifier',
        'captchaid',
        'identifier',
      }) ??
      fallbackIdentifier;
  return GuestCaptcha(
    captchaIdentifier: freshIdentifier,
    captchaData: _pickCaptchaData(maps),
  );
}

/// Parses the decoded `POST /result/result/check` payload.
GuestResult parseGuestResult(dynamic decoded) {
  if (decoded is! Map) {
    throw const IpoApiException(
      'CDSC result portal returned an unexpected response. Please retry.',
    );
  }
  final maps = _responseMaps(decoded);
  final message = _pickString(maps, const {
    'message',
    'msg',
    'errormessage',
  });
  final messageDesc = _pickString(maps, const {
    'messagedesc',
    'description',
    'remarks',
  });
  final combinedMessage = (message ?? messageDesc)?.trim() ?? '';

  var kitta = _pickInt(maps, const {
    'allottedkitta',
    'allotedkitta',
    'allottedkittaqty',
    'allotedkittaqty',
    'receivedkitta',
    'allottedquantity',
  });
  // A quantity in free text only counts when the text itself says allotted, so
  // "Not allotted. Applied kitta: 10" is not read as 10 allotted kitta.
  if (kitta == null && _classifyAllotmentText(combinedMessage) == true) {
    final match = RegExp(
      r'(?:allot(?:t)?ed\s+quantity|kitta)\s*[:\-]?\s*(\d+)',
      caseSensitive: false,
    ).firstMatch(combinedMessage);
    if (match != null) kitta = int.tryParse(match.group(1)!);
  }
  final explicit = _pickBool(maps, const {
    'allotted',
    'isallotted',
    'alloted',
    'isalloted',
  });
  final status = _pickString(maps, const {
    'allottedstatus',
    'allotmentstatus',
    'statusname',
    'status',
    'resultstatus',
    'result',
  });

  bool? isAllotted;
  if (kitta != null) {
    isAllotted = kitta > 0;
  } else if (explicit != null) {
    isAllotted = explicit;
  } else if (status != null) {
    isAllotted = _classifyAllotmentText(status);
  }
  if (isAllotted == null && combinedMessage.isNotEmpty) {
    isAllotted = _classifyAllotmentText(combinedMessage);
  }

  return GuestResult(
    isAllotted: isAllotted,
    allottedKitta: kitta,
    message: message ?? messageDesc,
    rawMessage: messageDesc,
  );
}

/// Classifies an allotment status/message into allotted (true), not allotted
/// (false), or unknown (`null`).
///
/// Only wording that clearly states this BOID's own result counts. Anything
/// pending, future, negated in an unfamiliar way or error-like stays unknown,
/// because a wrong answer here is worse than no answer.
bool? _classifyAllotmentText(String text) {
  final words = text
      .toLowerCase()
      .replaceAll(RegExp(r"['\u2019]"), '')
      .replaceAll(RegExp(r'[^a-z]+'), ' ')
      .trim();
  if (words.isEmpty) return null;

  final unclear = RegExp(
    r'\b(yet|soon|will|would|shall|to be|if|whether|pending|awaiting|'
    r'processing|progress|invalid|error|failed|unavailable|'
    r'not (?:available|published|declared|completed?|found))\b',
  );
  if (unclear.hasMatch(words)) return null;

  final notAllotted = RegExp(
    r'\b(?:not ?|un ?)allott?ed\b|\bno (?:shares? )?allott?(?:ed|ment)\b',
  );
  if (notAllotted.hasMatch(words)) return false;

  // Any other negation ("have not been allotted") is not a known CDSC result.
  if (RegExp(r'\b(?:not|no|never|none|cannot|\w+nt been)\b').hasMatch(words)) {
    return null;
  }
  return RegExp(r'\ballott?ed\b').hasMatch(words) ? true : null;
}

List<Map<String, dynamic>> _responseMaps(dynamic decoded) {
  final maps = <Map<String, dynamic>>[];
  void add(dynamic node, int depth) {
    if (node is! Map || depth > 3) return;
    final map = Map<String, dynamic>.from(node);
    maps.add(map);
    for (final key in const [
      'body',
      'data',
      'captchaData',
      'captcha',
      'resultView',
      'companyShare',
      'result',
      'detail',
    ]) {
      final child = map[key];
      if (child is Map) add(child, depth + 1);
    }
  }

  add(decoded, 0);
  return maps;
}

String _normalizeKey(String key) =>
    key.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');

String? _pickString(List<Map<String, dynamic>> maps, Set<String> keys) {
  for (final map in maps) {
    for (final entry in map.entries) {
      if (!keys.contains(_normalizeKey(entry.key.toString()))) continue;
      final value = entry.value;
      if (value is String) {
        final trimmed = value.trim();
        if (trimmed.isNotEmpty && trimmed.toLowerCase() != 'null') {
          return trimmed;
        }
      } else if (value is num || value is bool) {
        return value.toString();
      }
    }
  }
  return null;
}

int? _pickInt(List<Map<String, dynamic>> maps, Set<String> keys) {
  for (final map in maps) {
    for (final entry in map.entries) {
      if (!keys.contains(_normalizeKey(entry.key.toString()))) continue;
      final value = entry.value;
      if (value is int) return value;
      if (value is num) return value.toInt();
      if (value is String) {
        final parsed = num.tryParse(value.trim());
        if (parsed != null) return parsed.toInt();
      }
    }
  }
  return null;
}

bool? _pickBool(List<Map<String, dynamic>> maps, Set<String> keys) {
  for (final map in maps) {
    for (final entry in map.entries) {
      if (!keys.contains(_normalizeKey(entry.key.toString()))) continue;
      final value = entry.value;
      if (value is bool) return value;
      if (value is num) return value != 0;
      if (value is String) {
        final lower = value.trim().toLowerCase();
        if (const {'true', '1', 'yes', 'y', 'allotted', 'alloted'}
            .contains(lower)) {
          return true;
        }
        if (const {'false', '0', 'no', 'n', 'not_allotted', 'not allotted'}
            .contains(lower)) {
          return false;
        }
      }
    }
  }
  return null;
}

String? _pickCaptchaData(List<Map<String, dynamic>> maps) {
  const keys = {
    'captchadata',
    'captcha',
    'image',
    'captchaimage',
    'captchabase64',
  };
  const nestedKeys = {
    'data',
    'image',
    'captcha',
    'captchadata',
    'base64',
    'src',
  };
  for (final map in maps) {
    for (final entry in map.entries) {
      if (!keys.contains(_normalizeKey(entry.key.toString()))) continue;
      final value = entry.value;
      if (value is String && value.trim().isNotEmpty) {
        return value.trim();
      }
      if (value is Map) {
        for (final nested in value.entries) {
          if (!nestedKeys.contains(
            _normalizeKey(nested.key.toString()),
          )) {
            continue;
          }
          final inner = nested.value;
          if (inner is String && inner.trim().isNotEmpty) {
            return inner.trim();
          }
        }
      }
    }
  }
  return null;
}

/// Clean-room client for CDSC's public `iporesult.cdsc.com.np` portal.
///
/// This is Tier 2 only: BOID-only guest checks and shared CDSC response
/// parsers. Bulk auto CAPTCHA checking uses `HeadlessCdscPortalClient` + ONNX
/// OCR; no MeroShare credentials are involved here.
class IpoResultService {
  static const String baseUrl = 'https://iporesult.cdsc.com.np';

  static const Map<String, String> _getHeaders = {
    'Accept': 'application/json',
    'User-Agent': 'myipo',
  };
  static const Map<String, String> _postHeaders = {
    'Accept': 'application/json',
    'Content-Type': 'application/json',
    'User-Agent': 'myipo',
  };

  static IpoResultService? _instance;
  static IpoResultService get instance => _instance ??= IpoResultService();

  final http.Client _client;
  final Duration timeout;

  IpoResultService({
    http.Client? client,
    this.timeout = const Duration(seconds: 20),
  }) : _client = client ?? http.Client();

  // ── Public API ────────────────────────────────────────────────────────────

  /// Fetches published issues and the initial CAPTCHA from
  /// `GET /result/companyShares/fileUploaded`.
  Future<GuestResultSession> fetchGuestIssues() async {
    final response = await _send(
      () => _client.get(
        Uri.parse('$baseUrl/result/companyShares/fileUploaded'),
        headers: _getHeaders,
      ),
    );
    final decoded = decodeCdscJson(_readBody(response));
    return parseGuestResultSession(decoded);
  }

  /// Refreshes the CAPTCHA image via `POST /result/captcha/reload`.
  Future<GuestCaptcha> reloadCaptcha({String? captchaIdentifier}) async {
    final payload = <String, dynamic>{};
    final identifier = captchaIdentifier?.trim() ?? '';
    if (identifier.isNotEmpty) {
      payload['captchaIdentifier'] = identifier;
    }
    final response = await _send(
      () => _client.post(
        Uri.parse('$baseUrl/result/captcha/reload'),
        headers: _postHeaders,
        body: jsonEncode(payload),
      ),
    );
    final decoded = decodeCdscJson(_readBody(response));
    return parseGuestCaptcha(decoded, fallbackIdentifier: identifier);
  }

  /// Checks allotment for one BOID via `POST /result/result/check`.
  ///
  /// The caller must supply the user-entered [userCaptcha] and the matching
  /// [captchaIdentifier] from the displayed CAPTCHA.
  Future<GuestResult> checkGuestResult({
    required String companyShareId,
    required String boid,
    required String userCaptcha,
    required String captchaIdentifier,
  }) async {
    final response = await _send(
      () => _client.post(
        Uri.parse('$baseUrl/result/result/check'),
        headers: _postHeaders,
        body: jsonEncode({
          'companyShareId': companyShareId,
          'boid': boid,
          'userCaptcha': userCaptcha,
          'captchaIdentifier': captchaIdentifier,
        }),
      ),
    );
    final decoded = decodeCdscJson(_readBody(response));
    return parseGuestResult(decoded);
  }

  // ── Networking helpers ────────────────────────────────────────────────────

  String _readBody(http.Response response) {
    try {
      return utf8.decode(response.bodyBytes, allowMalformed: true);
    } catch (_) {
      return response.body;
    }
  }

  Future<http.Response> _send(Future<http.Response> Function() send) async {
    http.Response response;
    try {
      response = await send().timeout(timeout);
    } on TimeoutException {
      throw const IpoApiException(
        'CDSC result portal timed out. Check your connection and retry.',
      );
    } on IpoApiException {
      rethrow;
    } on WafChallengeException {
      rethrow;
    } catch (_) {
      throw const IpoApiException(
        'Could not reach the CDSC result portal. Check your connection and retry.',
      );
    }

    final body = _readBody(response);
    if (isCdscWafBody(body)) {
      throw const WafChallengeException();
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw IpoApiException(_statusError(body, response.statusCode));
    }
    return response;
  }

  String _statusError(String body, int statusCode) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map) {
        final message = _pickString(
          _responseMaps(decoded),
          const {
            'message',
            'messagedesc',
            'error',
            'errormessage',
            'title',
          },
        );
        if (message != null && message.isNotEmpty) return message;
      }
    } catch (_) {
      // Fall through to generic message.
    }
    return 'CDSC result portal request failed ($statusCode). Please retry.';
  }

}

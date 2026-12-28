import 'dart:convert';

import '../services/cdsc_exceptions.dart';

/// Markers CDSC WAF/HTML block pages use instead of JSON API responses.
const List<String> cdscWafMarkers = [
  '<html',
  'tspd',
  'go.cdsc',
  'this request was blocked',
  'request rejected',
  'incident id',
];

/// Strong markers that are never part of a normal CDSC JSON payload.
const List<String> _cdscWafStrongMarkers = [
  '<html',
  'tspd',
  'go.cdsc',
  'incident id',
];

/// Returns true if [body] looks like a CDSC WAF/challenge HTML page.
///
/// Valid JSON is only treated as a WAF page when it contains a strong marker
/// (e.g. `tspd`), so normal API messages such as "Request rejected" are not
/// misclassified as a block page.
bool isCdscWafBody(String body) {
  final lower = body.toLowerCase();
  final trimmed = lower.trimLeft();
  final looksLikeJson = trimmed.startsWith('{') || trimmed.startsWith('[');
  final markers = looksLikeJson ? _cdscWafStrongMarkers : cdscWafMarkers;
  for (final marker in markers) {
    if (lower.contains(marker)) return true;
  }
  return false;
}

/// Decodes a CDSC/MeroShare JSON body, converting WAF HTML pages into a typed
/// [WafChallengeException] and malformed payloads into [IpoApiException].
dynamic decodeCdscJson(String body) {
  if (isCdscWafBody(body)) {
    throw const WafChallengeException();
  }
  try {
    return jsonDecode(body);
  } on FormatException {
    throw const IpoApiException(
      'MeroShare returned an unexpected response. Please retry.',
    );
  }
}

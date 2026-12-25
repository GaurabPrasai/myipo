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

/// Returns true if [body] looks like a CDSC WAF/challenge HTML page.
bool isCdscWafBody(String body) {
  final lower = body.toLowerCase();
  for (final marker in cdscWafMarkers) {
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

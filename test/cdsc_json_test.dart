import 'package:flutter_test/flutter_test.dart';
import 'package:myipo/services/cdsc_exceptions.dart';
import 'package:myipo/utils/cdsc_json.dart';

void main() {
  group('CDSC response parsing', () {
    test('detects WAF HTML pages', () {
      expect(isCdscWafBody('<html><body>Blocked</body></html>'), isTrue);
      expect(isCdscWafBody('{"tspd":"blocked"}'), isTrue);
      expect(isCdscWafBody('This request was blocked by CDSC'), isTrue);
      expect(isCdscWafBody('{"object":[]}'), isFalse);
    });

    test('throws WafChallengeException for WAF bodies', () {
      expect(
        () =>
            decodeCdscJson('<!DOCTYPE html><html><body>go.cdsc</body></html>'),
        throwsA(isA<WafChallengeException>()),
      );
    });

    test('throws IpoApiException for malformed JSON', () {
      expect(
        () => decodeCdscJson('not json at all'),
        throwsA(isA<IpoApiException>()),
      );
    });

    test('decodes valid JSON', () {
      expect(decodeCdscJson('{"object":[{"id":1}]}'), {
        'object': [
          {'id': 1},
        ],
      });
    });
  });
}

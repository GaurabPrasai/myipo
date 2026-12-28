import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:myipo/services/iporesult_service.dart';

IpoResultService _service(
  Future<http.Response> Function(http.Request request) handler,
) {
  return IpoResultService(client: MockClient(handler));
}

http.Response _json(Object body, {int status = 200}) => http.Response(
  jsonEncode(body),
  status,
  headers: const {'content-type': 'application/json; charset=utf-8'},
);

void main() {
  group('IpoResultService.fetchGuestIssues', () {
    test('parses company share list and nested captcha metadata', () async {
      final service = _service((request) async {
        expect(request.method, 'GET');
        expect(
          request.url.toString(),
          'https://iporesult.cdsc.com.np/result/companyShares/fileUploaded',
        );
        expect(request.headers['Accept'], 'application/json');
        return _json({
          'status': 200,
          'body': {
            'companyShareList': [
              {
                'id': 123,
                'name': 'Test Hydropower Ltd',
                'scrip': 'TEST',
                'isFileUploaded': true,
              },
              {
                'companyShareId': '456',
                'companyName': 'Second Finance',
                'symbol': 'SEC',
                'isFileUploaded': false,
              },
            ],
            'captchaIdentifier': 'cap-1',
            'captchaData': 'data:image/png;base64,QUJD',
          },
        });
      });

      final session = await service.fetchGuestIssues();

      expect(session.issues, hasLength(2));
      expect(session.issues.first.id, '123');
      expect(session.issues.first.name, 'Test Hydropower Ltd');
      expect(session.issues.first.scrip, 'TEST');
      expect(session.issues.first.resultAvailable, isTrue);
      expect(session.issues[1].id, '456');
      expect(session.issues[1].name, 'Second Finance');
      expect(session.issues[1].scrip, 'SEC');
      expect(session.issues[1].resultAvailable, isFalse);
      expect(session.captchaIdentifier, 'cap-1');
      expect(session.captchaData, 'data:image/png;base64,QUJD');
    });

    test('parses nested captchaData object from CDSC', () async {
      final service = _service((_) async {
        return _json({
          'status': 200,
          'body': {
            'companyShareList': [
              {'id': 7, 'name': 'Nested Issue', 'isFileUploaded': true},
            ],
            'captchaData': {
              'captcha': 'QUJDRA==',
              'captchaIdentifier': 'cap-nested',
            },
          },
        });
      });

      final session = await service.fetchGuestIssues();
      expect(session.captchaIdentifier, 'cap-nested');
      expect(session.captchaData, 'QUJDRA==');
    });

    test('reads root-level captcha keys and nested map captcha', () async {
      final service = _service((_) async {
        return _json({
          'captchaIdentifier': 'root-cap',
          'captcha': {'image': 'QUJDRA=='},
          'body': {
            'companyShareList': <Object>[],
          },
        });
      });

      final session = await service.fetchGuestIssues();
      expect(session.issues, isEmpty);
      expect(session.captchaIdentifier, 'root-cap');
      expect(session.captchaData, 'QUJDRA==');
    });
  });

  group('IpoResultService.reloadCaptcha', () {
    test('posts identifier and parses fresh captcha', () async {
      late Map<String, dynamic> sent;
      final service = _service((request) async {
        expect(request.method, 'POST');
        expect(
          request.url.toString(),
          'https://iporesult.cdsc.com.np/result/captcha/reload',
        );
        expect(request.headers['Content-Type'], 'application/json');
        sent = jsonDecode(request.body) as Map<String, dynamic>;
        return _json({
          'body': {
            'captcha': 'NEWCAPTCHA',
            'captchaIdentifier': 'cap-2',
          },
        });
      });

      final captcha = await service.reloadCaptcha(
        captchaIdentifier: 'cap-1',
      );

      expect(sent, {'captchaIdentifier': 'cap-1'});
      expect(captcha.captchaIdentifier, 'cap-2');
      expect(captcha.captchaData, 'NEWCAPTCHA');
    });

    test('omits identifier key when empty and parses data URI', () async {
      late Map<String, dynamic> sent;
      final service = _service((request) async {
        sent = jsonDecode(request.body) as Map<String, dynamic>;
        return _json({
          'captchaIdentifier': 'cap-3',
          'captchaData': 'data:image/png;base64,QUJD',
        });
      });

      final captcha = await service.reloadCaptcha();

      expect(sent, isEmpty);
      expect(captcha.captchaIdentifier, 'cap-3');
      expect(captcha.captchaData, 'data:image/png;base64,QUJD');
    });
  });

  group('IpoResultService.checkGuestResult', () {
    test('parses allottedKitta > 0 and sends only documented fields', () async {
      late Map<String, dynamic> sent;
      final service = _service((request) async {
        expect(request.method, 'POST');
        expect(
          request.url.toString(),
          'https://iporesult.cdsc.com.np/result/result/check',
        );
        sent = jsonDecode(request.body) as Map<String, dynamic>;
        return _json({
          'body': {'allottedKitta': 10, 'message': 'Allotted'},
        });
      });

      final result = await service.checkGuestResult(
        companyShareId: '123',
        boid: '1234567890123456',
        userCaptcha: 'abc12',
        captchaIdentifier: 'cap-1',
      );

      expect(sent, {
        'companyShareId': '123',
        'boid': '1234567890123456',
        'userCaptcha': 'abc12',
        'captchaIdentifier': 'cap-1',
      });
      expect(result.isAllotted, isTrue);
      expect(result.allottedKitta, 10);
      expect(result.message, 'Allotted');
    });

    test('handles allotedKitta spelling and string numbers', () async {
      final service = _service((_) async {
        return _json({
          'resultView': {'allotedKitta': '25'},
        });
      });

      final result = await service.checkGuestResult(
        companyShareId: '123',
        boid: '12345678',
        userCaptcha: 'abc12',
        captchaIdentifier: 'cap-1',
      );

      expect(result.isAllotted, isTrue);
      expect(result.allottedKitta, 25);
    });

    test('handles not allotted zero kitta and nested body shapes', () async {
      final service = _service((_) async {
        return _json({
          'status': 200,
          'body': {
            'resultView': {
              'companyShare': {'allottedKitta': 0},
              'message': 'Not allotted',
              'messageDesc': 'Better luck next time',
            },
          },
        });
      });

      final result = await service.checkGuestResult(
        companyShareId: '123',
        boid: '12345678',
        userCaptcha: 'abc12',
        captchaIdentifier: 'cap-1',
      );

      expect(result.isAllotted, isFalse);
      expect(result.allottedKitta, 0);
      expect(result.message, 'Not allotted');
      expect(result.rawMessage, 'Better luck next time');
    });

    test('parses MeroShare-style ALLOTED status spelling', () async {
      final service = _service((_) async {
        return _json({
          'body': {
            'statusName': 'ALLOTED',
          },
        });
      });

      final result = await service.checkGuestResult(
        companyShareId: '123',
        boid: '12345678',
        userCaptcha: 'abc12',
        captchaIdentifier: 'cap-1',
      );

      expect(result.isAllotted, isTrue);
      expect(result.allottedKitta, isNull);
    });

    test('parses CDSC message-only allotment responses', () async {
      var call = 0;
      final service = _service((_) async {
        call++;
        if (call == 1) {
          return _json({
            'success': true,
            'message': 'Congratulations! Alloted quantity : 10',
          });
        }
        if (call == 2) {
          return _json({
            'success': true,
            'message': 'Sorry, not alloted for the entered BOID.',
          });
        }
        return _json({
          'success': false,
          'message': 'Invalid Captcha Provided. Please try again ',
        });
      });

      final allotted = await service.checkGuestResult(
        companyShareId: '1',
        boid: '1234567890123456',
        userCaptcha: '12345',
        captchaIdentifier: 'cap-1',
      );
      expect(allotted.isAllotted, isTrue);
      expect(allotted.allottedKitta, 10);

      final notAllotted = await service.checkGuestResult(
        companyShareId: '1',
        boid: '1234567890123456',
        userCaptcha: '12345',
        captchaIdentifier: 'cap-1',
      );
      expect(notAllotted.isAllotted, isFalse);

      final invalidCaptcha = await service.checkGuestResult(
        companyShareId: '1',
        boid: '1234567890123456',
        userCaptcha: '00000',
        captchaIdentifier: 'cap-1',
      );
      expect(invalidCaptcha.isAllotted, isNull);
      expect(invalidCaptcha.displayMessage, contains('Invalid Captcha'));
    });

    test('classifies only clear allotment wording', () {
      const cases = <String, bool?>{
        'Congratulations! Alloted quantity : 10': true,
        'ALLOTTED': true,
        'Alloted quantity : 0': false,
        'Sorry, not alloted for the entered BOID.': false,
        'NOT_ALLOTED': false,
        'Not allotted. Applied kitta: 10': false,
        'Allotment result is not published yet.': null,
        'Allotment has not been completed for this issue.': null,
        'Shares have not been allotted for this issue.': null,
        "Shares haven't been allotted.": null,
        'Shares will be allotted soon.': null,
        'Sorry, the service is temporarily unavailable.': null,
        'Sorry, something went wrong.': null,
      };
      cases.forEach((message, expected) {
        final result = parseGuestResult({'success': true, 'message': message});
        expect(result.isAllotted, expected, reason: message);
      });
      expect(parseGuestResult({'success': true}).isAllotted, isNull);
    });

    test('does not treat pending allotment messages as allotted', () async {
      final service = _service((_) async {
        return _json({
          'success': true,
          'message': 'Allotment result is not published yet',
        });
      });

      final result = await service.checkGuestResult(
        companyShareId: '1',
        boid: '1234567890123456',
        userCaptcha: '12345',
        captchaIdentifier: 'cap-1',
      );
      expect(result.isAllotted, isNull);
      expect(result.displayMessage, 'Allotment result is not published yet');
    });

    test('handles explicit boolean and unknown status gracefully', () async {
      var call = 0;
      final service = _service((_) async {
        call++;
        if (call == 1) {
          return _json({
            'body': {'isAllotted': false},
          });
        }
        return _json({
          'body': {'message': 'Invalid CAPTCHA'},
        });
      });

      final notAllotted = await service.checkGuestResult(
        companyShareId: '123',
        boid: '12345678',
        userCaptcha: 'abc12',
        captchaIdentifier: 'cap-1',
      );
      expect(notAllotted.isAllotted, isFalse);

      final unknown = await service.checkGuestResult(
        companyShareId: '123',
        boid: '12345678',
        userCaptcha: 'wrong',
        captchaIdentifier: 'cap-1',
      );
      expect(unknown.isAllotted, isNull);
      expect(unknown.message, 'Invalid CAPTCHA');
    });

    test('non-200 JSON error throws IpoApiException with server message', () async {
      final service = _service((_) async {
        return _json({'message': 'Invalid CAPTCHA'}, status: 400);
      });

      expect(
        () => service.checkGuestResult(
          companyShareId: '123',
          boid: '12345678',
          userCaptcha: 'wrong',
          captchaIdentifier: 'cap-1',
        ),
        throwsA(
          isA<IpoApiException>().having(
            (e) => e.message,
            'message',
            contains('Invalid CAPTCHA'),
          ),
        ),
      );
    });

    test('non-200 plain error throws IpoApiException with status', () async {
      final service = _service((_) async {
        return http.Response('upstream failure', 500);
      });

      expect(
        () => service.reloadCaptcha(captchaIdentifier: 'cap-1'),
        throwsA(
          isA<IpoApiException>().having(
            (e) => e.message,
            'message',
            contains('500'),
          ),
        ),
      );
    });

    test('WAF HTML body throws WafChallengeException', () async {
      final service = _service((_) async {
        return http.Response(
          '<html><title>Request Rejected</title>'
          '<body>The requested URL was rejected. Incident ID: 123</body></html>',
          403,
        );
      });

      expect(
        () => service.fetchGuestIssues(),
        throwsA(isA<WafChallengeException>()),
      );
      expect(
        () => service.checkGuestResult(
          companyShareId: '123',
          boid: '12345678',
          userCaptcha: 'abc',
          captchaIdentifier: 'cap-1',
        ),
        throwsA(isA<WafChallengeException>()),
      );
    });

    test('malformed JSON throws IpoApiException', () async {
      final service = _service((_) async {
        return http.Response('not-json-at-all', 200);
      });

      expect(
        () => service.checkGuestResult(
          companyShareId: '123',
          boid: '12345678',
          userCaptcha: 'abc',
          captchaIdentifier: 'cap-1',
        ),
        throwsA(isA<IpoApiException>()),
      );
      expect(
        () => service.fetchGuestIssues(),
        throwsA(isA<IpoApiException>()),
      );
      expect(
        () => service.reloadCaptcha(captchaIdentifier: 'cap-1'),
        throwsA(isA<IpoApiException>()),
      );
    });
  });

  group('decodeCaptchaImage', () {
    test('decodes plain base64 with whitespace and missing padding', () {
      final bytes = Uint8List.fromList([
        0x89,
        0x50,
        0x4E,
        0x47,
        0x0D,
        0x0A,
        0x1A,
        0x0A,
        1,
        2,
        3,
      ]);
      final encoded = base64Encode(bytes);
      final unpadded = encoded.replaceAll('=', '');
      final chunked = unpadded.replaceAllMapped(
        RegExp(r'.{1,4}'),
        (m) => ' ${m[0]}\n',
      );

      expect(decodeCaptchaImage(encoded), bytes);
      expect(decodeCaptchaImage(unpadded), bytes);
      expect(decodeCaptchaImage(chunked), bytes);
    });

    test('strips data URI prefix and accepts url-safe alphabet', () {
      final bytes = Uint8List.fromList([0xFB, 0xEF, 0xFF, 0x00, 0x10]);
      final encoded = base64UrlEncode(bytes);
      final dataUri = 'data:image/png;base64,$encoded';

      expect(decodeCaptchaImage(dataUri), bytes);
      expect(decodeCaptchaImage('  "$dataUri"  '), bytes);
    });

    test('returns null for invalid or non-image payloads', () {
      expect(decodeCaptchaImage(null), isNull);
      expect(decodeCaptchaImage(''), isNull);
      expect(decodeCaptchaImage('   '), isNull);
      expect(decodeCaptchaImage('not base64 !!!'), isNull);
      expect(decodeCaptchaImage('A'), isNull); // length mod 4 == 1
      expect(
        decodeCaptchaImage('data:text/plain;base64,QUJD'),
        isNull,
      );
      expect(
        decodeCaptchaImage('data:image/svg+xml,<svg></svg>'),
        isNull,
      );
      final svg = base64Encode(utf8.encode('<svg xmlns="http://www.w3.org/2000/svg"/>'));
      expect(decodeCaptchaImage(svg), isNull);
    });
  });
}

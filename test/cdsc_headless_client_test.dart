import 'package:flutter_test/flutter_test.dart';
import 'package:myipo/services/cdsc_bulk_result_service.dart';
import 'package:myipo/services/iporesult_service.dart';

const _readyProbe = CdscPageProbe(
  url: 'https://iporesult.cdsc.com.np/',
  readyState: 'complete',
  title: 'CDSC Result Portal',
  hasApp: true,
  hasForm: true,
  hasCaptcha: true,
);

const _blockedProbe = CdscPageProbe(
  url: 'https://iporesult.cdsc.com.np/',
  readyState: 'complete',
  bodySnippet:
      'The requested URL was rejected. Please consult with your administrator. '
      'Your support ID is: 1234567890',
);

const _challengeProbe = CdscPageProbe(
  url: 'https://iporesult.cdsc.com.np/',
  readyState: 'complete',
  challenge: true,
);

const _loadingProbe = CdscPageProbe(
  url: 'https://iporesult.cdsc.com.np/',
  readyState: 'loading',
);

class _FakeTransport implements CdscHeadlessTransport {
  final List<Object> probeQueue;
  final CdscPageProbe tailProbe;
  final List<CdscFetchResponse> responseQueue;
  final CdscFetchResponse tailResponse;

  int loadCount = 0;
  int probeCount = 0;
  int requestCount = 0;
  int disposeCount = 0;
  final List<String> requestPaths = [];
  final List<String> requestMethods = [];

  _FakeTransport({
    this.probeQueue = const [],
    this.tailProbe = _readyProbe,
    this.responseQueue = const [],
    this.tailResponse = const CdscFetchResponse(
      status: 200,
      body: '{"object":[]}',
    ),
  });

  @override
  Future<void> loadPortal() async {
    loadCount++;
  }

  @override
  Future<CdscPageProbe> probe() async {
    probeCount++;
    if (probeQueue.isNotEmpty) {
      final next = probeQueue.removeAt(0);
      if (next is CdscPageProbe) return next;
      throw next;
    }
    return tailProbe;
  }

  @override
  Future<CdscFetchResponse> request(
    String path, {
    String method = 'GET',
    Map<String, dynamic>? payload,
  }) async {
    requestCount++;
    requestPaths.add(path);
    requestMethods.add(method);
    if (responseQueue.isNotEmpty) {
      return responseQueue.removeAt(0);
    }
    return tailResponse;
  }

  @override
  Future<void> dispose() async {
    disposeCount++;
  }
}

HeadlessCdscPortalClient _client(
  _FakeTransport transport, {
  int maxWafRetries = 2,
  Duration timeout = const Duration(milliseconds: 80),
}) {
  return HeadlessCdscPortalClient(
    transportFactory: () => transport,
    timeout: timeout,
    retryDelay: Duration.zero,
    probeInterval: Duration.zero,
    challengeGrace: Duration.zero,
    maxWafRetries: maxWafRetries,
    sleep: (_) async {},
  );
}

const _validIssuesBody =
    '{"companyShareList":[{"id":42,"name":"Test Hydro",'
    '"scrip":"TEST","isFileUploaded":true}],'
    '"captchaIdentifier":"cap-1","captchaData":"QUJD"}';

void main() {
  group('CdscPageProbe', () {
    test('detects WAF block page from title or body text', () {
      expect(
        const CdscPageProbe(
          readyState: 'complete',
          title: 'Request Rejected',
        ).isBlocked,
        isTrue,
      );
      expect(_blockedProbe.isBlocked, isTrue);
      expect(_blockedProbe.isReady, isFalse);
      expect(
        const CdscPageProbe(
          readyState: 'complete',
          bodySnippet: 'Access denied. Support ID: 99',
        ).isBlocked,
        isTrue,
      );
      expect(
        const CdscPageProbe(
          readyState: 'complete',
          url: 'https://iporesult.cdsc.com.np/rejected',
        ).isBlocked,
        isTrue,
      );
    });

    test('requires complete page and captcha or rendered portal shell', () {
      expect(_readyProbe.isReady, isTrue);
      expect(_loadingProbe.isReady, isFalse);
      expect(_loadingProbe.isPortalShellReady, isFalse);
      expect(
        const CdscPageProbe(
          readyState: 'complete',
          hasApp: true,
          hasForm: true,
        ).isPortalShellReady,
        isTrue,
      );
      expect(_challengeProbe.isReady, isFalse);
      expect(_challengeProbe.isPortalShellReady, isFalse);
    });
  });

  group('injected portal scripts', () {
    test('probe script reports WAF, challenge, and Angular readiness', () {
      final script = buildPortalProbeScript('Bridge', 'req-1');
      expect(script, contains('Bridge.postMessage'));
      expect(script, contains('app-root'));
      expect(script, contains('TSBrPFrame'));
      expect(script, contains('img[alt="captcha"]'));
      expect(script, contains('request rejected'));
      expect(script, contains('readyState'));
      expect(script, contains('hasCaptcha'));
    });

    test('fetch script uses browser-like headers and credentials', () {
      final script = buildPortalFetchScript(
        bridgeName: 'Bridge',
        id: 'req-2',
        path: '/result/result/check',
        method: 'POST',
        payload: const {'boid': '1301000000000001', 'userCaptcha': '12345'},
      );
      expect(script, contains("credentials: 'include'"));
      expect(script, contains("'Accept': 'application/json, text/plain, */*'"));
      expect(
        script,
        contains("headers['Content-Type'] = 'application/json; charset=UTF-8'"),
      );
      expect(script, contains('"POST"'));
      expect(script, contains('1301000000000001'));
      expect(script, contains(r'{\"boid\"'));
    });

    test('mobile Chrome UA does not advertise Android WebView', () {
      expect(
        HeadlessCdscPortalClient.mobileChromeUserAgent,
        contains('Chrome/'),
      );
      expect(
        HeadlessCdscPortalClient.mobileChromeUserAgent,
        isNot(contains(' wv')),
      );
    });
  });

  group('HeadlessCdscPortalClient readiness', () {
    test(
      'open waits through transient probe errors until CAPTCHA is ready',
      () async {
        final transport = _FakeTransport(
          probeQueue: [
            const IpoApiException('context resetting'),
            _loadingProbe,
            _readyProbe,
          ],
        );
        final client = _client(transport);

        await client.open();

        expect(transport.loadCount, 1);
        expect(transport.probeCount, 3);
        await client.dispose();
        expect(transport.disposeCount, 1);
      },
    );

    test(
      'open reloads the portal after a WAF block page and succeeds',
      () async {
        final transport = _FakeTransport(
          probeQueue: [_blockedProbe, _readyProbe],
        );
        final client = _client(transport);

        await client.open();

        expect(transport.loadCount, 2);
        expect(transport.probeCount, 2);
        await client.dispose();
      },
    );

    test(
      'open throws WafChallengeException after repeated WAF blocks',
      () async {
        final transport = _FakeTransport(tailProbe: _blockedProbe);
        final client = _client(transport, maxWafRetries: 1);

        await expectLater(
          client.open(),
          throwsA(
            isA<WafChallengeException>().having(
              (e) => e.message,
              'message',
              contains('403/WAF'),
            ),
          ),
        );
        expect(transport.loadCount, 2);
        expect(transport.disposeCount, 1);
      },
    );

    test(
      'open retries after unresolved F5 challenge then fails clearly',
      () async {
        final transport = _FakeTransport(tailProbe: _challengeProbe);
        final client = _client(transport, maxWafRetries: 1);

        await expectLater(
          client.open(),
          throwsA(
            isA<WafChallengeException>().having(
              (e) => e.message,
              'message',
              contains('security check'),
            ),
          ),
        );
        expect(transport.loadCount, 2);
      },
    );

    test(
      'open throws IpoApiException when portal never finishes loading',
      () async {
        final transport = _FakeTransport(tailProbe: _loadingProbe);
        final client = _client(transport);

        await expectLater(
          client.open(),
          throwsA(
            isA<IpoApiException>().having(
              (e) => e.message,
              'message',
              contains('did not finish loading'),
            ),
          ),
        );
        expect(transport.loadCount, 1);
      },
    );

    test(
      'portal shell without captcha becomes ready after stable probes',
      () async {
        const shellProbe = CdscPageProbe(
          readyState: 'complete',
          hasApp: true,
          hasForm: true,
        );
        final transport = _FakeTransport(tailProbe: shellProbe);
        final client = _client(transport);

        await client.open();

        expect(transport.probeCount, 4);
        expect(transport.loadCount, 1);
        await client.dispose();
      },
    );
  });

  group('HeadlessCdscPortalClient WAF recovery', () {
    test('retries a 403 fetch after reloading the portal session', () async {
      final transport = _FakeTransport(
        responseQueue: [
          const CdscFetchResponse(
            status: 403,
            body: '<html><body>Request Rejected</body></html>',
          ),
          const CdscFetchResponse(status: 200, body: _validIssuesBody),
        ],
      );
      final client = _client(transport);

      final session = await client.fetchGuestIssues();

      expect(session.issues.single.id, '42');
      expect(session.captchaIdentifier, 'cap-1');
      expect(transport.loadCount, 2);
      expect(transport.requestCount, 2);
      expect(
        transport.requestPaths.first,
        '/result/companyShares/fileUploaded',
      );
      await client.dispose();
    });

    test('retries a WAF HTML page returned with HTTP 200', () async {
      final transport = _FakeTransport(
        responseQueue: [
          const CdscFetchResponse(
            status: 200,
            body:
                '<html><body>The requested URL was rejected.'
                ' Support ID: 1</body></html>',
          ),
          const CdscFetchResponse(status: 200, body: _validIssuesBody),
        ],
      );
      final client = _client(transport);

      final session = await client.fetchGuestIssues();

      expect(session.issues, hasLength(1));
      expect(transport.loadCount, 2);
      expect(transport.requestCount, 2);
      await client.dispose();
    });

    test('persistent 403 throws actionable WafChallengeException', () async {
      final transport = _FakeTransport(
        tailResponse: const CdscFetchResponse(
          status: 403,
          body: 'Request Rejected',
        ),
      );
      final client = _client(transport, maxWafRetries: 1);

      await expectLater(
        client.fetchGuestIssues(),
        throwsA(isA<WafChallengeException>()),
      );
      // Initial open + one recovery reload; 2 total fetch attempts.
      expect(transport.loadCount, 2);
      expect(transport.requestCount, 2);
      await client.dispose();
    });

    test(
      'invalid captcha JSON error is returned, not treated as WAF',
      () async {
        final transport = _FakeTransport(
          tailResponse: const CdscFetchResponse(
            status: 400,
            body: '{"message":"Request rejected"}',
          ),
        );
        final client = _client(transport);

        final result = await client.checkGuestResult(
          companyShareId: '42',
          boid: '1301000000000001',
          userCaptcha: '12345',
          captchaIdentifier: 'cap-1',
        );

        expect(result.message, 'Request rejected');
        expect(transport.loadCount, 1);
        expect(transport.requestCount, 1);
        await client.dispose();
      },
    );

    test('reloadCaptcha posts JSON payload through the page bridge', () async {
      final transport = _FakeTransport(
        tailResponse: const CdscFetchResponse(
          status: 200,
          body: '{"captchaIdentifier":"cap-2","captcha":"QUJD"}',
        ),
      );
      final client = _client(transport);

      final captcha = await client.reloadCaptcha(captchaIdentifier: 'cap-1');

      expect(captcha.captchaIdentifier, 'cap-2');
      expect(captcha.captchaData, 'QUJD');
      expect(transport.requestPaths, ['/result/captcha/reload']);
      expect(transport.requestMethods, ['POST']);
      await client.dispose();
    });
  });
}

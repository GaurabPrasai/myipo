import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:myipo/services/captcha_ocr_service.dart';
import 'package:myipo/services/cdsc_bulk_result_service.dart';
import 'package:myipo/services/iporesult_service.dart';

class _FakePortalClient implements CdscPortalClient {
  final List<GuestIssue> issues;
  final Map<String, GuestResult> resultsByBoid;
  final List<Map<String, String>> checkRequests = [];
  final List<String?> reloadIdentifiers = [];
  int reloadCount = 0;
  bool opened = false;
  bool disposed = false;

  _FakePortalClient({
    this.issues = const [
      GuestIssue(id: '42', name: 'Test Hydro', scrip: 'TEST'),
    ],
    this.resultsByBoid = const {},
  });

  @override
  Future<void> open() async {
    opened = true;
  }

  @override
  Future<GuestResultSession> fetchGuestIssues() async => GuestResultSession(
    issues: issues,
    captchaIdentifier: 'cap-initial',
    captchaData: 'QUJD',
  );

  @override
  Future<GuestCaptcha> reloadCaptcha({String? captchaIdentifier}) async {
    reloadCount++;
    reloadIdentifiers.add(captchaIdentifier);
    return GuestCaptcha(
      captchaIdentifier: 'cap-$reloadCount',
      captchaData: 'QUJD',
    );
  }

  @override
  Future<GuestResult> checkGuestResult({
    required String companyShareId,
    required String boid,
    required String userCaptcha,
    required String captchaIdentifier,
  }) async {
    checkRequests.add({
      'companyShareId': companyShareId,
      'boid': boid,
      'userCaptcha': userCaptcha,
      'captchaIdentifier': captchaIdentifier,
    });
    return resultsByBoid[boid] ??
        const GuestResult(isAllotted: true, allottedKitta: 10);
  }

  @override
  Future<void> dispose() async {
    disposed = true;
  }
}

class _FakeOcrEngine implements CaptchaOcrEngine {
  final List<Object> readings;
  int calls = 0;
  bool disposed = false;

  _FakeOcrEngine(this.readings);

  @override
  Future<CaptchaOcrResult> recognize(Uint8List imageBytes) async {
    final reading = readings[calls++ % readings.length];
    if (reading is CaptchaOcrException) throw reading;
    return CaptchaOcrResult(text: reading as String, confidence: 0.9);
  }

  @override
  Future<void> dispose() async {
    disposed = true;
  }
}

void main() {
  test('checkBulk uses initial captcha, reloads for next BOID, and paces', () async {
    final client = _FakePortalClient();
    final ocr = _FakeOcrEngine(['abc', 'xyz']);
    final sleeps = <Duration>[];
    final runner = CdscBulkResultRunner(
      client: client,
      ocr: ocr,
      pacing: const Duration(milliseconds: 500),
      pacingJitterMs: 0,
      retryDelay: Duration.zero,
      sleep: (duration) async => sleeps.add(duration),
    );

    final issues = await runner.loadIssues();
    expect(issues.single.id, '42');
    expect(client.opened, isTrue);

    final results = await runner.checkBulk(
      companyShareId: '42',
      targets: const [
        BulkBoidTarget(id: 'a', label: 'A', boid: '1301000000000001'),
        BulkBoidTarget(id: 'b', label: 'B', boid: '1301000000000002'),
      ],
    );

    expect(results, hasLength(2));
    expect(results.every((r) => r.isAllotted), isTrue);
    expect(client.reloadCount, 1);
    expect(client.checkRequests[0]['userCaptcha'], 'abc');
    expect(client.checkRequests[0]['captchaIdentifier'], 'cap-initial');
    expect(client.checkRequests[1]['userCaptcha'], 'xyz');
    expect(client.checkRequests[1]['captchaIdentifier'], 'cap-1');
    expect(client.checkRequests[0]['boid'], '1301000000000001');
    expect(client.checkRequests[1]['boid'], '1301000000000002');
    expect(sleeps, [const Duration(milliseconds: 500)]);
  });

  test('retries OCR and invalid captcha with a fresh image', () async {
    final client = _FakePortalClient(
      resultsByBoid: const {
        '1301000000000001': GuestResult(
          isAllotted: true,
          allottedKitta: 10,
        ),
      },
    );
    // First check returns invalid captcha, second succeeds.
    var call = 0;
    final retryClient = _FakePortalClient(
      resultsByBoid: const {
        '1301000000000001': GuestResult(isAllotted: true, allottedKitta: 10),
      },
    );
    // Wrap check to return invalid captcha on the first request.
    final clientWithReject = _RejectOnceClient(retryClient, () => call++ == 0);
    final ocr = _FakeOcrEngine([
      const CaptchaOcrException('OCR failed'),
      'bad1',
      'good2',
    ]);
    final runner = CdscBulkResultRunner(
      client: clientWithReject,
      ocr: ocr,
      maxCaptchaAttempts: 3,
      pacing: Duration.zero,
      pacingJitterMs: 0,
      retryDelay: Duration.zero,
      sleep: (_) async {},
    );

    final results = await runner.checkBulk(
      companyShareId: '42',
      targets: const [
        BulkBoidTarget(label: 'A', boid: '1301000000000001'),
      ],
    );

    expect(results.single.isAllotted, isTrue);
    expect(results.single.allottedKitta, 10);
    expect(results.single.attempts, 3);
    expect(ocr.calls, 3);
    expect(clientWithReject.reloadCount, 2);
    expect(clientWithReject.checkRequests, hasLength(2));
    expect(clientWithReject.checkRequests[0]['userCaptcha'], 'bad1');
    expect(clientWithReject.checkRequests[1]['userCaptcha'], 'good2');
    expect(client, isNotNull);
  });

  test('returns error result when all captcha attempts fail', () async {
    final client = _RejectAllClient('Invalid CAPTCHA');
    final ocr = _FakeOcrEngine(['wrong']);
    final runner = CdscBulkResultRunner(
      client: client,
      ocr: ocr,
      maxCaptchaAttempts: 2,
      pacing: Duration.zero,
      pacingJitterMs: 0,
      retryDelay: Duration.zero,
      sleep: (_) async {},
    );

    final results = await runner.checkBulk(
      companyShareId: '42',
      targets: const [
        BulkBoidTarget(label: 'A', boid: '1301000000000001'),
      ],
    );

    expect(results.single.hasError, isTrue);
    expect(results.single.error, contains('Invalid CAPTCHA'));
    expect(results.single.attempts, 2);
    expect(client.reloadCount, 1);
  });

  test('stops when cancelled before next target', () async {
    final client = _FakePortalClient();
    final ocr = _FakeOcrEngine(['ok']);
    final runner = CdscBulkResultRunner(
      client: client,
      ocr: ocr,
      pacing: Duration.zero,
      pacingJitterMs: 0,
      retryDelay: Duration.zero,
      sleep: (_) async {},
    );
    var completed = 0;
    final results = await runner.checkBulk(
      companyShareId: '42',
      targets: const [
        BulkBoidTarget(label: 'A', boid: '1301000000000001'),
        BulkBoidTarget(label: 'B', boid: '1301000000000002'),
      ],
      onResult: (_, _, __) => completed++,
      isCancelled: () => completed >= 1,
    );
    expect(results, hasLength(1));
    expect(client.checkRequests, hasLength(1));
  });
}

class _RejectOnceClient extends _FakePortalClient {
  _RejectOnceClient(this.inner, this.shouldReject);
  final _FakePortalClient inner;
  final bool Function() shouldReject;

  @override
  Future<void> open() => inner.open();

  @override
  Future<GuestResultSession> fetchGuestIssues() => inner.fetchGuestIssues();

  @override
  Future<GuestCaptcha> reloadCaptcha({String? captchaIdentifier}) =>
      inner.reloadCaptcha(captchaIdentifier: captchaIdentifier);

  @override
  Future<GuestResult> checkGuestResult({
    required String companyShareId,
    required String boid,
    required String userCaptcha,
    required String captchaIdentifier,
  }) async {
    if (shouldReject()) {
      inner.checkRequests.add({
        'companyShareId': companyShareId,
        'boid': boid,
        'userCaptcha': userCaptcha,
        'captchaIdentifier': captchaIdentifier,
      });
      return const GuestResult(message: 'Invalid CAPTCHA');
    }
    return inner.checkGuestResult(
      companyShareId: companyShareId,
      boid: boid,
      userCaptcha: userCaptcha,
      captchaIdentifier: captchaIdentifier,
    );
  }

  @override
  Future<void> dispose() => inner.dispose();

  int get reloadCount => inner.reloadCount;

  List<Map<String, String>> get checkRequests => inner.checkRequests;
}

class _RejectAllClient implements CdscPortalClient {
  _RejectAllClient(this.message);
  final String message;
  int reloadCount = 0;

  @override
  Future<void> open() async {}

  @override
  Future<GuestResultSession> fetchGuestIssues() async => const GuestResultSession(
    issues: [GuestIssue(id: '42', name: 'Test', scrip: 'TEST')],
    captchaIdentifier: 'cap-0',
    captchaData: 'QUJD',
  );

  @override
  Future<GuestCaptcha> reloadCaptcha({String? captchaIdentifier}) async {
    reloadCount++;
    return GuestCaptcha(
      captchaIdentifier: 'cap-$reloadCount',
      captchaData: 'QUJD',
    );
  }

  @override
  Future<GuestResult> checkGuestResult({
    required String companyShareId,
    required String boid,
    required String userCaptcha,
    required String captchaIdentifier,
  }) async => GuestResult(message: message);

  @override
  Future<void> dispose() async {}
}

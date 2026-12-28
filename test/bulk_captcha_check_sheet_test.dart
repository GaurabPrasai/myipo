import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myipo/services/captcha_ocr_service.dart';
import 'package:myipo/services/cdsc_bulk_result_service.dart';
import 'package:myipo/services/iporesult_service.dart';
import 'package:myipo/theme/app_theme.dart';
import 'package:myipo/widgets/bulk_captcha_check_sheet.dart';
import 'package:myipo/widgets/shared_widgets.dart';

class _FakePortal implements CdscPortalClient {
  int checkCalls = 0;

  @override
  Future<void> open() async {}

  @override
  Future<GuestResultSession> fetchGuestIssues() async => const GuestResultSession(
    issues: [GuestIssue(id: '42', name: 'Test Hydro', scrip: 'TEST')],
    captchaIdentifier: 'cap-1',
    captchaData: 'QUJD',
  );

  @override
  Future<GuestCaptcha> reloadCaptcha({String? captchaIdentifier}) async =>
      const GuestCaptcha(captchaIdentifier: 'cap-2', captchaData: 'QUJD');

  @override
  Future<GuestResult> checkGuestResult({
    required String companyShareId,
    required String boid,
    required String userCaptcha,
    required String captchaIdentifier,
  }) async {
    checkCalls++;
    return const GuestResult(isAllotted: true, allottedKitta: 10);
  }

  @override
  Future<void> dispose() async {}
}

class _BlockingPortal extends _FakePortal {
  final Completer<GuestResult> gate = Completer<GuestResult>();

  @override
  Future<GuestResult> checkGuestResult({
    required String companyShareId,
    required String boid,
    required String userCaptcha,
    required String captchaIdentifier,
  }) async {
    checkCalls++;
    return gate.future;
  }
}

class _TwoSimilarIssuesPortal extends _FakePortal {
  final List<String> checked = [];

  @override
  Future<GuestResultSession> fetchGuestIssues() async => const GuestResultSession(
    issues: [
      GuestIssue(id: '1', name: 'Himal Hydro', scrip: 'HH'),
      GuestIssue(id: '2', name: 'Upper Himal Hydro', scrip: 'UHH'),
    ],
    captchaIdentifier: 'cap-1',
    captchaData: 'QUJD',
  );

  @override
  Future<GuestResult> checkGuestResult({
    required String companyShareId,
    required String boid,
    required String userCaptcha,
    required String captchaIdentifier,
  }) async {
    checked.add(companyShareId);
    return const GuestResult();
  }
}

class _FakeOcr implements CaptchaOcrEngine {
  @override
  Future<CaptchaOcrResult> recognize(Uint8List imageBytes) async =>
      const CaptchaOcrResult(text: '12345', confidence: 0.95);

  @override
  Future<void> dispose() async {}
}

Widget _app(Widget child) => MaterialApp(
  theme: AppTheme.light,
  home: Scaffold(body: child),
);

void main() {
  testWidgets('BulkCaptchaCheckSheet loads issues and runs auto check', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        BulkCaptchaCheckSheet(
          targets: const [
            BulkBoidTarget(
              id: 'g1',
              label: 'Test BOID',
              boid: '1301000000000001',
            ),
          ],
          preferredIssueLabel: 'Test Hydro',
          ocrEngine: _FakeOcr(),
          portalClient: _FakePortal(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Auto CAPTCHA Check'), findsOneWidget);
    expect(find.text('Auto Check 1 BOID'), findsOneWidget);
    expect(find.text('Test BOID'), findsOneWidget);
    expect(find.text('1301••••0001'), findsOneWidget);

    await tester.tap(find.text('Auto Check 1 BOID'));
    await tester.pumpAndSettle();

    expect(find.text('10 kitta'), findsOneWidget);
    expect(find.textContaining('1 checked · 1 allotted'), findsOneWidget);
  });

  testWidgets('does not silently select the first issue on mismatch', (
    tester,
  ) async {
    final portal = _FakePortal();
    await tester.pumpWidget(
      _app(
        BulkCaptchaCheckSheet(
          targets: const [
            BulkBoidTarget(
              id: 'g1',
              label: 'Test BOID',
              boid: '1301000000000001',
            ),
          ],
          preferredIssueLabel: 'Missing IPO Ltd',
          ocrEngine: _FakeOcr(),
          portalClient: portal,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('Could not find an exact match'), findsOneWidget);
    final button = tester.widget<ElevatedButton>(
      find.widgetWithText(ElevatedButton, 'Auto Check 1 BOID'),
    );
    expect(button.onPressed, isNull);
    expect(portal.checkCalls, 0);
  });

  for (final (label, expected) in const [
    ('Upper Himal Hydro', '2'),
    ('Upper Himal Hydro (UHH)', '2'),
    ('UHH', '2'),
    ('Himal Hydro', '1'),
    ('Himal', null),
    ('Lower Upper Himal Hydro', null),
  ]) {
    testWidgets('company match for "$label" is ${expected ?? 'left to user'}', (
      tester,
    ) async {
      final portal = _TwoSimilarIssuesPortal();
      await tester.pumpWidget(
        _app(
          BulkCaptchaCheckSheet(
            targets: const [
              BulkBoidTarget(label: 'Test BOID', boid: '1301000000000001'),
            ],
            preferredIssueLabel: label,
            ocrEngine: _FakeOcr(),
            portalClient: portal,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Auto Check 1 BOID'), warnIfMissed: false);
      await tester.pumpAndSettle();

      expect(portal.checked, expected == null ? isEmpty : [expected]);
      if (expected != null) {
        // The fake reply is empty: it must show as an error, not a result.
        expect(find.text('Error'), findsOneWidget);
        expect(find.text('Not allotted'), findsNothing);
        expect(find.textContaining('1 errors'), findsOneWidget);
      }
    });
  }

  testWidgets('spinner stays on the selected BOID after unticking earlier rows', (
    tester,
  ) async {
    final portal = _BlockingPortal();
    final runner = CdscBulkResultRunner(
      client: portal,
      ocr: _FakeOcr(),
      pacing: Duration.zero,
      pacingJitterMs: 0,
      retryDelay: Duration.zero,
      sleep: (_) async {},
    );
    await tester.pumpWidget(
      _app(
        BulkCaptchaCheckSheet(
          targets: const [
            BulkBoidTarget(
              id: 'g1',
              label: 'First BOID',
              boid: '1301000000000001',
            ),
            BulkBoidTarget(
              id: 'g2',
              label: 'Second BOID',
              boid: '1301000000000002',
            ),
          ],
          preferredIssueLabel: 'Test Hydro',
          runner: runner,
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Untick the first BOID; only the second should run.
    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey('bulk-target-0')),
        matching: find.byType(Checkbox),
      ),
    );
    await tester.pump();
    await tester.tap(find.text('Auto Check 1 BOID'));
    await tester.pump();

    final firstTile = find.byKey(const ValueKey('bulk-target-0'));
    final secondTile = find.byKey(const ValueKey('bulk-target-1'));
    expect(
      find.descendant(of: secondTile, matching: find.byType(AppSpinner)),
      findsOneWidget,
    );
    expect(
      find.descendant(of: firstTile, matching: find.byType(AppSpinner)),
      findsNothing,
    );

    portal.gate.complete(
      const GuestResult(isAllotted: true, allottedKitta: 10),
    );
    await tester.pumpAndSettle();
    expect(find.text('10 kitta'), findsOneWidget);
  });
}

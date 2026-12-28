import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myipo/services/captcha_ocr_service.dart';
import 'package:myipo/services/cdsc_bulk_result_service.dart';
import 'package:myipo/services/iporesult_service.dart';
import 'package:myipo/theme/app_theme.dart';
import 'package:myipo/widgets/auto_result_check_panel.dart';
import 'package:myipo/widgets/shared_widgets.dart';

class _FakePortal implements CdscPortalClient {
  int openCalls = 0;
  int fetchCalls = 0;
  int checkCalls = 0;
  final List<String> checkedBoids = [];
  final List<String> checkedCompanyIds = [];

  @override
  Future<void> open() async {
    openCalls++;
  }

  @override
  Future<GuestResultSession> fetchGuestIssues() async {
    fetchCalls++;
    return const GuestResultSession(
      issues: [GuestIssue(id: '42', name: 'Test Hydro', scrip: 'TEST')],
      captchaIdentifier: 'cap-1',
      captchaData: 'QUJD',
    );
  }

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
    checkedBoids.add(boid);
    checkedCompanyIds.add(companyShareId);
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
    checkedBoids.add(boid);
    checkedCompanyIds.add(companyShareId);
    return gate.future;
  }
}

class _TwoSimilarIssuesPortal extends _FakePortal {
  final bool returnEmpty;

  _TwoSimilarIssuesPortal({this.returnEmpty = true});

  @override
  Future<GuestResultSession> fetchGuestIssues() async {
    fetchCalls++;
    return const GuestResultSession(
      issues: [
        GuestIssue(id: '1', name: 'Himal Hydro', scrip: 'HH'),
        GuestIssue(id: '2', name: 'Upper Himal Hydro', scrip: 'UHH'),
      ],
      captchaIdentifier: 'cap-1',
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
    checkCalls++;
    checkedBoids.add(boid);
    checkedCompanyIds.add(companyShareId);
    if (returnEmpty) return const GuestResult();
    return const GuestResult(isAllotted: true, allottedKitta: 10);
  }
}

class _FlakyLoadPortal extends _FakePortal {
  int failCount;

  _FlakyLoadPortal({this.failCount = 1});

  @override
  Future<GuestResultSession> fetchGuestIssues() async {
    fetchCalls++;
    if (fetchCalls <= failCount) {
      throw const IpoApiException(
        'Could not open CDSC result portal in the headless WebView.',
      );
    }
    return const GuestResultSession(
      issues: [GuestIssue(id: '42', name: 'Test Hydro', scrip: 'TEST')],
      captchaIdentifier: 'cap-1',
      captchaData: 'QUJD',
    );
  }
}

class _PartialFailurePortal extends _FakePortal {
  final String failingBoid;
  bool failOnce;

  _PartialFailurePortal({required this.failingBoid, this.failOnce = true});

  @override
  Future<GuestResult> checkGuestResult({
    required String companyShareId,
    required String boid,
    required String userCaptcha,
    required String captchaIdentifier,
  }) async {
    checkCalls++;
    checkedBoids.add(boid);
    checkedCompanyIds.add(companyShareId);
    if (boid == failingBoid && failOnce) {
      failOnce = false;
      return const GuestResult();
    }
    if (boid == failingBoid) {
      return const GuestResult(isAllotted: false);
    }
    return const GuestResult(isAllotted: true, allottedKitta: 10);
  }
}

class _BlockingTwoIssuesPortal extends _TwoSimilarIssuesPortal {
  final Completer<GuestResult> gate = Completer<GuestResult>();

  _BlockingTwoIssuesPortal() : super(returnEmpty: false);

  @override
  Future<GuestResult> checkGuestResult({
    required String companyShareId,
    required String boid,
    required String userCaptcha,
    required String captchaIdentifier,
  }) async {
    checkCalls++;
    checkedBoids.add(boid);
    checkedCompanyIds.add(companyShareId);
    return gate.future;
  }
}

class _FakeOcr implements CaptchaOcrEngine {
  @override
  Future<CaptchaOcrResult> recognize(Uint8List imageBytes) async =>
      const CaptchaOcrResult(text: '12345', confidence: 0.95);

  @override
  Future<void> dispose() async {}
}

CdscBulkResultRunner _fastRunner(CdscPortalClient portal) =>
    CdscBulkResultRunner(
      client: portal,
      ocr: _FakeOcr(),
      pacing: Duration.zero,
      pacingJitterMs: 0,
      retryDelay: Duration.zero,
      sleep: (_) async {},
    );

Widget _app(
  Widget child, {
  ThemeData? theme,
  double textScale = 1.0,
}) => MaterialApp(
  theme: theme ?? AppTheme.light,
  builder: (context, home) => MediaQuery(
    data: MediaQuery.of(context).copyWith(
      textScaler: TextScaler.linear(textScale),
    ),
    child: home!,
  ),
  home: Scaffold(body: child),
);

void main() {
  testWidgets(
    'exact preferred match auto-starts once and full success does not offer Check manually',
    (tester) async {
      final portal = _FakePortal();
      final panelKey = GlobalKey<AutoResultCheckPanelState>();
      var manualTapped = false;

      await tester.pumpWidget(
        _app(
          AutoResultCheckPanel(
            key: panelKey,
            targets: const [
              BulkBoidTarget(
                id: 'g1',
                label: 'Test BOID',
                boid: '1301000000000001',
              ),
            ],
            preferredIssueLabel: 'Test Hydro',
            ocrEngine: _FakeOcr(),
            portalClient: portal,
            onManualCheck: () => manualTapped = true,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(portal.fetchCalls, 1);
      expect(portal.checkCalls, 1);
      expect(find.text('Test BOID'), findsOneWidget);
      expect(find.text('1301••••0001'), findsOneWidget);
      expect(find.text('10 kitta'), findsOneWidget);
      expect(find.textContaining('1 checked · 1 allotted'), findsOneWidget);
      expect(find.text('Check manually'), findsNothing);
      expect(manualTapped, isFalse);

      // Refreshing reloads issues but does not auto-start a second time.
      await panelKey.currentState!.refresh();
      await tester.pumpAndSettle();

      expect(portal.fetchCalls, 2);
      expect(portal.checkCalls, 1);
      expect(find.text('Check manually'), findsNothing);
    },
  );

  testWidgets('does not silently select the first issue or start on mismatch', (
    tester,
  ) async {
    final portal = _FakePortal();
    await tester.pumpWidget(
      _app(
        AutoResultCheckPanel(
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
          onManualCheck: () {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('Could not find an exact match'), findsOneWidget);
    final button = tester.widget<ElevatedButton>(
      find.widgetWithText(ElevatedButton, 'Check 1 BOID'),
    );
    expect(button.onPressed, isNull);
    expect(portal.checkCalls, 0);
    expect(find.text('Check manually'), findsNothing);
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
          AutoResultCheckPanel(
            key: ValueKey(label),
            targets: const [
              BulkBoidTarget(label: 'Test BOID', boid: '1301000000000001'),
            ],
            preferredIssueLabel: label,
            ocrEngine: _FakeOcr(),
            portalClient: portal,
            onManualCheck: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(portal.checkedCompanyIds, expected == null ? isEmpty : [expected]);
      if (expected != null) {
        // The fake reply is empty: it must show as an error and offer manual fallback.
        expect(find.text('Error'), findsOneWidget);
        expect(find.text('Not allotted'), findsNothing);
        expect(find.textContaining('1 error'), findsOneWidget);
        expect(find.text('Check manually'), findsOneWidget);
      } else {
        expect(find.text('Check manually'), findsNothing);
      }
    });
  }

  testWidgets('spinner stays on the selected BOID after unticking earlier rows', (
    tester,
  ) async {
    final portal = _BlockingPortal();
    await tester.pumpWidget(
      _app(
        AutoResultCheckPanel(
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
          runner: _fastRunner(portal),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Select company manually.
    await tester.tap(find.byType(DropdownButton<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Test Hydro (TEST)').last);
    await tester.pumpAndSettle();

    // Untick the first BOID; only the second should run.
    await tester.tap(find.byKey(const ValueKey('bulk-target-1301000000000001')));
    await tester.pump();
    await tester.tap(find.text('Check 1 BOID'));
    await tester.pump();

    final firstTile = find.byKey(const ValueKey('bulk-target-1301000000000001'));
    final secondTile = find.byKey(const ValueKey('bulk-target-1301000000000002'));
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

  testWidgets('empty targets never call the portal and load once a BOID is added', (
    tester,
  ) async {
    final portal = _FakePortal();
    var addTapped = false;

    await tester.pumpWidget(
      _app(
        AutoResultCheckPanel(
          targets: const [],
          ocrEngine: _FakeOcr(),
          portalClient: portal,
          onAddBoid: () => addTapped = true,
          onManualCheck: () {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(portal.openCalls, 0);
    expect(portal.fetchCalls, 0);
    expect(find.text('Add BOID'), findsOneWidget);
    expect(find.text('Check manually'), findsNothing);

    await tester.tap(find.text('Add BOID'));
    expect(addTapped, isTrue);

    // Once targets become non-empty, issues load automatically.
    await tester.pumpWidget(
      _app(
        AutoResultCheckPanel(
          targets: const [
            BulkBoidTarget(
              id: 'g1',
              label: 'Saved BOID',
              boid: '1301000000000001',
            ),
          ],
          ocrEngine: _FakeOcr(),
          portalClient: portal,
          onAddBoid: () => addTapped = true,
          onManualCheck: () {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(portal.openCalls, 1);
    expect(portal.fetchCalls, 1);
    expect(find.text('Saved BOID'), findsOneWidget);
  });

  testWidgets('load failure shows Check manually without jargon and Try again reloads', (
    tester,
  ) async {
    final portal = _FlakyLoadPortal(failCount: 1);
    var manualCalls = 0;

    await tester.pumpWidget(
      _app(
        AutoResultCheckPanel(
          targets: const [
            BulkBoidTarget(
              id: 'g1',
              label: 'My BOID',
              boid: '1301000000000001',
            ),
          ],
          ocrEngine: _FakeOcr(),
          portalClient: portal,
          onManualCheck: () => manualCalls++,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text("Automatic check didn't work"), findsOneWidget);
    expect(find.text('Try again'), findsOneWidget);
    expect(find.text('Check manually'), findsOneWidget);
    expect(manualCalls, 0);
    expect(
      find.textContaining(
        RegExp(r'onnx|webview|ocr|assets/models', caseSensitive: false),
      ),
      findsNothing,
    );

    await tester.tap(find.text('Check manually'));
    expect(manualCalls, 1);

    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();

    expect(portal.fetchCalls, 2);
    expect(find.text('Check manually'), findsNothing);
    expect(find.text('Check 1 BOID'), findsOneWidget);
  });

  testWidgets('partial failure offers Check manually and Try again re-runs only failed BOIDs', (
    tester,
  ) async {
    const boid1 = '1301000000000001';
    const boid2 = '1301000000000002';
    final portal = _PartialFailurePortal(failingBoid: boid2, failOnce: true);
    var manualCalls = 0;

    await tester.pumpWidget(
      _app(
        AutoResultCheckPanel(
          targets: const [
            BulkBoidTarget(id: 'g1', label: 'First BOID', boid: boid1),
            BulkBoidTarget(id: 'g2', label: 'Second BOID', boid: boid2),
          ],
          preferredIssueLabel: 'Test Hydro',
          runner: _fastRunner(portal),
          onManualCheck: () => manualCalls++,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(portal.checkedBoids, [boid1, boid2]);
    expect(find.text('10 kitta'), findsOneWidget);
    expect(find.text('Error'), findsOneWidget);
    expect(
      find.text("1 BOID couldn't be checked automatically"),
      findsOneWidget,
    );
    expect(find.text('Check manually'), findsOneWidget);
    expect(manualCalls, 0);

    await tester.ensureVisible(find.text('Try again'));
    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();

    // Only the failed BOID was re-run; the successful BOID result was kept.
    expect(portal.checkedBoids, [boid1, boid2, boid2]);
    expect(find.text('10 kitta'), findsOneWidget);
    expect(find.text('Not allotted'), findsOneWidget);
    expect(find.text('Error'), findsNothing);
    expect(find.text('Check manually'), findsNothing);
  });

  testWidgets('changing company clears old results', (tester) async {
    final portal = _TwoSimilarIssuesPortal(returnEmpty: false);

    await tester.pumpWidget(
      _app(
        AutoResultCheckPanel(
          targets: const [
            BulkBoidTarget(
              id: 'g1',
              label: 'Test BOID',
              boid: '1301000000000001',
            ),
          ],
          preferredIssueLabel: 'Himal Hydro',
          runner: _fastRunner(portal),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('10 kitta'), findsOneWidget);

    await tester.tap(find.byType(DropdownButton<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Upper Himal Hydro (UHH)').last);
    await tester.pumpAndSettle();

    expect(find.text('10 kitta'), findsNothing);
  });

  testWidgets(
    'changing preferredIssueLabel during a running check finishes that run and does not auto-start',
    (tester) async {
      final portal = _BlockingTwoIssuesPortal();
      final runner = _fastRunner(portal);
      const targets = [
        BulkBoidTarget(
          id: 'g1',
          label: 'Test BOID',
          boid: '1301000000000001',
        ),
      ];

      await tester.pumpWidget(
        _app(
          AutoResultCheckPanel(
            targets: targets,
            preferredIssueLabel: 'Himal Hydro',
            runner: runner,
          ),
        ),
      );
      await tester.pump();
      await tester.pump();

      expect(portal.checkedCompanyIds, ['1']);

      // Change preferredIssueLabel while the first run is still in progress.
      await tester.pumpWidget(
        _app(
          AutoResultCheckPanel(
            targets: targets,
            preferredIssueLabel: 'Upper Himal Hydro',
            runner: runner,
          ),
        ),
      );
      await tester.pump();

      portal.gate.complete(
        const GuestResult(isAllotted: true, allottedKitta: 10),
      );
      await tester.pumpAndSettle();

      // Finished original run on company '1', did NOT auto-start company '2'.
      expect(portal.checkedCompanyIds, ['1']);
      expect(find.text('10 kitta'), findsOneWidget);
    },
  );

  testWidgets('renders without overflow at 320dp width and 1.3x text in light and dark', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    const boid1 = '1301000000000001';
    const boid2 = '1301000000000002';

    for (final theme in [AppTheme.light, AppTheme.dark]) {
      final portal = _PartialFailurePortal(failingBoid: boid2, failOnce: true);
      await tester.pumpWidget(
        _app(
          AutoResultCheckPanel(
            key: ValueKey(theme.brightness),
            targets: const [
              BulkBoidTarget(
                id: 'g1',
                label: 'Very Long Family Member Name',
                boid: boid1,
              ),
              BulkBoidTarget(
                id: 'g2',
                label: 'Second Long Account Label',
                boid: boid2,
              ),
            ],
            preferredIssueLabel: 'Test Hydro',
            runner: _fastRunner(portal),
            onManualCheck: () {},
            onRemoveTarget: (_) {},
          ),
          theme: theme,
          textScale: 1.3,
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('Check manually'), findsOneWidget);
      expect(find.text('Try again'), findsOneWidget);
    }
  });
}

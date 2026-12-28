import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:myipo/models/account.dart';
import 'package:myipo/models/guest_boid.dart';
import 'package:myipo/screens/bulk_result_screen.dart';
import 'package:myipo/services/captcha_ocr_service.dart';
import 'package:myipo/services/cdsc_bulk_result_service.dart';
import 'package:myipo/services/ipo_api_service.dart';
import 'package:myipo/services/iporesult_service.dart';
import 'package:myipo/services/storage_service.dart';
import 'package:myipo/theme/app_theme.dart';
import 'package:myipo/widgets/cdsc_result_webview.dart';
import 'package:myipo/widgets/manual_result_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

http.Response _json(Object body, {Map<String, String> headers = const {}}) =>
    http.Response(
      jsonEncode(body),
      200,
      headers: {'content-type': 'application/json; charset=utf-8', ...headers},
    );

Account _acct(String id, String username) => Account(
  id: id,
  name: 'User $id',
  boid: '0000000$id',
  demat: '130112000000000$id',
  dpClientId: '146',
  dpName: 'Test Capital',
  username: username,
  crn: 'CRN$id',
  pin: '1234',
  password: 'pw$id',
  isActive: true,
  isVerified: true,
);

class _FakeGuestPortal implements CdscPortalClient {
  int openCalls = 0;
  int fetchCalls = 0;
  final bool failLoad;

  _FakeGuestPortal({this.failLoad = false});

  @override
  Future<void> open() async {
    openCalls++;
  }

  @override
  Future<GuestResultSession> fetchGuestIssues() async {
    fetchCalls++;
    if (failLoad) {
      throw const IpoApiException('Could not load CDSC portal.');
    }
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
  }) async => const GuestResult(isAllotted: true, allottedKitta: 10);

  @override
  Future<void> dispose() async {}
}

class _FakeGuestOcr implements CaptchaOcrEngine {
  @override
  Future<CaptchaOcrResult> recognize(Uint8List imageBytes) async =>
      const CaptchaOcrResult(text: '12345', confidence: 0.95);

  @override
  Future<void> dispose() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'BulkResultScreen skips active/search for loaded accounts without a formId',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final storage = await StorageService.createForTesting(
        prefs: prefs,
        secure: const FlutterSecureStorage(),
      );
      await storage.saveAccount(_acct('1', 'user1'));
      await storage.saveAccount(_acct('2', 'user2'));

      var searchCalls = 0;
      var migratedSearchCalls = 0;
      final migratedSearchAuths = <String?>[];
      var detailCalls = 0;

      final api = IpoApiService(
        wafRetryDelay: Duration.zero,
        client: MockClient((request) async {
          if (request.url.path.endsWith('/meroShare/auth/')) {
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            return _json(
              <String, Object>{},
              headers: {'authorization': 'tok-${body['username']}'},
            );
          }
          if (request.url.path.endsWith('/applicantForm/active/search/')) {
            searchCalls++;
            final auth = request.headers['Authorization'];
            if (auth == 'tok-user1') {
              return _json({
                'object': [
                  {
                    'companyShareId': 900,
                    'applicantFormId': 555,
                    'companyName': 'Example Hydro Ltd',
                    'scrip': 'EHL',
                    'shareTypeName': 'IPO',
                    'issueOpenDate': '2026-12-01',
                    'issueCloseDate': '2026-12-05',
                    'minPrice': 100,
                    'minUnit': 10,
                  },
                ],
              });
            }
            // user2 succeeded during _loadTier1 but did not apply for 900.
            return _json({'object': <Object>[]});
          }
          if (request.url.path.endsWith('/migrated/applicantForm/search/')) {
            migratedSearchCalls++;
            migratedSearchAuths.add(request.headers['Authorization']);
            return _json({'object': <Object>[]});
          }
          if (request.url.path.endsWith('/applicantForm/report/detail/555')) {
            detailCalls++;
            return _json({
              'statusName': 'ALLOTED',
              'receivedKitta': 10,
            });
          }
          return http.Response('unexpected ${request.url.path}', 404);
        }),
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: BulkResultScreen(
            storage: storage,
            apiService: api,
            tier1Delay: Duration.zero,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // One active/search per account during _loadTier1.
      expect(searchCalls, 2);
      expect(find.text('Example Hydro Ltd'), findsOneWidget);

      await tester.tap(find.text('Check 2 accounts'));
      await tester.pumpAndSettle();

      // No redundant active/search during checkResults; only detail for user1
      // and older/migrated search for user2.
      expect(searchCalls, 2);
      expect(migratedSearchCalls, 1);
      expect(migratedSearchAuths, ['tok-user2']);
      expect(detailCalls, 1);
      // Both the table and the result summary sheet show the outcomes.
      expect(find.text('10 units'), findsAtLeastNWidgets(1));
      expect(find.text('Not applied'), findsAtLeastNWidgets(1));
    },
  );

  testWidgets(
    'BulkResultScreen shows Pending and Result not out yet for pending account',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final storage = await StorageService.createForTesting(
        prefs: prefs,
        secure: const FlutterSecureStorage(),
      );
      await storage.saveAccount(_acct('1', 'user1'));

      final api = IpoApiService(
        wafRetryDelay: Duration.zero,
        client: MockClient((request) async {
          if (request.url.path.endsWith('/meroShare/auth/')) {
            return _json(
              <String, Object>{},
              headers: {'authorization': 'tok-user1'},
            );
          }
          if (request.url.path.endsWith('/applicantForm/active/search/')) {
            return _json({
              'object': [
                {
                  'companyShareId': 900,
                  'applicantFormId': 555,
                  'companyName': 'Pending Hydro Ltd',
                  'scrip': 'PHL',
                  'shareTypeName': 'IPO',
                  'issueOpenDate': '2026-12-01',
                  'issueCloseDate': '2026-12-05',
                  'minPrice': 100,
                  'minUnit': 10,
                },
              ],
            });
          }
          if (request.url.path.endsWith('/applicantForm/report/detail/555')) {
            return _json({
              'statusName': 'BLOCKED_APPROVE',
              'receivedKitta': 0,
            });
          }
          return http.Response('unexpected ${request.url.path}', 404);
        }),
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: BulkResultScreen(
            storage: storage,
            apiService: api,
            tier1Delay: Duration.zero,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Check 1 account'));
      await tester.pumpAndSettle();

      expect(find.text('Pending'), findsAtLeastNWidgets(1));
      expect(find.text('Result not out yet'), findsOneWidget);
      expect(find.text('No allotment this time'), findsNothing);
      expect(find.textContaining('BLOCKED_APPROVE'), findsAtLeastNWidgets(1));
    },
  );

  testWidgets(
    'BOID Guest tab defaults to inline auto check, hides web page, and adds masked BOID',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final storage = await StorageService.createForTesting(
        prefs: prefs,
        secure: const FlutterSecureStorage(),
      );
      final portal = _FakeGuestPortal();

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: BulkResultScreen(
            storage: storage,
            guestWebViewBuilder: (_) => const Center(
              child: Text('MOCK_CDSC_PORTAL'),
            ),
            cdscPortalClient: portal,
            captchaOcrEngine: _FakeGuestOcr(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Check another BOID'));
      await tester.pumpAndSettle();

      // Embedded web page is not in the tree by default, and empty targets do
      // not call the portal.
      expect(find.text('MOCK_CDSC_PORTAL'), findsNothing);
      expect(find.byType(CdscResultWebView), findsNothing);
      expect(portal.openCalls, 0);
      expect(find.text('Add BOID'), findsOneWidget);

      // Open Add BOID sheet and save a synthetic test BOID.
      await tester.tap(find.text('Add BOID'));
      await tester.pumpAndSettle();

      const testBoid = '1301120000000001';
      await tester.enterText(find.byType(TextField).at(0), 'Test BOID');
      await tester.enterText(find.byType(TextField).at(1), testBoid);
      await tester.tap(find.widgetWithText(ElevatedButton, 'Save BOID'));
      await tester.pumpAndSettle();

      // Auto-check panel loads issues and displays masked BOID only.
      expect(portal.fetchCalls, 1);
      expect(find.text('Test BOID'), findsOneWidget);
      expect(find.text('1301••••0001'), findsOneWidget);
      expect(find.text(testBoid), findsNothing);
      expect(find.text('MOCK_CDSC_PORTAL'), findsNothing);
      expect(find.text('Check manually'), findsNothing);
      expect(find.text('Add BOID'), findsOneWidget);
    },
  );

  testWidgets(
    'BOID Guest tab opens ManualResultPage on load failure with masked copy chips',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final storage = await StorageService.createForTesting(
        prefs: prefs,
        secure: const FlutterSecureStorage(),
      );
      const testBoid = '1301120000000001';
      await storage.saveGuestBoid(
        const GuestBoid(id: 'g1', label: 'Test BOID', boid: testBoid),
      );

      String? copiedText;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            final args = call.arguments as Map<dynamic, dynamic>?;
            copiedText = args?['text'] as String?;
          }
          return null;
        },
      );
      addTearDown(() {
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        );
      });

      final portal = _FakeGuestPortal(failLoad: true);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: BulkResultScreen(
            storage: storage,
            guestWebViewBuilder: (_) => const Center(
              child: Text('MOCK_CDSC_PORTAL'),
            ),
            cdscPortalClient: portal,
            captchaOcrEngine: _FakeGuestOcr(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Check another BOID'));
      await tester.pumpAndSettle();

      // Web page is still hidden until the user taps Check manually.
      expect(find.text('MOCK_CDSC_PORTAL'), findsNothing);
      expect(find.text('Check manually'), findsOneWidget);

      await tester.tap(find.text('Check manually'));
      await tester.pumpAndSettle();

      expect(find.byType(ManualResultPage), findsOneWidget);
      expect(find.text('MOCK_CDSC_PORTAL'), findsOneWidget);
      expect(find.text('Test BOID'), findsOneWidget);
      expect(find.text('1301••••0001'), findsOneWidget);
      expect(find.text(testBoid), findsNothing);

      // Tapping the chip copies the full 16-digit BOID.
      await tester.tap(find.text('Test BOID'));
      await tester.pumpAndSettle();
      expect(copiedText, testBoid);
    },
  );

  testWidgets(
    'BOID Guest tab renders without overflow at 320dp width and 1.3x text',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final storage = await StorageService.createForTesting(
        prefs: prefs,
        secure: const FlutterSecureStorage(),
      );
      await storage.saveGuestBoid(
        const GuestBoid(
          id: 'g1',
          label: 'Family Guest BOID',
          boid: '1301120000000001',
        ),
      );

      final tabRequest = ValueNotifier<ResultTabRequest?>(
        const ResultTabRequest(
          tabIndex: 1,
          companyName: 'Example Hydropower Company Ltd',
        ),
      );
      addTearDown(tabRequest.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: const TextScaler.linear(1.3),
            ),
            child: child!,
          ),
          home: BulkResultScreen(
            storage: storage,
            tabRequest: tabRequest,
            guestWebViewBuilder: (_) => const Center(
              child: Text('MOCK_CDSC_PORTAL'),
            ),
            cdscPortalClient: _FakeGuestPortal(failLoad: true),
            captchaOcrEngine: _FakeGuestOcr(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('Add BOID'), findsOneWidget);
      expect(find.text('Check manually'), findsOneWidget);
      expect(find.text('MOCK_CDSC_PORTAL'), findsNothing);
    },
  );

  testWidgets(
    'BOID Guest tab removes only guest BOIDs and keeps account BOIDs non-removable',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final storage = await StorageService.createForTesting(
        prefs: prefs,
        secure: const FlutterSecureStorage(),
      );
      await storage.saveAccount(_acct('1', 'user1'));
      await storage.saveGuestBoid(
        const GuestBoid(
          id: 'g1',
          label: 'Guest BOID',
          boid: '1301120000000099',
        ),
      );

      final tabRequest = ValueNotifier<ResultTabRequest?>(
        const ResultTabRequest(tabIndex: 1),
      );
      addTearDown(tabRequest.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: BulkResultScreen(
            storage: storage,
            tabRequest: tabRequest,
            apiService: IpoApiService(
              wafRetryDelay: Duration.zero,
              client: MockClient((request) async {
                if (request.url.path.endsWith('/meroShare/auth/')) {
                  return _json(
                    <String, Object>{},
                    headers: {'authorization': 'tok-user1'},
                  );
                }
                return _json({'object': <Object>[]});
              }),
            ),
            tier1Delay: Duration.zero,
            cdscPortalClient: _FakeGuestPortal(),
            captchaOcrEngine: _FakeGuestOcr(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('User 1'), findsOneWidget);
      expect(find.text('Guest BOID'), findsOneWidget);
      expect(find.byTooltip('Remove User 1'), findsNothing);
      expect(find.byTooltip('Remove Guest BOID'), findsOneWidget);

      await tester.tap(find.byTooltip('Remove Guest BOID'));
      await tester.pumpAndSettle();

      expect(find.text('User 1'), findsOneWidget);
      expect(find.text('Guest BOID'), findsNothing);
      expect(storage.getGuestBoids(), isEmpty);
      expect(storage.getAccounts().length, 1);
    },
  );
}

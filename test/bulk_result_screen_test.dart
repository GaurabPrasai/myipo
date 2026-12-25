import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:myipo/models/account.dart';
import 'package:myipo/screens/bulk_result_screen.dart';
import 'package:myipo/services/ipo_api_service.dart';
import 'package:myipo/services/storage_service.dart';
import 'package:myipo/theme/app_theme.dart';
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

      await tester.tap(find.textContaining('Check Results  ·  2 accounts'));
      await tester.pumpAndSettle();

      // No redundant active/search during checkResults; only detail for user1
      // and older/migrated search for user2.
      expect(searchCalls, 2);
      expect(migratedSearchCalls, 1);
      expect(migratedSearchAuths, ['tok-user2']);
      expect(detailCalls, 1);
      // Both the table and the result summary sheet show the outcomes.
      expect(find.text('10 shares'), findsAtLeastNWidgets(1));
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

      await tester.tap(find.textContaining('Check Results  ·  1 account'));
      await tester.pumpAndSettle();

      expect(find.text('Pending'), findsAtLeastNWidgets(1));
      expect(find.text('Result not out yet'), findsOneWidget);
      expect(find.text('No allotment this time'), findsNothing);
      expect(find.textContaining('BLOCKED_APPROVE'), findsAtLeastNWidgets(1));
    },
  );

  testWidgets(
    'BOID Guest tab renders saved BOIDs bar masked, adds BOID, copies, and embeds portal slot',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final storage = await StorageService.createForTesting(
        prefs: prefs,
        secure: const FlutterSecureStorage(),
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

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: BulkResultScreen(
            storage: storage,
            guestWebViewBuilder: (_) => const Center(
              child: Text('MOCK_CDSC_PORTAL'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('BOID Guest'));
      await tester.pumpAndSettle();

      expect(find.text('MOCK_CDSC_PORTAL'), findsOneWidget);
      expect(find.text('Save BOID'), findsOneWidget);

      // Open Save BOID sheet and add a synthetic test BOID.
      await tester.tap(find.text('Save BOID'));
      await tester.pumpAndSettle();

      const testBoid = '1301120000000001';
      await tester.enterText(find.byType(TextField).at(0), 'Test BOID');
      await tester.enterText(find.byType(TextField).at(1), testBoid);
      await tester.tap(find.widgetWithText(ElevatedButton, 'Save BOID'));
      await tester.pumpAndSettle();

      // Chip displays masked BOID only — never the full 16 digits.
      expect(find.text('Test BOID'), findsOneWidget);
      expect(find.text('1301••••0001'), findsOneWidget);
      expect(find.text(testBoid), findsNothing);

      // Tapping the chip copies the full 16-digit BOID.
      await tester.tap(find.text('Test BOID'));
      await tester.pumpAndSettle();
      expect(copiedText, testBoid);
    },
  );
}

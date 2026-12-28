import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:myipo/models/account.dart';
import 'package:myipo/models/holding.dart';
import 'package:myipo/models/portfolio.dart';
import 'package:myipo/screens/portfolio_screen.dart';
import 'package:myipo/screens/share_calculator_screen.dart';
import 'package:myipo/services/holdings_sync.dart';
import 'package:myipo/services/ipo_api_service.dart';
import 'package:myipo/services/storage_service.dart';
import 'package:myipo/theme/app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

Account _account([String id = 'a1', String name = 'Alice']) => Account(
  id: id,
  name: name,
  boid: '12345678',
  demat: '1301370012345678',
  dpClientId: '146',
  username: 'user-$id',
  password: 'pw',
  crn: 'C',
  pin: '1234',
  isVerified: true,
);

Future<StorageService> _storage([List<Account> accounts = const []]) async {
  SharedPreferences.setMockInitialValues({});
  FlutterSecureStorage.setMockInitialValues({});
  final storage = await _reopen();
  for (final a in accounts) {
    await storage.saveAccount(a);
  }
  return storage;
}

Future<StorageService> _reopen() async => StorageService.createForTesting(
  prefs: await SharedPreferences.getInstance(),
  secure: const FlutterSecureStorage(),
);

http.Response _json(Object body, {int status = 200}) => http.Response(
  jsonEncode(body),
  status,
  headers: {'authorization': 'jwt', 'content-type': 'application/json'},
);

Map<String, Object?> _share(
  String symbol, {
  num units = 10,
  Object? ltp = '200.0',
}) => {
  'script': symbol,
  'scriptDesc': '$symbol Limited',
  'currentBalance': units,
  'lastTransactionPrice': ltp,
};

/// MeroShare stand-in. Records requests after login.
IpoApiService _api({
  required Object Function(Map<String, dynamic> body) portfolio,
  http.Response Function()? wacc,
  List<http.Request>? log,
}) => IpoApiService(
  wafRetryDelay: Duration.zero,
  client: MockClient((request) async {
    final path = request.url.path;
    if (path.endsWith('/meroShare/auth/')) return _json({});
    log?.add(request);
    if (path.endsWith('/meroShareView/myPortfolio/')) {
      final result = portfolio(jsonDecode(request.body) as Map<String, dynamic>);
      return result is http.Response ? result : _json(result);
    }
    if (path.endsWith('/myPurchase/waccReport/')) {
      return wacc?.call() ?? _json({'waccReportResponse': <Object>[]});
    }
    return http.Response('unexpected $path', 404);
  }),
);

http.Response _waccOk() => _json({
  'waccReportResponse': [
    {'scrip': 'ABC', 'averageBuyRate': 150.5, 'totalQuantity': 8},
  ],
});

AccountHoldings _row(List<Holding> holdings, {bool waccLoaded = true}) =>
    AccountHoldings(
      accountId: 'a1',
      syncedAt: DateTime(2026, 12, 28, 15, 5),
      waccLoaded: waccLoaded,
      holdings: holdings,
    );

const _abc = Holding(
  symbol: 'ABC',
  companyName: 'ABC Limited',
  units: 10,
  lastPrice: 200,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('fetchHoldings', () {
    test('sends the DEMAT and DP code, and joins costs by symbol', () async {
      final log = <http.Request>[];
      final result = await _api(
        log: log,
        portfolio: (_) => {
          'meroShareMyPortfolio': [
            _share('ABC'),
            _share('XYZ', ltp: null),
            _share('SOLD', units: 0),
          ],
          'totalItems': 3,
        },
        wacc: _waccOk,
      ).fetchHoldings(account: _account());

      final body = jsonDecode(log.first.body) as Map;
      expect(body['demat'], ['1301370012345678']);
      expect(body['clientCode'], '13700');
      expect(log.first.headers['Authorization'], 'jwt');
      expect(jsonDecode(log.last.body), {'demat': '1301370012345678'});

      expect(result.waccLoaded, isTrue);
      expect(result.holdings.map((h) => h.symbol), ['ABC', 'XYZ']);
      final abc = result.holdings.first;
      expect(abc.wacc, 150.5);
      expect(abc.waccIsPartial, isTrue);
      expect(abc.gain, closeTo(495, 1e-9));
      final xyz = result.holdings.last;
      expect((xyz.wacc, xyz.gain), (null, null));
    });

    test('reads every page', () async {
      final result = await _api(
        portfolio: (body) => {
          'meroShareMyPortfolio': [
            if (body['page'] == 1) _share('ABC') else _share('XYZ'),
          ],
          'totalItems': 2,
        },
      ).fetchHoldings(account: _account());
      expect(result.holdings.map((h) => h.symbol), ['ABC', 'XYZ']);
    });

    test('an account with no shares is empty, not an error', () async {
      final log = <http.Request>[];
      final result = await _api(
        log: log,
        portfolio: (_) => {'meroShareMyPortfolio': null, 'totalItems': 0},
      ).fetchHoldings(account: _account());
      expect(result.holdings, isEmpty);
      expect(log, hasLength(1)); // no pointless cost request
    });

    test('shares it cannot read are an error, not an empty account', () async {
      for (final reply in [
        {'meroShareMyPortfolio': <Object>[], 'totalItems': 3},
        {
          'meroShareMyPortfolio': [
            {'script': 'ABC', 'balance': 10},
          ],
          'totalItems': 1,
        },
        {
          'meroShareMyPortfolio': [
            {'symbol': 'ABC', 'currentBalance': 10},
          ],
          'totalItems': 1,
        },
      ]) {
        await expectLater(
          _api(portfolio: (_) => reply).fetchHoldings(account: _account()),
          throwsA(isA<IpoApiException>()),
        );
      }
    });

    test('an unknown response is an error, so saved shares survive', () {
      expect(
        _api(
          portfolio: (_) => {'message': 'hello'},
        ).fetchHoldings(account: _account()),
        throwsA(isA<IpoApiException>()),
      );
    });

    test('keeps the shares when the cost report fails', () async {
      for (final bad in [
        () => _json({'message': 'no'}, status: 500),
        () => _json({'other': 1}),
        () => http.Response('<html>Request Rejected</html>', 200),
      ]) {
        final result = await _api(
          portfolio: (_) => {
            'meroShareMyPortfolio': [_share('ABC')],
            'totalItems': 1,
          },
          wacc: bad,
        ).fetchHoldings(account: _account());
        expect(result.waccLoaded, isFalse);
        expect(result.holdings.single.wacc, isNull);
      }
    });
  });

  group('storage', () {
    test('holdings are encrypted, survive a restart and clear', () async {
      final storage = await _storage([_account()]);
      await storage.saveHoldings(_row([_abc]));
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getKeys().any((k) => '${prefs.get(k)}'.contains('ABC')),
          isFalse);

      final reopened = await _reopen();
      expect(reopened.getHoldings('a1')!.holdings.single.symbol, 'ABC');
      await reopened.clearAll();
      expect(reopened.getHoldings('a1'), isNull);
      expect(
        await const FlutterSecureStorage().read(key: 'myipo_holdings_v1'),
        isNull,
      );
    });

    test('deleting an account deletes its holdings', () async {
      final storage = await _storage([_account()]);
      await storage.saveHoldings(_row([_abc]));
      await storage.deleteAccount('a1');
      expect(storage.getHoldings('a1'), isNull);
      // A sync that finishes afterwards must not bring them back.
      await storage.saveHoldings(_row([_abc]));
      expect(storage.getHoldings('a1'), isNull);
    });

    test('a new sync keeps costs it could not provide', () async {
      final storage = await _storage([_account()]);
      await storage.saveHoldings(_row([_abc]));
      await storage.setManualWacc('a1', 'ABC', 120);
      await storage.saveHoldings(_row([_abc]));
      Holding abc() => storage.getHoldings('a1')!.holdings.single;
      expect(abc().wacc, 120);

      // MeroShare's own cost wins, and outlives a failed cost report.
      await storage.saveHoldings(_row([_abc.withSyncedWacc(150, 10)]));
      expect(abc().wacc, 150);
      await storage.saveHoldings(_row([_abc], waccLoaded: false));
      expect(abc().wacc, 150);
      await storage.saveHoldings(_row([_abc]));
      expect(abc().wacc, 120);
    });
  });

  test('summary leaves shares without a cost out of the gain', () {
    final s = HoldingsSummary.of([
      _abc.withSyncedWacc(150, 10),
      const Holding(symbol: 'X', companyName: '', units: 5, lastPrice: 100),
    ]);
    expect(s.gain, 500);
    expect(s.gainPercent, closeTo(33.33, 0.01));
    expect(s.withoutCost, 1);
  });

  test('one failing account does not stop the others', () async {
    final storage = await _storage([
      _account(),
      _account('a2', 'Bob'),
      _account('a3', 'Off').copyWith(isActive: false),
    ]);
    var calls = 0;
    final sync = HoldingsSync(
      storage: storage,
      pacing: Duration.zero,
      api: _api(
        portfolio: (_) => ++calls == 1
            ? _json({'message': 'Account locked'}, status: 401)
            : {
                'meroShareMyPortfolio': [_share('ABC')],
                'totalItems': 1,
              },
      ),
    );
    await sync.run();
    expect(sync.errorFor('a1'), 'Account locked');
    expect(storage.getHoldings('a1'), isNull);
    expect(sync.errorFor('a2'), isNull);
    expect(storage.getHoldings('a2')!.holdings, hasLength(1));
    expect(storage.getHoldings('a3'), isNull);
    expect(sync.running, isFalse);
  });

  test('a refused login is not repeated until the password changes', () async {
    final storage = await _storage([_account()]);
    var logins = 0;
    final sync = HoldingsSync(
      storage: storage,
      pacing: Duration.zero,
      api: IpoApiService(
        client: MockClient((request) async {
          expect(request.url.path, endsWith('/meroShare/auth/'));
          logins++;
          return _json({'message': 'Invalid password'}, status: 401);
        }),
      ),
    );
    await sync.run();
    expect((logins, sync.errorFor('a1')), (1, 'Invalid password'));
    await sync.run();
    await sync.run(accountId: 'a1');
    expect(logins, 1);
    expect(sync.errorFor('a1'), contains('not tried again'));

    await storage.saveAccount(_account().copyWith(password: 'new'));
    await sync.run();
    expect(logins, 2);
  });

  group('screens', () {
    void small(WidgetTester tester) {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
    }

    Future<void> scrollTo(WidgetTester tester, Finder finder) async {
      await tester.scrollUntilVisible(
        finder,
        120,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
    }

    testWidgets('sync, add a missing cost, then open the sale estimate', (
      tester,
    ) async {
      small(tester);
      final storage = await _storage([_account()]);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: PortfolioScreen(
            storage: storage,
            api: _api(
              portfolio: (_) => {
                'meroShareMyPortfolio': [_share('ABC'), _share('XYZ')],
                'totalItems': 2,
              },
              wacc: _waccOk,
            ),
          ),
        ),
      );
      await tester.tap(find.text('MeroShare'));
      await tester.pumpAndSettle();
      expect(find.text('Not synced yet'), findsOneWidget);

      await tester.tap(find.text('Sync from MeroShare'));
      await tester.pumpAndSettle();
      expect(find.text('Rs 495'), findsOneWidget);
      expect(find.textContaining('1 company is not counted'), findsOneWidget);

      await scrollTo(tester, find.text('Add average cost'));
      await tester.tap(find.text('Add average cost'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save'));
      await tester.pump();
      expect(find.text('Enter a number above 0'), findsOneWidget);
      await tester.enterText(find.byType(TextField), '100');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(find.text('Your average cost Rs 100'), findsOneWidget);

      await tester.tap(find.text('XYZ'));
      await tester.pumpAndSettle();
      expect(find.text('Sell XYZ'), findsOneWidget);
      await scrollTo(tester, find.text('Capital gains tax (5%)'));
      // 2000 - 10 - 0.30 - 25 - 1000 = 964.70, taxed at 5%.
      expect(find.text('Rs 964.70'), findsOneWidget);
      expect(find.text('-Rs 48.24'), findsOneWidget);
    });

    testWidgets('names filter trades and MeroShare shares by person', (
      tester,
    ) async {
      final storage = await _storage([
        _account('a1', 'Sita'),
        _account('a2', 'Hari'),
        _account('a3', 'Gita'),
      ]);
      for (final (id, symbol) in [('a1', 'SITAX'), ('a2', 'HARIX')]) {
        await storage.saveTrade(
          AllotedTrade(
            id: id,
            accountId: id,
            accountName: id,
            ipoId: id,
            companyName: '$symbol Trade',
            symbol: symbol,
            ipoType: 'IPO',
            sharesAllotted: 10,
            issuePrice: 100,
            allotedDate: DateTime(2026, 12, 1),
          ),
        );
      }
      await storage.saveHoldings(_row([_abc]));
      final log = <http.Request>[];
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: PortfolioScreen(
            storage: storage,
            api: _api(
              log: log,
              portfolio: (_) => {
                'meroShareMyPortfolio': [_share('XYZ')],
                'totalItems': 1,
              },
            ),
          ),
        ),
      );
      expect(find.text('All 2'), findsOneWidget);
      await tester.tap(find.text('Sita'));
      await tester.pumpAndSettle();
      expect(find.text('All 1'), findsOneWidget);
      expect(find.text('SITAX Trade'), findsOneWidget);
      expect(find.text('HARIX Trade'), findsNothing);
      expect(find.text('Gita'), findsNothing); // has no shares yet

      // The choice carries over, and a sync covers only that person.
      await tester.tap(find.text('Hari'));
      await tester.tap(find.text('MeroShare'));
      await tester.pumpAndSettle();
      expect(find.text('ABC'), findsNothing);
      await tester.tap(find.text('Sync from MeroShare'));
      await tester.pumpAndSettle();
      expect(storage.getHoldings('a2')!.holdings.single.symbol, 'XYZ');
      expect(storage.getHoldings('a3'), isNull);
      expect(find.text('XYZ'), findsOneWidget);

      // Deleting the chosen person falls back to everyone.
      await storage.deleteAccount('a2');
      await tester.pumpAndSettle();
      expect(find.text('ABC'), findsOneWidget);
    });

    testWidgets('average cost carries over to the sale', (tester) async {
      small(tester);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark,
          home: ShareCalculatorScreen(today: DateTime(2026, 12, 28)),
        ),
      );
      await tester.tap(find.text('Average cost'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).at(0), '100');
      await tester.enterText(find.byType(TextField).at(1), '1000');
      await tester.pumpAndSettle();
      await scrollTo(tester, find.text('Use in sale and tax'));
      expect(find.text('Rs 1,003.70'), findsOneWidget);
      await tester.tap(find.text('Use in sale and tax'));
      await tester.pumpAndSettle();
      expect(find.text('1003.7'), findsOneWidget);

      await tester.enterText(find.byType(TextField).at(2), '900');
      await tester.pumpAndSettle();
      await scrollTo(tester, find.text('None'));
      expect(find.text('Loss'), findsOneWidget);
    });

    testWidgets('purchases can be added and removed', (tester) async {
      small(tester);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: const ShareCalculatorScreen(),
        ),
      );
      await tester.tap(find.text('Average cost'));
      await tester.pumpAndSettle();
      await scrollTo(tester, find.text('Add another purchase'));
      await tester.tap(find.text('Add another purchase'));
      await tester.pumpAndSettle();
      final remove = find.byTooltip('Remove purchase 1');
      await tester.ensureVisible(remove);
      await tester.pumpAndSettle();
      await tester.tap(remove);
      await tester.pumpAndSettle();
      expect(find.text('Purchase 1'), findsOneWidget);
      expect(find.text('Purchase 2'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });
}

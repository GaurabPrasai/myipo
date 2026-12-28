import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myipo/models/account.dart';
import 'package:myipo/models/portfolio.dart';
import 'package:myipo/screens/accounts_screen.dart';
import 'package:myipo/screens/bulk_apply_screen.dart';
import 'package:myipo/screens/portfolio_screen.dart';
import 'package:myipo/services/storage_service.dart';
import 'package:myipo/theme/app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

void _setSmallViewport(WidgetTester tester) {
  tester.view.physicalSize = const Size(320, 640);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

Future<StorageService> _createTestStorage() async {
  SharedPreferences.setMockInitialValues({});
  FlutterSecureStorage.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  return StorageService.createForTesting(
    prefs: prefs,
    secure: const FlutterSecureStorage(),
  );
}

Account _fakeAccount(String id, String name, String suffix) => Account(
  id: id,
  name: name,
  boid: '0000000$suffix',
  demat: '130000000000000$suffix',
  dpClientId: '146',
  dpName: 'Fake Test Capital',
  username: 'fakeuser$suffix',
  crn: 'FAKECRN$suffix',
  pin: '1234',
  password: 'fakepw$suffix',
  isVerified: true,
);

double _wcagContrast(Color foreground, Color background) {
  final l1 = foreground.computeLuminance();
  final l2 = background.computeLuminance();
  final lighter = math.max(l1, l2);
  final darker = math.min(l1, l2);
  return (lighter + 0.05) / (darker + 0.05);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'Portfolio shows empty state and hides metric tiles when there are no trades',
    (tester) async {
      _setSmallViewport(tester);
      final storage = await _createTestStorage();

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: PortfolioScreen(storage: storage),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('No trades recorded'), findsOneWidget);
      expect(
        find.text('Add allotted IPOs to track your returns.'),
        findsOneWidget,
      );
      expect(find.text('Add trade'), findsOneWidget);
      expect(find.text('Return on sold'), findsNothing);
      expect(find.text('Invested'), findsNothing);
      expect(find.text('Total Allotted'), findsNothing);
      expect(find.text('REALIZED P&L'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Portfolio Add sheet validates zero shares and missing date and saves decimal issue price without accounts',
    (tester) async {
      _setSmallViewport(tester);
      final storage = await _createTestStorage();

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: PortfolioScreen(storage: storage),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Add trade'));
      await tester.pumpAndSettle();

      expect(find.text('Add Allotted Trade'), findsOneWidget);
      expect(
        find.text('Track an IPO, FPO or right share allotment'),
        findsNothing,
      );
      expect(find.text('Account (optional)'), findsNothing);
      expect(find.text('Choose date'), findsOneWidget);

      await tester.enterText(
        find.byType(TextFormField).at(0),
        'Fake Sample Hydro Ltd',
      );
      await tester.enterText(find.byType(TextFormField).at(1), 'fshl');
      await tester.enterText(find.byType(TextFormField).at(2), '0');
      await tester.enterText(find.byType(TextFormField).at(3), '125.5');

      await tester.ensureVisible(find.text('Save Trade'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save Trade'));
      await tester.pumpAndSettle();

      expect(find.text('Enter a whole number above 0'), findsOneWidget);
      expect(find.text('Choose the allotment date'), findsOneWidget);
      expect(storage.getTrades(), isEmpty);
      expect(find.text('Add Allotted Trade'), findsOneWidget);

      await tester.ensureVisible(find.byType(TextFormField).at(2));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextFormField).at(2), '10');
      await tester.pumpAndSettle();

      expect(find.text('Enter a whole number above 0'), findsNothing);

      await tester.ensureVisible(find.text('Save Trade'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save Trade'));
      await tester.pumpAndSettle();

      expect(find.text('Choose the allotment date'), findsOneWidget);
      expect(storage.getTrades(), isEmpty);
      expect(find.text('Add Allotted Trade'), findsOneWidget);

      await tester.ensureVisible(find.text('Choose date'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Choose date'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();

      expect(find.text('Choose date'), findsNothing);
      expect(find.text('Choose the allotment date'), findsNothing);

      await tester.ensureVisible(find.text('Save Trade'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save Trade'));
      await tester.pumpAndSettle();

      expect(find.text('Add Allotted Trade'), findsNothing);
      final trades = storage.getTrades();
      expect(trades, hasLength(1));
      expect(trades.single.companyName, 'Fake Sample Hydro Ltd');
      expect(trades.single.symbol, 'FSHL');
      expect(trades.single.sharesAllotted, 10);
      expect(trades.single.issuePrice, 125.5);
      expect(trades.single.accountId, '');
      expect(find.text('Fake Sample Hydro Ltd'), findsOneWidget);
      expect(find.textContaining('Rs 125.5 per unit'), findsOneWidget);
      expect(find.text('Return on sold'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Portfolio sell sheet validates empty sell price and keeps trade unsold',
    (tester) async {
      _setSmallViewport(tester);
      final storage = await _createTestStorage();
      await storage.saveTrade(
        AllotedTrade(
          id: 'fake-trade-sell',
          accountId: '',
          accountName: '',
          ipoId: 'fake-ipo-sell',
          companyName: 'Fake Demo Energy Ltd',
          symbol: 'FDEL',
          ipoType: 'IPO',
          sharesAllotted: 10,
          issuePrice: 100,
          allotedDate: DateTime(2026, 12, 1),
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: PortfolioScreen(storage: storage),
        ),
      );
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.text('Mark as sold'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Mark as sold'));
      await tester.pumpAndSettle();

      expect(find.text('Sold Price (Rs. per share)'), findsOneWidget);

      final saveButton = find.widgetWithText(ElevatedButton, 'Save');
      await tester.ensureVisible(saveButton);
      await tester.pumpAndSettle();
      await tester.tap(saveButton);
      await tester.pumpAndSettle();

      expect(find.text('Enter a price above 0'), findsOneWidget);
      expect(find.text('Sold Price (Rs. per share)'), findsOneWidget);
      final stored = storage.getTrades().single;
      expect(stored.sold, isFalse);
      expect(stored.soldPrice, isNull);
      expect(stored.soldDate, isNull);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Portfolio delete Undo restores the trade and Undo snackbar auto-dismisses',
    (tester) async {
      _setSmallViewport(tester);
      final storage = await _createTestStorage();
      await storage.saveTrade(
        AllotedTrade(
          id: 'fake-trade-del',
          accountId: '',
          accountName: '',
          ipoId: 'fake-ipo-del',
          companyName: 'Fake Valley Grid Ltd',
          symbol: 'FVGL',
          ipoType: 'IPO',
          sharesAllotted: 10,
          issuePrice: 100,
          allotedDate: DateTime(2026, 12, 1),
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: PortfolioScreen(storage: storage),
        ),
      );
      await tester.pumpAndSettle();

      final dismissible = find.byKey(const ValueKey('trade_fake-trade-del'));
      await tester.ensureVisible(dismissible);
      await tester.pumpAndSettle();
      await tester.drag(dismissible, const Offset(-400, 0));
      await tester.pumpAndSettle();

      expect(storage.getTrades(), isEmpty);
      expect(find.text('No trades recorded'), findsOneWidget);
      expect(find.text('FVGL removed'), findsOneWidget);
      expect(find.text('Undo'), findsOneWidget);

      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();

      expect(storage.getTrades(), hasLength(1));
      expect(storage.getTrades().single.id, 'fake-trade-del');
      expect(find.text('Fake Valley Grid Ltd'), findsOneWidget);
      expect(find.text('No trades recorded'), findsNothing);

      await tester.ensureVisible(dismissible);
      await tester.pumpAndSettle();
      await tester.drag(dismissible, const Offset(-400, 0));
      await tester.pumpAndSettle();

      expect(find.text('FVGL removed'), findsOneWidget);
      expect(find.text('Undo'), findsOneWidget);

      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();

      expect(find.text('FVGL removed'), findsNothing);
      expect(find.text('Undo'), findsNothing);
      expect(storage.getTrades(), isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'AccountsScreen Undo restores deleted first account to its original position',
    (tester) async {
      _setSmallViewport(tester);
      final storage = await _createTestStorage();
      await storage.saveAccount(_fakeAccount('fake-1', 'Fake First User', '1'));
      await storage.saveAccount(_fakeAccount('fake-2', 'Fake Second User', '2'));

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: AccountsScreen(storage: storage),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        tester.getTopLeft(find.text('Fake First User')).dy,
        lessThan(tester.getTopLeft(find.text('Fake Second User')).dy),
      );

      await tester.drag(
        find.byKey(const ValueKey('dismiss_fake-1')),
        const Offset(-400, 0),
      );
      await tester.pumpAndSettle();

      expect(storage.getAccounts().map((a) => a.id).toList(), ['fake-2']);
      expect(find.text('Fake First User'), findsNothing);
      expect(find.text('Fake First User removed'), findsOneWidget);
      expect(find.text('Undo'), findsOneWidget);

      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();

      expect(storage.getAccounts().map((a) => a.id).toList(), [
        'fake-1',
        'fake-2',
      ]);
      expect(find.text('Fake First User'), findsOneWidget);
      expect(find.text('Fake Second User'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('Fake First User')).dy,
        lessThan(tester.getTopLeft(find.text('Fake Second User')).dy),
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'BulkApplyScreen Add account button invokes onAddAccount when no accounts exist',
    (tester) async {
      _setSmallViewport(tester);
      final storage = await _createTestStorage();
      var addAccountCalls = 0;

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: BulkApplyScreen(
            storage: storage,
            onAddAccount: () => addAccountCalls++,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('No accounts added'), findsOneWidget);
      expect(find.text('Add account'), findsOneWidget);

      await tester.tap(find.text('Add account'));
      await tester.pump();

      expect(addAccountCalls, 1);
      expect(tester.takeException(), isNull);
    },
  );

  test('Light and dark inkMuted and inkLight meet WCAG contrast against surfaces', () {
    const lightSurfaces = [
      AppTheme.surface,
      AppTheme.bg,
      AppTheme.surfaceAlt,
    ];
    for (final surface in lightSurfaces) {
      expect(_wcagContrast(AppTheme.inkMuted, surface), greaterThanOrEqualTo(4.5));
      expect(_wcagContrast(AppTheme.inkLight, surface), greaterThanOrEqualTo(3.0));
    }

    const darkSurfaces = [
      AppTheme.darkSurface,
      AppTheme.darkBg,
      AppTheme.darkSurfaceAlt,
    ];
    for (final surface in darkSurfaces) {
      expect(
        _wcagContrast(AppTheme.darkInkMuted, surface),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        _wcagContrast(AppTheme.darkInkLight, surface),
        greaterThanOrEqualTo(3.0),
      );
    }
  });
}

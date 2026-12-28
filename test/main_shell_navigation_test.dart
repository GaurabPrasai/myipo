import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myipo/main.dart';
import 'package:myipo/models/account.dart';
import 'package:myipo/models/portfolio.dart';
import 'package:myipo/screens/accounts_screen.dart';
import 'package:myipo/screens/bulk_apply_screen.dart';
import 'package:myipo/screens/bulk_result_screen.dart';
import 'package:myipo/screens/calendar_screen.dart';
import 'package:myipo/screens/dashboard_screen.dart';
import 'package:myipo/screens/portfolio_screen.dart';
import 'package:myipo/screens/settings_screen.dart';
import 'package:myipo/services/push_service.dart';
import 'package:myipo/services/storage_service.dart';
import 'package:myipo/theme/app_theme.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void _setPhoneViewport(WidgetTester tester) {
  tester.view.physicalSize = const Size(390, 844);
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

Future<void> _pumpFrames(WidgetTester tester, [int count = 6]) async {
  for (var i = 0; i < count; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _unmountAndFlush(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await _pumpFrames(tester, 5);
}

Offset _bottomNavCenter(WidgetTester tester, String label) {
  final elements = find.text(label).evaluate().toList();
  expect(elements, isNotEmpty, reason: 'Missing bottom nav label "$label"');
  Offset? bottomMost;
  for (final element in elements) {
    final renderObject = element.renderObject;
    if (renderObject is RenderBox && renderObject.hasSize) {
      final center = renderObject.localToGlobal(
        renderObject.size.center(Offset.zero),
      );
      if (bottomMost == null || center.dy > bottomMost.dy) {
        bottomMost = center;
      }
    }
  }
  expect(bottomMost, isNotNull);
  return bottomMost!;
}

Future<void> _tapBottomTab(WidgetTester tester, String label) async {
  await tester.tapAt(_bottomNavCenter(tester, label));
  await _pumpFrames(tester);
}

Future<void> Function({required void Function(PushDeepLink link) onDeepLink})
_capturePushCallback(void Function(void Function(PushDeepLink link)) onCapture) {
  return ({required void Function(PushDeepLink link) onDeepLink}) async {
    onCapture(onDeepLink);
  };
}

Widget _buildShellApp(
  StorageService storage, {
  void Function(void Function(PushDeepLink link))? onCaptureDeepLink,
}) {
  return ChangeNotifierProvider<ThemeNotifier>(
    create: (_) => ThemeNotifier(storage.themeMode),
    child: MaterialApp(
      theme: AppTheme.light,
      home: MainShell(
        storage: storage,
        initializePush: _capturePushCallback((cb) {
          onCaptureDeepLink?.call(cb);
        }),
      ),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'bottom bar shows Home, Apply, Results, Portfolio, Accounts left to right and switches tabs',
    (tester) async {
      _setPhoneViewport(tester);
      final storage = await _createTestStorage();

      await tester.pumpWidget(_buildShellApp(storage));
      await _pumpFrames(tester);

      const labels = ['Home', 'Apply', 'Results', 'Portfolio', 'Accounts'];
      final centers = [
        for (final label in labels) _bottomNavCenter(tester, label),
      ];
      for (var i = 0; i < centers.length - 1; i++) {
        expect(
          centers[i].dx,
          lessThan(centers[i + 1].dx),
          reason: '${labels[i]} should appear to the left of ${labels[i + 1]}',
        );
      }

      expect(find.byType(DashboardScreen), findsOneWidget);
      expect(find.byType(BulkApplyScreen), findsNothing);
      expect(find.byType(BulkResultScreen), findsNothing);
      expect(find.byType(PortfolioScreen), findsNothing);
      expect(find.byType(AccountsScreen), findsNothing);

      await _tapBottomTab(tester, 'Apply');
      expect(find.byType(BulkApplyScreen), findsOneWidget);
      expect(find.byType(DashboardScreen), findsNothing);

      await _tapBottomTab(tester, 'Results');
      expect(find.byType(BulkResultScreen), findsOneWidget);
      expect(find.byType(BulkApplyScreen), findsNothing);

      await _tapBottomTab(tester, 'Portfolio');
      expect(find.byType(PortfolioScreen), findsOneWidget);
      expect(find.byType(BulkResultScreen), findsNothing);

      await _tapBottomTab(tester, 'Accounts');
      expect(find.byType(AccountsScreen), findsOneWidget);
      expect(find.byType(PortfolioScreen), findsNothing);

      await _tapBottomTab(tester, 'Home');
      expect(find.byType(DashboardScreen), findsOneWidget);
      expect(find.byType(AccountsScreen), findsNothing);

      expect(tester.takeException(), isNull);
      await _unmountAndFlush(tester);
    },
  );

  testWidgets(
    'Settings and Calendar open from header as pushed pages and return to the same tab',
    (tester) async {
      _setPhoneViewport(tester);
      final storage = await _createTestStorage();

      await tester.pumpWidget(_buildShellApp(storage));
      await _pumpFrames(tester);

      expect(find.byType(DashboardScreen), findsOneWidget);

      await tester.tap(find.byTooltip('Settings'));
      await _pumpFrames(tester);
      expect(find.byType(SettingsScreen), findsOneWidget);
      expect(find.byType(DashboardScreen), findsNothing);

      await tester.binding.handlePopRoute();
      await _pumpFrames(tester);
      expect(find.byType(SettingsScreen), findsNothing);
      expect(find.byType(DashboardScreen), findsOneWidget);

      await tester.tap(find.byTooltip('Calendar'));
      await _pumpFrames(tester);
      expect(find.byType(CalendarScreen), findsOneWidget);
      expect(find.byType(DashboardScreen), findsNothing);

      await tester.binding.handlePopRoute();
      await _pumpFrames(tester);
      expect(find.byType(CalendarScreen), findsNothing);
      expect(find.byType(DashboardScreen), findsOneWidget);

      expect(tester.takeException(), isNull);
      await _unmountAndFlush(tester);
    },
  );

  testWidgets('system back from Portfolio returns to Home', (tester) async {
    _setPhoneViewport(tester);
    final storage = await _createTestStorage();

    await tester.pumpWidget(_buildShellApp(storage));
    await _pumpFrames(tester);

    await _tapBottomTab(tester, 'Portfolio');
    expect(find.byType(PortfolioScreen), findsOneWidget);
    expect(find.byType(DashboardScreen), findsNothing);

    await tester.binding.handlePopRoute();
    await _pumpFrames(tester);

    expect(find.byType(DashboardScreen), findsOneWidget);
    expect(find.byType(PortfolioScreen), findsNothing);
    expect(tester.takeException(), isNull);
    await _unmountAndFlush(tester);
  });

  testWidgets(
    'PushDeepLink opens Results for ipo_result and Apply for ipo_open',
    (tester) async {
      _setPhoneViewport(tester);
      final storage = await _createTestStorage();
      await storage.saveAccount(
        const Account(
          id: 'fake-nav-1',
          name: 'Fake Verified Account',
          boid: '00000001',
          demat: '1300000000000001',
          dpClientId: '146',
          dpName: 'Fake Test Capital',
          username: 'fakeuser1',
          crn: 'FAKECRN1',
          pin: '1234',
          password: 'fakepw1',
          isVerified: true,
          isActive: true,
        ),
      );
      void Function(PushDeepLink link)? onDeepLink;

      await tester.pumpWidget(
        _buildShellApp(storage, onCaptureDeepLink: (cb) => onDeepLink = cb),
      );
      await _pumpFrames(tester);

      expect(onDeepLink, isNotNull);

      onDeepLink!(
        const PushDeepLink(
          type: 'ipo_result',
          issueId: '',
          symbol: '',
        ),
      );
      await _pumpFrames(tester);
      expect(find.byType(BulkResultScreen), findsOneWidget);
      expect(find.byType(DashboardScreen), findsNothing);

      onDeepLink!(
        const PushDeepLink(
          type: 'ipo_open',
          issueId: 'fake-open-id',
          symbol: 'FOPN',
        ),
      );
      await _pumpFrames(tester);
      expect(find.byType(BulkApplyScreen), findsOneWidget);
      expect(find.byType(BulkResultScreen), findsNothing);

      expect(tester.takeException(), isNull);
      await _unmountAndFlush(tester);
    },
  );

  testWidgets(
    'with no accounts, Add account on Apply opens Accounts',
    (tester) async {
      _setPhoneViewport(tester);
      final storage = await _createTestStorage();

      await tester.pumpWidget(_buildShellApp(storage));
      await _pumpFrames(tester);

      await _tapBottomTab(tester, 'Apply');
      expect(find.byType(BulkApplyScreen), findsOneWidget);

      await tester.tap(find.text('Add account'));
      await _pumpFrames(tester);

      expect(find.byType(AccountsScreen), findsOneWidget);
      expect(find.byType(BulkApplyScreen), findsNothing);
      expect(tester.takeException(), isNull);
      await _unmountAndFlush(tester);
    },
  );

  testWidgets(
    'Portfolio refreshes while mounted when a trade is saved from another tab',
    (tester) async {
      _setPhoneViewport(tester);
      final storage = await _createTestStorage();

      await tester.pumpWidget(_buildShellApp(storage));
      await _pumpFrames(tester);

      await _tapBottomTab(tester, 'Portfolio');
      expect(find.byType(PortfolioScreen), findsOneWidget);

      await _tapBottomTab(tester, 'Results');
      expect(find.byType(BulkResultScreen), findsOneWidget);

      await storage.saveTrade(
        AllotedTrade(
          id: 'fake-trade-mounted-1',
          accountId: '',
          accountName: '',
          ipoId: 'fake-ipo-mounted-1',
          companyName: 'Fake Mounted Refresh Hydro Ltd',
          symbol: 'FMRH',
          ipoType: 'IPO',
          sharesAllotted: 10,
          issuePrice: 100,
          allotedDate: DateTime(2026, 12, 1),
        ),
      );
      await _pumpFrames(tester);

      await _tapBottomTab(tester, 'Portfolio');
      expect(find.byType(PortfolioScreen), findsOneWidget);
      expect(find.text('Fake Mounted Refresh Hydro Ltd'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await _unmountAndFlush(tester);
    },
  );
}

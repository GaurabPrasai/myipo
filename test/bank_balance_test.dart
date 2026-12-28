import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myipo/models/account.dart';
import 'package:myipo/models/bank_balance.dart';
import 'package:myipo/models/ipo.dart';
import 'package:myipo/screens/accounts_screen.dart';
import 'package:myipo/screens/bulk_apply_screen.dart';
import 'package:myipo/services/storage_service.dart';
import 'package:myipo/theme/app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<StorageService> _reopen() async => StorageService.createForTesting(
  prefs: await SharedPreferences.getInstance(),
  secure: const FlutterSecureStorage(),
);

Future<StorageService> _freshStorage() {
  SharedPreferences.setMockInitialValues({});
  FlutterSecureStorage.setMockInitialValues({});
  return _reopen();
}

Account _account(String id, String name, String suffix) => Account(
  id: id,
  name: name,
  boid: '0000000$suffix',
  demat: '130000000000000$suffix',
  dpClientId: '146',
  username: 'fakeuser$suffix',
  crn: 'FAKECRN$suffix',
  pin: '1234',
  password: 'fakepw$suffix',
  isVerified: true,
);

BankBalance _balance(double amount) =>
    BankBalance(amount: amount, updatedAt: DateTime(2026, 12, 28));

Ipo _openIpo() {
  final now = DateTime.now();
  return Ipo.fromJson({
    'id': '900',
    'companyName': 'Fake Hydro',
    'symbol': 'FHL',
    'type': 'IPO',
    'openDate': now.subtract(const Duration(days: 1)).toIso8601String(),
    'closeDate': now.add(const Duration(days: 2)).toIso8601String(),
    'sharePrice': 100,
    'minShares': 10,
    'maxShares': 100,
    'status': 'open',
  });
}

void _phone(WidgetTester tester, [Size size = const Size(390, 844)]) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

Future<void> _frames(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('BankBalance', () {
    test('shortfall covers the exact, short and enough cases', () {
      expect(_balance(1000).shortfallFor('900', 1000), 0);
      expect(_balance(999).shortfallFor('900', 1000), 1);
      expect(_balance(5000).shortfallFor('900', 1000), 0);
    });

    test('a hold lowers what is left for other IPOs, not for its own', () {
      final balance = _balance(1500).withHold('900', 1000);
      expect(balance.available, 500);
      expect(balance.shortfallFor('901', 1000), 500);
      expect(balance.shortfallFor('900', 1000), 0);
      expect(balance.withHold('900', 1000).held, 1000);
    });

    test('available never goes below zero', () {
      expect(_balance(500).withHold('900', 1000).available, 0);
    });

    test('damaged rows read as no balance', () {
      expect(BankBalance.tryParse(null), isNull);
      expect(BankBalance.tryParse({'amount': 'x'}), isNull);
      expect(
        BankBalance.tryParse({'amount': -1, 'updatedAt': '2026-12-28'}),
        isNull,
      );
    });
  });

  group('storage', () {
    test('keeps balances out of SharedPreferences and reloads them', () async {
      final storage = await _freshStorage();
      await storage.saveBankBalance('a', _balance(98765));
      await storage.holdBankBalance('a', '900', 1000);
      await storage.holdBankBalance('unknown', '900', 1000);

      final prefs = await SharedPreferences.getInstance();
      expect(
        prefs.getKeys().map((k) => '${prefs.get(k)}').join(),
        isNot(contains('98765')),
      );

      final reopened = await _reopen();
      expect(reopened.getBankBalance('a')!.available, 97765);
      expect(reopened.getBankBalance('unknown'), isNull);
    });

    test('deleting the account or clearing all data drops balances', () async {
      final storage = await _freshStorage();
      await storage.saveAccount(_account('a', 'Fake Alpha', '1'));
      await storage.saveBankBalance('a', _balance(1));
      await storage.saveBankBalance('b', _balance(2));

      await storage.deleteAccount('a');
      expect((await _reopen()).getBankBalance('a'), isNull);
      expect((await _reopen()).getBankBalance('b'), isNotNull);

      await storage.clearAll();
      expect(storage.getBankBalance('b'), isNull);
      expect((await _reopen()).getBankBalance('b'), isNull);
    });
  });

  testWidgets('Accounts tab enters, shows and removes a balance', (
    tester,
  ) async {
    _phone(tester, const Size(320, 640));
    final storage = await _freshStorage();
    await storage.saveAccount(_account('a', 'Fake Alpha', '1'));
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: AccountsScreen(storage: storage),
      ),
    );
    await tester.pumpAndSettle();

    final row = find.byKey(const ValueKey('bank_balance_a'));
    await tester.scrollUntilVisible(row, 100);
    expect(find.text('Add bank balance'), findsOneWidget);
    await tester.tap(row);
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('bank_balance_field')),
      '5000',
    );
    await tester.pump();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    expect(storage.getBankBalance('a')!.amount, 5000);
    expect(find.textContaining('Bank balance Rs 5,000'), findsOneWidget);

    await tester.tap(row);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove balance'));
    await tester.pumpAndSettle();
    expect(storage.getBankBalance('a'), isNull);
    expect(find.text('Add bank balance'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Bulk apply warns only about low entered balances and still '
      'lets the user continue', (tester) async {
    _phone(tester);
    final storage = await _freshStorage();
    await storage.saveAccount(_account('a', 'Fake Alpha', '1'));
    await storage.saveAccount(_account('b', 'Fake Beta', '2'));
    await storage.saveAccount(_account('c', 'Fake Gamma', '3'));
    await storage.saveBankBalance('a', _balance(400));
    await storage.saveBankBalance('b', _balance(1000));

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: BulkApplyScreen(
          storage: storage,
          prefillIpo: ValueNotifier<Ipo?>(_openIpo()),
        ),
      ),
    );
    await _frames(tester);

    const message = 'Fake Alpha has Rs 400, needs Rs 600 more.';
    expect(find.text('Bank balance looks too low'), findsOneWidget);
    expect(find.text(message), findsOneWidget);

    await tester.tap(find.text('Review'));
    await _frames(tester);
    expect(
      find.text('$message\nThe bank may reject these applications.'),
      findsOneWidget,
    );
    final applyNow = tester.widget<ElevatedButton>(
      find.widgetWithText(ElevatedButton, 'Apply now'),
    );
    expect(applyNow.onPressed, isNotNull);
    await tester.tap(find.text('Cancel'));
    await _frames(tester);

    await storage.saveBankBalance('a', _balance(1000));
    await _frames(tester);
    expect(find.text('Bank balance looks too low'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await _frames(tester);
  });
}

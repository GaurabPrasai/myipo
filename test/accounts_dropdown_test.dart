import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myipo/models/account.dart';
import 'package:myipo/models/ipo.dart';
import 'package:myipo/screens/bulk_apply_screen.dart';
import 'package:myipo/services/storage_service.dart';
import 'package:myipo/theme/app_theme.dart';
import 'package:myipo/widgets/shared_widgets.dart';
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

Future<void> _tapDropdownHeader(WidgetTester tester, Finder dropdown) {
  return tester.tapAt(tester.getTopLeft(dropdown) + const Offset(24, 24));
}

Future<void> _unmountAndFlush(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await _pumpFrames(tester, 5);
}

Account _fakeVerifiedAccount({
  required String id,
  required String name,
  required String suffix,
  bool passwordExpired = false,
}) {
  return Account(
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
    isActive: true,
    passwordExpired: passwordExpired,
  );
}

class _DropdownHost extends StatefulWidget {
  final List<String> toggledIds;
  const _DropdownHost({required this.toggledIds});

  @override
  State<_DropdownHost> createState() => _DropdownHostState();
}

class _DropdownHostState extends State<_DropdownHost> {
  bool _expanded = false;
  final Set<String> _selected = {'a', 'b'};

  @override
  Widget build(BuildContext context) {
    return AccountsDropdownCard(
      selectedCount: _selected.length,
      totalCount: 3,
      summary: 'Fake Alpha, Fake Beta',
      expanded: _expanded,
      onToggleExpanded: () => setState(() => _expanded = !_expanded),
      picks: [
        AccountPick(
          id: 'a',
          name: 'Fake Alpha',
          selected: _selected.contains('a'),
        ),
        AccountPick(
          id: 'b',
          name: 'Fake Beta',
          selected: _selected.contains('b'),
        ),
        const AccountPick(
          id: 'x',
          name: 'Fake Problem',
          selected: false,
          problem: 'Password expired',
        ),
      ],
      onToggleAccount: (id) {
        widget.toggledIds.add(id);
        setState(() {
          if (!_selected.remove(id)) {
            _selected.add(id);
          }
        });
      },
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'AccountsDropdownCard opens, preserves toggles across collapse/reopen, and blocks problem picks',
    (tester) async {
      _setPhoneViewport(tester);
      final toggledIds = <String>[];

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: _DropdownHost(toggledIds: toggledIds),
            ),
          ),
        ),
      );
      await _pumpFrames(tester);

      expect(find.byKey(const ValueKey('account_pick_a')), findsNothing);
      expect(find.byKey(const ValueKey('account_pick_b')), findsNothing);
      expect(find.byKey(const ValueKey('account_pick_x')), findsNothing);
      expect(find.text('2 of 3 accounts'), findsOneWidget);
      expect(find.text('Fake Alpha, Fake Beta'), findsOneWidget);

      final dropdown = find.byKey(const ValueKey('accounts_dropdown'));
      await _tapDropdownHeader(tester, dropdown);
      await _pumpFrames(tester);

      expect(find.byKey(const ValueKey('account_pick_a')), findsOneWidget);
      expect(find.byKey(const ValueKey('account_pick_b')), findsOneWidget);
      expect(find.byKey(const ValueKey('account_pick_x')), findsOneWidget);
      expect(find.text('Password expired'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('account_pick_x')));
      await _pumpFrames(tester);
      expect(toggledIds, isEmpty);
      expect(find.text('2 of 3 accounts'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('account_pick_a')));
      await _pumpFrames(tester);
      expect(toggledIds, ['a']);
      expect(find.text('1 of 3 accounts'), findsOneWidget);

      await _tapDropdownHeader(tester, dropdown);
      await _pumpFrames(tester);
      expect(find.byKey(const ValueKey('account_pick_a')), findsNothing);
      expect(find.byKey(const ValueKey('account_pick_x')), findsNothing);
      expect(find.text('1 of 3 accounts'), findsOneWidget);

      await _tapDropdownHeader(tester, dropdown);
      await _pumpFrames(tester);
      expect(find.byKey(const ValueKey('account_pick_a')), findsOneWidget);
      expect(find.text('1 of 3 accounts'), findsOneWidget);
      expect(
        tester
            .widget<Semantics>(find.byKey(const ValueKey('account_pick_a')))
            .properties
            .checked,
        isFalse,
      );
      expect(
        tester
            .widget<Semantics>(find.byKey(const ValueKey('account_pick_b')))
            .properties
            .checked,
        isTrue,
      );

      expect(tester.takeException(), isNull);
      await _unmountAndFlush(tester);
    },
  );

  testWidgets(
    'BulkApplyScreen collapses accounts by default, updates count on toggle, and shows Password expired reason',
    (tester) async {
      _setPhoneViewport(tester);
      final storage = await _createTestStorage();

      await storage.saveAccount(
        _fakeVerifiedAccount(id: 'fake-1', name: 'Fake Account One', suffix: '1'),
      );
      await storage.saveAccount(
        _fakeVerifiedAccount(id: 'fake-2', name: 'Fake Account Two', suffix: '2'),
      );
      await storage.saveAccount(
        _fakeVerifiedAccount(
          id: 'fake-3',
          name: 'Fake Expired Account',
          suffix: '3',
          passwordExpired: true,
        ),
      );

      final now = DateTime.now();
      final today = DateTime(now.year, now.month, now.day);
      await storage.cacheOpenIpos([
        Ipo(
          id: 'fake-open-ipo-1',
          companyName: 'Fake Hydropower Co Ltd',
          symbol: 'FHCL',
          type: 'IPO',
          openDate: today.subtract(const Duration(days: 1)),
          closeDate: today.add(const Duration(days: 3)),
          sharePrice: 100,
          minShares: 10,
          status: 'open',
        ),
      ]);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: BulkApplyScreen(storage: storage),
        ),
      );
      await _pumpFrames(tester);

      expect(find.text('2 of 3 accounts'), findsOneWidget);
      expect(find.byKey(const ValueKey('account_pick_fake-1')), findsNothing);
      expect(find.byKey(const ValueKey('account_pick_fake-2')), findsNothing);
      expect(find.byKey(const ValueKey('account_pick_fake-3')), findsNothing);

      final dropdown = find.byKey(const ValueKey('accounts_dropdown'));
      await tester.ensureVisible(dropdown);
      await _pumpFrames(tester, 2);
      await _tapDropdownHeader(tester, dropdown);
      await _pumpFrames(tester);

      expect(find.byKey(const ValueKey('account_pick_fake-1')), findsOneWidget);
      expect(find.byKey(const ValueKey('account_pick_fake-2')), findsOneWidget);
      expect(find.byKey(const ValueKey('account_pick_fake-3')), findsOneWidget);
      expect(find.text('Password expired'), findsOneWidget);

      final pick1 = find.byKey(const ValueKey('account_pick_fake-1'));
      await tester.ensureVisible(pick1);
      await _pumpFrames(tester, 2);
      await tester.tap(pick1);
      await _pumpFrames(tester);

      expect(find.text('1 of 3 accounts'), findsOneWidget);

      await tester.ensureVisible(dropdown);
      await _pumpFrames(tester, 2);
      await _tapDropdownHeader(tester, dropdown);
      await _pumpFrames(tester);

      expect(find.byKey(const ValueKey('account_pick_fake-1')), findsNothing);
      expect(find.text('1 of 3 accounts'), findsOneWidget);

      await _tapDropdownHeader(tester, dropdown);
      await _pumpFrames(tester);

      expect(find.byKey(const ValueKey('account_pick_fake-1')), findsOneWidget);
      expect(find.text('1 of 3 accounts'), findsOneWidget);
      expect(find.text('Password expired'), findsOneWidget);
      expect(
        tester
            .widget<Semantics>(find.byKey(const ValueKey('account_pick_fake-1')))
            .properties
            .checked,
        isFalse,
      );
      expect(
        tester
            .widget<Semantics>(find.byKey(const ValueKey('account_pick_fake-2')))
            .properties
            .checked,
        isTrue,
      );

      expect(tester.takeException(), isNull);
      await _unmountAndFlush(tester);
    },
  );
}

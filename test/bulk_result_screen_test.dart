import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:myipo/models/account.dart';
import 'package:myipo/models/ipo.dart';
import 'package:myipo/screens/bulk_result_screen.dart';
import 'package:myipo/services/headless_scraper.dart';
import 'package:myipo/services/ipo_api_service.dart';
import 'package:myipo/services/storage_service.dart';
import 'package:myipo/widgets/undecided_results.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Answers every scraper call with one published IPO.
class _FakeScraper implements HeadlessScraper {
  @override
  dynamic noSuchMethod(Invocation invocation) => Future<dynamic>.value({
    'body': {
      'companyShareList': [
        {'id': 1, 'name': 'Test Hydro', 'scrip': 'TEST', 'isFileUploaded': true},
      ],
    },
  });
}

/// MeroShare replies for one account, in the order the accounts are checked.
enum _Reply { allotted, notAllotted, neverApplied, serverError }

http.Client _meroShare(List<_Reply> replies) {
  var next = 0;
  late _Reply current;
  return MockClient((request) async {
    if (request.url.path.endsWith('/active/search/')) {
      current = replies[next++];
      return switch (current) {
        _Reply.serverError => http.Response('down', 500),
        _Reply.neverApplied => http.Response(jsonEncode({'object': []}), 200),
        _ => http.Response(
          jsonEncode({
            'object': [
              {'companyShareId': 1, 'applicantFormId': 7},
            ],
          }),
          200,
        ),
      };
    }
    return http.Response(
      jsonEncode(
        current == _Reply.allotted
            ? {'statusName': 'ALLOTED', 'receivedKitta': 10}
            : {'statusName': 'NOT ALLOTED'},
      ),
      200,
    );
  });
}

/// Checks one account per reply, leaving the result popup open.
Future<void> _check(WidgetTester tester, List<_Reply> replies) async {
  // Wide enough for the test font, whose glyphs are all square.
  tester.view.physicalSize = const Size(600, 1600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  final storage = await StorageService.getInstance();
  for (var i = 0; i < replies.length; i++) {
    await storage.saveAccount(
      Account(
        id: '$i',
        name: 'Person $i',
        boid: '000000000000000$i',
        crn: 'crn',
        pin: '1234',
        bankId: '1',
      ),
    );
  }

  final client = _meroShare(replies);
  await http.runWithClient(() async {
    await tester.pumpWidget(
      MaterialApp(home: BulkResultScreen(storage: storage)),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byType(ElevatedButton));
    await tester.pumpAndSettle();
  }, () => client);
}

Finder _inPopup(Finder finder) =>
    find.descendant(of: find.byType(BottomSheet), matching: finder);

/// The popup total shown under [label].
Finder _total(String label, String value) => find.descendant(
  of: find.ancestor(of: find.text(label), matching: find.byType(Column)).first,
  matching: find.text(value),
);

/// The heading total beside [label].
Finder _groupTotal(String label, String value) => find.descendant(
  of: find.ancestor(of: find.text(label), matching: find.byType(Row)).first,
  matching: find.text(value),
);

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await (await StorageService.getInstance()).clearAll();
    HeadlessScraper.instance = _FakeScraper();
    IpoApiService.instance.token = 'token';
  });

  test('only a not_allotted status means not allotted', () {
    IpoOutcome outcome(String status) => IpoResult(
      accountId: 'a',
      ipoId: '1',
      isAllotted: status == 'allotted',
      status: status,
    ).outcome;

    expect(outcome('allotted'), IpoOutcome.allotted);
    expect(outcome('not_allotted'), IpoOutcome.notAllotted);
    expect(outcome('not_applied'), IpoOutcome.didNotApply);
    expect(outcome('error'), IpoOutcome.checkFailed);
    expect(outcome('pending'), IpoOutcome.pending);
    expect(outcome('something new'), IpoOutcome.checkFailed);
  });

  testWidgets('an allotted account shows its shares', (tester) async {
    await _check(tester, [_Reply.allotted]);

    expect(find.text('Congratulations!'), findsOneWidget);
    expect(_total('Allotted', '1'), findsOneWidget);
    expect(_total('Not Allotted', '0'), findsOneWidget);
    expect(_inPopup(find.textContaining('10 shares')), findsOneWidget);
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    expect(find.text('10'), findsOneWidget);
  });

  testWidgets('a rejected account shows as not allotted', (tester) async {
    await _check(tester, [_Reply.notAllotted]);

    expect(find.text('Better Luck Next Time'), findsOneWidget);
    expect(_total('Not Allotted', '1'), findsOneWidget);
    expect(_inPopup(find.textContaining('Not allotted')), findsOneWidget);
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    expect(find.text('Not allotted'), findsOneWidget);
  });

  for (final (reply, label) in [
    (_Reply.neverApplied, 'Did not apply'),
    (_Reply.serverError, 'Check failed'),
  ]) {
    testWidgets('$label is not counted as not allotted', (tester) async {
      await _check(tester, [reply]);

      expect(find.text('No Allotment Result'), findsOneWidget);
      expect(_total('Not Allotted', '0'), findsOneWidget);
      expect(_groupTotal(label.toUpperCase(), '1'), findsOneWidget);
      expect(_inPopup(find.text(label)), findsOneWidget);
      expect(find.textContaining('Not allotted'), findsNothing);
      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();
      expect(find.text(label), findsOneWidget);
      expect(find.textContaining('Not allotted'), findsNothing);
    });
  }

  testWidgets('a pending result gets its own group', (tester) async {
    const account = Account(
      id: 'a',
      name: 'Person',
      boid: '0000000000000000',
      crn: 'crn',
      pin: '1234',
      bankId: '1',
    );
    await tester.pumpWidget(
      const MaterialApp(
        home: Material(
          child: UndecidedResults(
            accounts: [account],
            results: {
              'a': IpoResult(
                accountId: 'a',
                ipoId: '1',
                isAllotted: false,
                status: 'pending',
              ),
            },
          ),
        ),
      ),
    );

    expect(_groupTotal('RESULT PENDING', '1'), findsOneWidget);
    expect(find.text('Result pending'), findsOneWidget);
    expect(find.text('CHECK FAILED'), findsNothing);
  });

  testWidgets('a mixed check totals each outcome separately', (tester) async {
    await _check(tester, [
      _Reply.allotted,
      _Reply.notAllotted,
      _Reply.notAllotted,
      _Reply.neverApplied,
      _Reply.serverError,
      _Reply.serverError,
      _Reply.serverError,
    ]);

    expect(_total('Allotted', '1'), findsOneWidget);
    expect(_total('Not Allotted', '2'), findsOneWidget);
    expect(_groupTotal('DID NOT APPLY', '1'), findsOneWidget);
    expect(_groupTotal('CHECK FAILED', '3'), findsOneWidget);
    expect(_inPopup(find.textContaining('Not allotted')), findsNWidgets(2));
  });
}

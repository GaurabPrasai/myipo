import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:myipo/models/account.dart';
import 'package:myipo/models/ipo.dart';
import 'package:myipo/services/result_checker.dart';

// Made-up accounts. DP code 11200 is client id 146 in the bundled list.
Account account(String username, {String dp = '11200'}) => Account(
  id: 'acc-$username',
  name: username,
  boid: '130$dp$username',
  crn: 'crn',
  pin: '1234',
  bankId: 'NIC',
);

Ipo ipo(String name, String scrip) => Ipo(
  id: '300',
  companyName: name,
  symbol: scrip,
  type: 'IPO',
  openDate: DateTime(2026),
  closeDate: DateTime(2026),
  sharePrice: 100,
  minShares: 10,
  status: 'result_out',
);

final himParbat = ipo(
  'Him Parbat Hydropower Limited (For General Public)',
  'HPHL',
);

Map<String, dynamic> application({
  String scrip = 'HPHL',
  String name = 'Him Parbat Hydropower Limited',
  String subGroup = 'For General Public',
  int formId = 1,
}) => {
  'applicantFormId': formId,
  'companyShareId': 777, // Never equal to the result site's id.
  'scrip': scrip,
  'companyName': name,
  'subGroup': subGroup,
};

/// Stands in for MeroShare. The token is the username, so every later request
/// shows whose login it used.
class FakeMeroShare {
  final Map<String, Map<String, dynamic>> details; // username -> detail
  final Map<String, dynamic> loginBody;
  final int loginStatus, migratedStatus;
  final List<Map<String, dynamic>> active, migrated;
  final logins = <Map<String, dynamic>>[];
  final paths = <String>[];
  int inFlight = 0, maxInFlight = 0;

  FakeMeroShare({
    this.details = const {},
    this.loginBody = const {},
    this.loginStatus = 200,
    this.migratedStatus = 200,
    List<Map<String, dynamic>>? active,
    this.migrated = const [],
  }) : active = active ?? [application()];

  ResultChecker checker({String? password = 'pw'}) => ResultChecker(
    client: MockClient(_handle),
    readPassword: (_) async => password,
  );

  Future<http.Response> _handle(http.Request r) async {
    inFlight++;
    if (inFlight > maxInFlight) maxInFlight = inFlight;
    await Future<void>.delayed(const Duration(milliseconds: 2));
    inFlight--;

    final path = r.url.path.replaceFirst('/api/meroShare', '');
    paths.add(path);
    final user = r.headers['Authorization'];
    http.Response json(Object body, [int status = 200]) =>
        http.Response(jsonEncode(body), status);

    if (path == '/auth/') {
      final body = jsonDecode(r.body) as Map<String, dynamic>;
      logins.add(body);
      return http.Response(
        jsonEncode(loginBody),
        loginStatus,
        headers: {'authorization': body['username'] as String},
      );
    }
    if (path == '/capital/') {
      return json([
        {'code': '99900', 'id': 5000, 'name': 'NEW DP'},
      ]);
    }
    if (path == '/applicantForm/active/search/')
      return json({'object': active});
    if (path == '/migrated/applicantForm/search/') {
      return json({'object': migrated}, migratedStatus);
    }
    if (path.contains('/report/')) return json(details[user]!);
    return http.Response('', 404);
  }
}

void main() {
  test('checks every account with its own login in one call', () async {
    final server = FakeMeroShare(
      details: {
        '00000001': {'statusName': 'Alloted', 'receivedKitta': 10},
        '00000002': {'statusName': 'Not Alloted', 'receivedKitta': 0},
        '00000003': {'statusName': 'Verified'},
        '00000004': {'statusName': 'Rejected'},
        '00000005': {'statusName': 'Not Alloted'},
      },
    );
    final results = <String, IpoResult>{};
    await server.checker().checkAll(
      accounts: [for (var i = 1; i <= 5; i++) account('0000000$i')],
      ipo: himParbat,
      onResult: (r) => results[r.accountId] = r,
    );

    expect(results['acc-00000001']!.isAllotted, isTrue);
    expect(results['acc-00000001']!.allottedShares, 10);
    expect(results.values.map((r) => r.isAllotted).where((a) => a).length, 1);
    expect(results['acc-00000002']!.status, 'not_allotted');
    expect(results['acc-00000003']!.status, 'pending');
    expect(results['acc-00000004']!.message, 'Application was rejected');
    expect(server.logins.map((l) => l['username']).toSet().length, 5);
    expect(server.logins.first['clientId'], '146');
    expect(server.maxInFlight, lessThanOrEqualTo(3));
  });

  test('a rejected login is an error, and is tried only once', () async {
    final server = FakeMeroShare(loginStatus: 401);
    final r = await server.checker().check(
      account: account('00000001'),
      ipo: himParbat,
    );
    expect(r.status, 'error');
    expect(r.message, 'MeroShare rejected this login');
    expect(server.logins.length, 1);
  });

  test('an expired password is reported', () async {
    final server = FakeMeroShare(loginBody: {'passwordExpired': true});
    final r = await server.checker().check(
      account: account('00000001'),
      ipo: himParbat,
    );
    expect(r.message, 'MeroShare password has expired');
  });

  test('a missing password never contacts MeroShare', () async {
    final server = FakeMeroShare();
    final r = await server
        .checker(password: null)
        .check(account: account('00000001'), ipo: himParbat);
    expect(r.status, 'error');
    expect(r.message, contains('password'));
    expect(server.paths, isEmpty);
  });

  test('no connection is an error, not "not allotted"', () async {
    final checker = ResultChecker(
      client: MockClient((_) async => throw http.ClientException('offline')),
      readPassword: (_) async => 'pw',
    );
    final r = await checker.check(account: account('00000001'), ipo: himParbat);
    expect(r.status, 'error');
    expect(r.message, 'Could not reach MeroShare');
  });

  test('looks up a DP that is not in the bundled list', () async {
    final server = FakeMeroShare(
      details: {
        '00000001': {'statusName': 'Not Alloted'},
      },
    );
    await server.checker().check(
      account: account('00000001', dp: '99900'),
      ipo: himParbat,
    );
    expect(server.logins.single['clientId'], '5000');
  });

  test('finds older applications in the migrated list', () async {
    final server = FakeMeroShare(
      active: [],
      migrated: [application(formId: 9)],
      details: {
        '00000001': {'statusName': 'Alloted', 'receivedKitta': '20'},
      },
    );
    final r = await server.checker().check(
      account: account('00000001'),
      ipo: himParbat,
    );
    expect(r.allottedShares, 20);
    expect(server.paths.last, '/migrated/applicantForm/report/9');
  });

  test('not applied', () async {
    final none = FakeMeroShare(active: []);
    final r = await none.checker().check(
      account: account('00000001'),
      ipo: himParbat,
    );
    expect(r.status, 'not_applied');
    expect(r.message, isNull);

    final broken = FakeMeroShare(active: [], migratedStatus: 500);
    final r2 = await broken.checker().check(
      account: account('00000001'),
      ipo: himParbat,
    );
    expect(r2.status, 'not_applied');
    expect(r2.message, isNotNull);
  });

  group('findApplication', () {
    test('separates categories that share a symbol', () {
      final general = application(formId: 1);
      final foreign = application(formId: 2, subGroup: 'Foreign Employment');
      final foreignIpo = ipo(
        'Him Parbat Hydropower Limited (For Foreign Employment)',
        'HPHL',
      );
      expect(findApplication([foreign, general], himParbat), general);
      expect(findApplication([general, foreign], foreignIpo), foreign);
      expect(findApplication([general], foreignIpo), isNull);
    });

    test('falls back to the name when the symbols differ', () {
      final app = application(
        scrip: 'SUKHEL',
        name: 'Suryakunda Hydro Electric Limited',
      );
      final public = ipo(
        'Suryakunda Hydro Electric Ltd. (For General Public)',
        'SURYAKUND',
      );
      expect(findApplication([app], public), app);
    });

    test('does not confuse debentures that differ by rate', () {
      final app = application(scrip: 'X', name: '6.25% Prime Bank Debenture');
      expect(
        findApplication([app], ipo('62.5% Prime Bank Debenture', 'Y')),
        isNull,
      );
    });
  });
}

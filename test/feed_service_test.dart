import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:myipo/models/ipo.dart';
import 'package:myipo/services/feed_service.dart';
import 'package:myipo/services/storage_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('parses /v1/issues, caches upcoming/results, and falls back offline', () async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final storage = await StorageService.createForTesting(
      prefs: prefs,
      secure: const FlutterSecureStorage(),
    );
    final now = DateTime(2026, 12, 22, 10);

    final online = FeedService(
      baseUrl: 'https://myipo-api.example.workers.dev',
      now: () => now,
      client: MockClient((request) async {
        expect(request.url.path, '/v1/issues');
        return http.Response(
          jsonEncode({
            'updatedAt': '2026-12-22T04:15:00Z',
            'issues': [
              {
                'id': '1',
                'companyName': 'Open Hydro',
                'symbol': 'OPH',
                'type': 'IPO',
                'status': 'open',
                'openDate': '2026-12-20',
                'closeDate': '2026-12-25',
                'sharePrice': 100,
                'minShares': 10,
                'resultAvailable': false,
                'subscriptionRatio': 3.2,
              },
              {
                'id': '2',
                'companyName': 'Soon Bank',
                'symbol': 'SBK',
                'type': 'FPO',
                'status': 'upcoming',
                'openDate': '2026-12-28',
                'closeDate': '2027-01-02',
                'sharePrice': 150,
                'minShares': 10,
                'resultAvailable': false,
              },
              {
                'id': '3',
                'companyName': 'Done Finance',
                'symbol': 'DFN',
                'type': 'IPO',
                'status': 'result_out',
                'openDate': '2026-12-01',
                'closeDate': '2026-12-05',
                'sharePrice': 100,
                'minShares': 10,
                'resultAvailable': true,
              },
            ],
          }),
          200,
        );
      }),
    );

    final result = await online.fetchIssues(storage: storage);
    expect(result.fromCache, isFalse);
    expect(result.open.map((i) => i.id), ['1']);
    expect(result.open.first.subscriptionRatio, 3.2);
    expect(result.upcoming.map((i) => i.id), ['2']);
    expect(result.results.map((i) => i.id), ['3']);

    // Offline fallback returns cached data.
    await Future<void>.delayed(Duration.zero);
    final offline = FeedService(
      baseUrl: 'https://myipo-api.example.workers.dev',
      now: () => now,
      client: MockClient((_) async => http.Response('down', 503)),
    );
    final cached = await offline.fetchIssues(storage: storage);
    expect(cached.fromCache, isTrue);
    expect(cached.open.map((i) => i.id), ['1']);
    expect(cached.upcoming.map((i) => i.id), ['2']);
    expect(cached.results.map((i) => i.id), ['3']);
  });

  test('mergeOpenIpos keeps MeroShare companyShareId authoritative', () {
    final now = DateTime(2026, 12, 22);
    final mero = Ipo(
      id: '790',
      companyName: 'Peak Power Ltd',
      symbol: 'PPL',
      type: 'IPO',
      openDate: DateTime(2026, 12, 20),
      closeDate: DateTime(2026, 12, 25),
      sharePrice: 100,
      minShares: 10,
      status: 'open',
    );
    final feed = Ipo(
      id: 'feed-99',
      companyName: 'Peak Power Ltd',
      symbol: 'PPL',
      type: 'IPO',
      openDate: DateTime(2026, 12, 20),
      closeDate: DateTime(2026, 12, 25),
      sharePrice: 100,
      minShares: 10,
      status: 'open',
      issueManager: 'Test Capital',
      subscriptionRatio: 4.5,
    );

    final merged = FeedService.mergeOpenIpos(
      meroshareOpen: [mero],
      feedOpen: [feed],
      now: now,
    );
    expect(merged, hasLength(1));
    expect(merged.first.id, '790');
    expect(merged.first.issueManager, 'Test Capital');
    expect(merged.first.subscriptionRatio, 4.5);
  });
}

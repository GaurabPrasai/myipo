import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myipo/models/ipo.dart';
import 'package:myipo/services/storage_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

Map<String, dynamic> _ipoJson({
  required String id,
  required String name,
  required String status,
  required DateTime closeDate,
}) => {
  'id': id,
  'companyName': name,
  'symbol': 'TST',
  'type': 'IPO',
  'openDate': DateTime(2026, 6, 14).toIso8601String(),
  'closeDate': closeDate.toIso8601String(),
  'sharePrice': 100,
  'minShares': 10,
  'status': status,
  'resultAvailable': false,
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('prunes stale cached open IPOs like the Mount Everest record', () async {
    final stale = _ipoJson(
      id: '790',
      name: 'Mount Everest Power Development Limited',
      status: 'open',
      closeDate: DateTime(2026, 6, 21, 14, 22, 34),
    );
    final resultOut = _ipoJson(
      id: '791',
      name: 'Closed With Result Ltd',
      status: 'result_out',
      closeDate: DateTime(2026, 12, 25),
    );
    final future = DateTime.now().add(const Duration(days: 1));
    final stillOpen = _ipoJson(
      id: '792',
      name: 'Still Open Ltd',
      status: 'open',
      closeDate: future,
    );

    SharedPreferences.setMockInitialValues({
      'cached_open_ipos': [
        jsonEncode(stale),
        jsonEncode(resultOut),
        jsonEncode(stillOpen),
      ],
      'last_fetch_ts': DateTime.now().millisecondsSinceEpoch,
    });
    FlutterSecureStorage.setMockInitialValues({});

    final storage = await StorageService.getInstance();
    final cached = storage.getCachedOpenIpos();

    expect(cached, isNotNull);
    expect(cached!.map((e) => e.id), ['792']);
    expect(
      cached.any((e) => e.companyName.contains('Mount Everest')),
      isFalse,
    );

    // Stale entries were rewritten out of disk so they cannot resurface.
    final prefs = await SharedPreferences.getInstance();
    await Future<void>.delayed(Duration.zero);
    final persisted = prefs.getStringList('cached_open_ipos') ?? [];
    expect(persisted.length, 1);
    expect(
      persisted.any((e) => e.contains('Mount Everest')),
      isFalse,
    );
  });

  test('cacheOpenIpos only stores issues that are open right now', () async {
    final now = DateTime.now();
    final storage = await StorageService.getInstance();
    final open = Ipo(
      id: '801',
      companyName: 'Open Issue',
      symbol: 'OPN',
      type: 'IPO',
      openDate: now.subtract(const Duration(days: 1)),
      closeDate: now.add(const Duration(days: 2)),
      sharePrice: 100,
      minShares: 10,
      status: 'open',
    );
    final expired = Ipo(
      id: '802',
      companyName: 'Expired Issue',
      symbol: 'EXP',
      type: 'IPO',
      openDate: now.subtract(const Duration(days: 30)),
      closeDate: now.subtract(const Duration(days: 1)),
      sharePrice: 100,
      minShares: 10,
      status: 'open',
    );
    final closed = open.copyWith(id: '803', status: 'closed');

    await storage.cacheOpenIpos([open, expired, closed]);
    final cached = storage.getCachedOpenIpos();
    expect(cached, isNotNull);
    expect(cached!.map((e) => e.id), ['801']);
  });
}

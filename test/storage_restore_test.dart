import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myipo/models/account.dart';
import 'package:myipo/models/guest_boid.dart';
import 'package:myipo/models/holding.dart';
import 'package:myipo/models/portfolio.dart';
import 'package:myipo/services/backup_service.dart';
import 'package:myipo/services/storage_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Fails every write for keys containing [failOn].
class _FlakySecureStorage extends FlutterSecureStorage {
  static String? failOn;
  const _FlakySecureStorage();

  @override
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) {
    final match = failOn;
    if (match != null && key.contains(match)) throw Exception('write failed');
    return super.write(key: key, value: value);
  }
}

Account _account(
  String id, {
  String demat = '1301120012345678',
  String password = 'pw',
}) => Account(
  id: id,
  name: 'Name $id',
  boid: demat.substring(8),
  demat: demat,
  dpClientId: '146',
  username: demat.substring(8),
  crn: 'CRN',
  pin: '1234',
  password: password,
);

AllotedTrade _trade(String id, {String accountId = 'old', String ipo = '9'}) =>
    AllotedTrade(
      id: id,
      accountId: accountId,
      accountName: 'Name',
      ipoId: ipo,
      companyName: 'Test Hydro',
      symbol: 'THL',
      ipoType: 'IPO',
      sharesAllotted: 10,
      issuePrice: 100,
      allotedDate: DateTime(2026, 12, 20),
    );

AccountHoldings _shares(String accountId, {double units = 10, double? cost}) =>
    AccountHoldings(
      accountId: accountId,
      syncedAt: DateTime(2026, 12, 20),
      holdings: [
        Holding(
          symbol: 'THL',
          companyName: 'Test Hydro',
          units: units,
          lastPrice: 300,
          manualWacc: cost,
        ),
      ],
    );

Future<StorageService> _open() async => StorageService.createForTesting(
  prefs: await SharedPreferences.getInstance(),
  secure: const _FlakySecureStorage(),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late StorageService storage;

  setUp(() async {
    _FlakySecureStorage.failOn = null;
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    storage = await _open();
  });

  final backup = BackupData(
    accounts: [_account('old'), _account('b', demat: '1301120087654321')],
    guestBoids: const [
      GuestBoid(id: 'g', label: 'Dad', boid: '1301000000000001'),
    ],
    trades: [_trade('t')],
    holdings: [_shares('old', cost: 100)],
  );

  test('restores onto an empty phone and survives a restart', () async {
    var notified = 0;
    storage.addListener(() => notified++);
    final summary = await storage.restoreBackup(backup);
    expect(notified, 1);
    expect(summary.newAccounts, 2);

    final reopened = await _open();
    expect(reopened.exportBackupData().toJson(), backup.toJson());

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getStringList('nepse_accounts')!.join(), isNot(contains('pw')));
  });

  test('restoring twice adds nothing', () async {
    await storage.restoreBackup(backup);
    final again = await storage.restoreBackup(backup);
    expect(again.newAccounts + again.newGuestBoids + again.newTrades, 0);
    expect(storage.exportBackupData().toJson(), backup.toJson());
  });

  test('matches a re-added account by DEMAT and relinks its trades', () async {
    await storage.saveAccount(_account('new', password: 'newer'));

    expect(storage.previewRestore(backup).existingAccounts, 1);
    await storage.restoreBackup(backup);
    expect(storage.getAccounts().map((a) => a.id), ['new', 'b']);
    expect(storage.getAccount('new')!.password, 'newer');
    expect(storage.getTrades().single.accountId, 'new');

    await storage.restoreBackup(backup, overwrite: true);
    expect(storage.getAccounts().map((a) => a.id), ['new', 'b']);
    expect(storage.getAccount('new')!.password, 'pw');
    expect(storage.getTrades(), hasLength(1));
  });

  test('never changes or removes saved items unless told to', () async {
    await storage.saveAccount(_account('old', password: ''));
    await storage.saveAccount(_account('mine', demat: '1301120000000077'));
    await storage.saveTrade(_trade('mine', accountId: 'mine'));
    final accounts = [for (final a in storage.getAccounts()) a.toJson()];

    await storage.restoreBackup(backup);
    expect(
      [for (final a in storage.getAccounts().take(2)) a.toJson()],
      accounts,
    );

    await storage.restoreBackup(backup, overwrite: true);
    expect(storage.getAccount('mine')!.toJson(), accounts[1]);
    expect(storage.getTrades().map((t) => t.id), containsAll(['mine', 't']));
  });

  test('a failed restore changes nothing', () async {
    await storage.saveAccount(_account('old', password: 'mine'));
    final before = storage.exportBackupData().toJson();
    for (final failing in ['secret_b', 'guest_boids', 'holdings']) {
      _FlakySecureStorage.failOn = failing;
      await expectLater(
        storage.restoreBackup(backup, overwrite: true),
        throwsA(isA<SecureStorageException>()),
      );
      _FlakySecureStorage.failOn = null;
      expect(storage.exportBackupData().toJson(), before);
      expect((await _open()).exportBackupData().toJson(), before);
    }
  });

  test('brings back typed-in share costs without touching synced shares', () async {
    await storage.saveAccount(_account('new'));
    await storage.saveHoldings(_shares('new', units: 25));
    expect((await storage.restoreBackup(backup)).newShareCosts, 1);
    var share = storage.getHoldings('new')!.holdings.single;
    expect((share.units, share.manualWacc), (25, 100));

    await storage.setManualWacc('new', 'THL', 222);
    expect((await storage.restoreBackup(backup)).newShareCosts, 0);
    share = (await _open()).getHoldings('new')!.holdings.single;
    expect(share.manualWacc, 222);

    await storage.restoreBackup(backup, overwrite: true);
    share = storage.getHoldings('new')!.holdings.single;
    expect((share.units, share.manualWacc), (25, 100));
  });

  test('adds BOIDs in one go and skips saved ones', () async {
    await storage.saveGuestBoid(backup.guestBoids.single);
    final added = await storage.addGuestBoids(const [
      GuestBoid(id: 'x', label: 'Other', boid: '1301000000000001'),
      GuestBoid(id: 'y', label: 'Sis', boid: '1301000000000002'),
    ]);
    expect(added, 1);
    expect(storage.getGuestBoids().map((g) => g.label), ['Dad', 'Sis']);
  });
}

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myipo/models/account.dart';
import 'package:myipo/models/guest_boid.dart';
import 'package:myipo/models/portfolio.dart';
import 'package:myipo/services/storage_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FailingSecureStorage extends FlutterSecureStorage {
  const _FailingSecureStorage();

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
  }) async {
    throw Exception('Keystore write failed');
  }
}

Account _sampleAccount({String id = 'acc-1'}) => Account(
  id: id,
  name: 'Alice',
  boid: '12345678',
  demat: '1301120012345678',
  dpClientId: '146',
  dpName: 'Test Capital',
  username: '12345678',
  crn: 'CRN001',
  pin: '1234',
  password: 'pw',
  isVerified: true,
);

AllotedTrade _sampleTrade({String id = 't-1'}) => AllotedTrade(
  id: id,
  accountId: 'acc-1',
  accountName: 'Alice',
  ipoId: '900',
  companyName: 'Test Hydro',
  symbol: 'THL',
  ipoType: 'IPO',
  sharesAllotted: 10,
  issuePrice: 100,
  allotedDate: DateTime(2026, 12, 20),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('notifies listeners and bumps revisions on mutations and clearAll', () async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final storage = await StorageService.createForTesting(
      prefs: prefs,
      secure: const FlutterSecureStorage(),
    );

    var notifications = 0;
    storage.addListener(() => notifications++);

    await storage.saveAccount(_sampleAccount());
    expect(storage.accountsRevision, 1);
    expect(notifications, 1);

    await storage.saveTrade(_sampleTrade());
    expect(storage.tradesRevision, 1);
    expect(notifications, 2);

    await storage.deleteTrade('t-1');
    expect(storage.tradesRevision, 2);
    expect(notifications, 3);

    await storage.deleteAccount('acc-1');
    expect(storage.accountsRevision, 2);
    expect(notifications, 4);

    await storage.clearAll();
    expect(storage.dataResetEpoch, 1);
    expect(storage.accountsRevision, 3);
    expect(storage.tradesRevision, 3);
    expect(notifications, 5);
  });

  test('saveAccount throws SecureStorageException and avoids saving metadata on Keystore failure', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final storage = await StorageService.createForTesting(
      prefs: prefs,
      secure: const _FailingSecureStorage(),
    );

    var notifications = 0;
    storage.addListener(() => notifications++);

    await expectLater(
      () => storage.saveAccount(_sampleAccount()),
      throwsA(isA<SecureStorageException>()),
    );
    expect(storage.getAccounts(), isEmpty);
    expect(prefs.getStringList('nepse_accounts'), isNull);
    expect(storage.accountsRevision, 0);
    expect(notifications, 0);
  });

  test('saveGuestBoid stores encrypted only, reloads, deletes, and clears on clearAll', () async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    const secure = FlutterSecureStorage();
    final storage = await StorageService.createForTesting(
      prefs: prefs,
      secure: secure,
    );

    const testBoid = '1301120000000001';
    await storage.saveGuestBoid(
      const GuestBoid(id: 'g-1', label: 'Test BOID', boid: testBoid),
    );
    expect(storage.guestBoidsRevision, 1);
    expect(storage.getGuestBoids(), hasLength(1));
    expect(storage.getGuestBoids().first.maskedBoid, '1301••••0001');

    // Never persisted in plaintext SharedPreferences.
    for (final key in prefs.getKeys()) {
      expect(prefs.get(key).toString(), isNot(contains(testBoid)));
    }

    // Survives reload in a fresh StorageService instance.
    final reloaded = await StorageService.createForTesting(
      prefs: prefs,
      secure: secure,
    );
    expect(reloaded.getGuestBoids(), hasLength(1));
    expect(reloaded.getGuestBoids().first.boid, testBoid);

    await storage.deleteGuestBoid('g-1');
    expect(storage.getGuestBoids(), isEmpty);
    expect(storage.guestBoidsRevision, 2);

    await storage.saveGuestBoid(
      const GuestBoid(id: 'g-2', label: 'Family', boid: '1301120000000002'),
    );
    await storage.clearAll();
    expect(storage.getGuestBoids(), isEmpty);
    expect(await secure.read(key: 'myipo_guest_boids_v1'), isNull);
  });

  test('saveGuestBoid throws SecureStorageException without mutating memory on failure', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final storage = await StorageService.createForTesting(
      prefs: prefs,
      secure: const _FailingSecureStorage(),
    );

    await expectLater(
      () => storage.saveGuestBoid(
        const GuestBoid(id: 'g-1', label: 'Fail Test', boid: '1301120000000001'),
      ),
      throwsA(isA<SecureStorageException>()),
    );
    expect(storage.getGuestBoids(), isEmpty);
    expect(storage.guestBoidsRevision, 0);
  });
}

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myipo/models/account.dart';
import 'package:myipo/models/guest_boid.dart';
import 'package:myipo/services/backup_service.dart';
import 'package:myipo/services/file_transfer_service.dart';
import 'package:myipo/services/storage_service.dart';
import 'package:myipo/theme/app_theme.dart';
import 'package:myipo/widgets/backup_settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeFiles extends FileTransferService {
  Uint8List? toOpen;
  Uint8List? saved;
  String? savedName;

  @override
  Future<bool> save({
    required String name,
    required String mimeType,
    required Uint8List bytes,
  }) async {
    savedName = name;
    saved = bytes;
    return true;
  }

  @override
  Future<Uint8List?> open({required int maxBytes}) async => toOpen;
}

const _backup = BackupService(kdf: BackupKdf(memoryKiB: 64, iterations: 1));
const _passphrase = 'momo and chiya 42';
const _account = Account(
  id: 'acc-1',
  name: 'Alice',
  boid: '12345678',
  demat: '1301120012345678',
  dpClientId: '146',
  username: '12345678',
  crn: 'CRN001',
  pin: '1234',
  password: 'pw',
);

void main() {
  late StorageService storage;
  late _FakeFiles files;
  late bool allowAuth;
  late int authCalls;

  Future<void> pump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    storage = await StorageService.createForTesting(
      prefs: await SharedPreferences.getInstance(),
      secure: const FlutterSecureStorage(),
    );
    files = _FakeFiles();
    allowAuth = true;
    authCalls = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: Scaffold(
          body: SingleChildScrollView(
            child: BackupSettings(
              storage: storage,
              backup: _backup,
              files: files,
              useIsolate: false,
              authenticate: (_) async {
                authCalls++;
                return allowAuth;
              },
            ),
          ),
        ),
      ),
    );
  }

  Future<void> tap(WidgetTester tester, String text) async {
    await tester.ensureVisible(find.text(text).last);
    await tester.tap(find.text(text).last);
    await tester.pumpAndSettle();
  }

  testWidgets('backs up, then restores after everything is cleared', (
    tester,
  ) async {
    await pump(tester);
    await storage.saveAccount(_account);

    await tap(tester, 'Back up');
    expect(authCalls, 1);
    await tester.enterText(find.byType(TextField).first, 'short');
    await tap(tester, 'Choose where to save');
    expect(find.textContaining('at least 10'), findsOneWidget);

    await tester.enterText(find.byType(TextField).first, _passphrase);
    await tester.enterText(find.byType(TextField).last, 'something else');
    await tap(tester, 'Choose where to save');
    expect(find.textContaining('do not match'), findsOneWidget);
    expect(files.saved, isNull);

    await tester.enterText(find.byType(TextField).last, _passphrase);
    await tap(tester, 'Choose where to save');
    expect(find.text('Backup saved'), findsOneWidget);
    expect(files.savedName, startsWith('myipo-backup-'));

    await storage.clearAll();
    files.toOpen = files.saved;
    await tap(tester, 'Restore backup');
    await tester.enterText(find.byType(TextField), 'wrong passphrase');
    await tap(tester, 'Open backup');
    expect(find.textContaining('Wrong passphrase'), findsOneWidget);
    await tester.enterText(find.byType(TextField), _passphrase);
    await tap(tester, 'Open backup');
    expect(find.text('New to this phone: 1 account.'), findsOneWidget);
    expect(storage.getAccounts(), isEmpty);
    await tap(tester, 'Restore');
    expect(storage.getAccounts().single.toJson(), _account.toJson());
    expect(find.text('Added 1 account'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('keeps the phone\'s login unless the backup is chosen', (
    tester,
  ) async {
    await pump(tester);
    await storage.saveAccount(_account.copyWith(password: 'newer'));
    files.toOpen = await _backup.encrypt(
      const BackupData(accounts: [_account]),
      _passphrase,
      createdAt: DateTime(2026, 12, 1),
    );

    for (final (choice, expected) in [
      ('Keep phone\'s', 'newer'),
      ('Use backup\'s', 'pw'),
    ]) {
      await tap(tester, 'Restore backup');
      await tester.enterText(find.byType(TextField), _passphrase);
      await tap(tester, 'Open backup');
      await tap(tester, choice);
      await tap(tester, 'Restore');
      expect(storage.getAccounts().single.password, expected);
    }
  });

  testWidgets('exports nothing when the device lock is refused', (
    tester,
  ) async {
    await pump(tester);
    await storage.saveAccount(_account);
    await storage.saveGuestBoid(
      const GuestBoid(id: 'g', label: 'Dad', boid: '1301000000000001'),
    );
    allowAuth = false;
    await tap(tester, 'Back up');
    expect(find.byType(TextField), findsNothing);
    await tap(tester, 'Export family BOIDs');
    expect(authCalls, 2);
    expect(files.saved, isNull);
  });

  testWidgets('previews a CSV import before saving it', (tester) async {
    await pump(tester);
    await storage.saveAccount(_account);
    files.toOpen = utf8.encode(
      'Name,BOID\nDad,1301000000000001\nAlice,1301120012345678\nBad,12\n',
    );
    await tap(tester, 'Import family BOIDs');
    expect(find.text('1301••••0001'), findsOneWidget);
    expect(find.text('1 BOID already saved.'), findsOneWidget);
    expect(find.text('1 row skipped'), findsOneWidget);
    expect(storage.getGuestBoids(), isEmpty);

    await tap(tester, 'Import 1 BOID');
    expect(storage.getGuestBoids().single.label, 'Dad');

    await tap(tester, 'Export family BOIDs');
    expect(utf8.decode(files.saved!), contains('Dad,1301000000000001'));
  });

  testWidgets('explains files that cannot be used', (tester) async {
    await pump(tester);
    files.toOpen = utf8.encode('hello');
    await tap(tester, 'Restore backup');
    expect(find.textContaining('not a myIpo backup'), findsOneWidget);
    files.toOpen = Uint8List.fromList([0x50, 0x4B, 0]);
    await tap(tester, 'Import family BOIDs');
    expect(find.textContaining('not a plain CSV'), findsOneWidget);
  });
}

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:myipo/models/account.dart';
import 'package:myipo/models/guest_boid.dart';
import 'package:myipo/models/portfolio.dart';
import 'package:myipo/services/backup_service.dart';

const _fast = BackupService(kdf: BackupKdf(memoryKiB: 64, iterations: 1));
const _passphrase = 'momo and chiya 42';
final _createdAt = DateTime.utc(2026, 12, 28, 9);

final _data = BackupData(
  accounts: const [
    Account(
      id: 'acc-1',
      name: 'आमा',
      boid: '12345678',
      demat: '1301120012345678',
      dpClientId: '146',
      username: '12345678',
      crn: 'CRN001',
      pin: '4321',
      password: 'secret-pw',
      isVerified: true,
    ),
  ],
  guestBoids: const [
    GuestBoid(id: 'g-1', label: 'Dad', boid: '1301000000000001'),
  ],
  trades: [
    AllotedTrade(
      id: 't-1',
      accountId: 'acc-1',
      accountName: 'आमा',
      ipoId: '900',
      companyName: 'Test Hydro',
      symbol: 'THL',
      ipoType: 'IPO',
      sharesAllotted: 10,
      issuePrice: 100,
      allotedDate: DateTime(2026, 12, 20),
    ),
  ],
);

/// Made by independent Python code (argon2-cffi and cryptography) that follows
/// the documented file format, to prove files do not depend on this app's
/// crypto package. Passphrase: `independent check 1`.
const _pythonFile = '{"format":"myipo-backup","version":1,"createdAt":"2026-12-28T00:00:00.000Z","kdf":"argon2id","memoryKiB":1024,"iterations":2,"parallelism":1,"cipher":"aes-256-gcm","salt":"fiQHOXT95x9d4Bwmj4tzog==","nonce":"3B4rbASlhCLCd7NU","ciphertext":"4Le1XIB07HFmWSw1Ues2z5K/21sGnaSDaHr9IqHD5bdWKoVkmJoIcQZoUvnTjwuJ0tzR1zI2KVj0B8JNbvXZUYl+tHRVyjao4pxPxHPR1R/tFNOgxK/BpBvlpuosOps7kio39jZeRvfozfN/y6R1JA=="}';

Matcher _throwsBackup(String text) => throwsA(
  isA<BackupException>().having((e) => e.message, 'message', contains(text)),
);

Uint8List _edit(Uint8List file, void Function(Map<String, dynamic>) change) {
  final json = jsonDecode(utf8.decode(file)) as Map<String, dynamic>;
  change(json);
  return utf8.encode(jsonEncode(json));
}

void main() {
  late Uint8List file;
  setUpAll(() async {
    file = await _fast.encrypt(_data, _passphrase, createdAt: _createdAt);
  });

  test('round-trips accounts with secrets, BOIDs and trades', () async {
    final restored = await _fast.decrypt(file, _passphrase);
    expect(restored.toJson(), _data.toJson());
    expect(BackupService.inspect(file), _createdAt.toLocal());
  });

  test('background isolate path round-trips too', () async {
    final sealed = await _fast.encryptInBackground(
      _data,
      _passphrase,
      createdAt: _createdAt,
    );
    final restored = await _fast.decryptInBackground(sealed, _passphrase);
    expect(restored.toJson(), _data.toJson());
    await expectLater(
      _fast.decryptInBackground(sealed, 'not the passphrase'),
      _throwsBackup('Wrong passphrase'),
    );
  });

  test('file holds no readable personal data', () {
    final text = utf8.decode(file);
    for (final secret in [
      'secret-pw', '4321"', 'CRN001', '1301120012345678', //
      '1301000000000001', 'आमा', 'Test Hydro', _passphrase,
    ]) {
      expect(text, isNot(contains(secret)));
    }
  });

  test('every backup uses a fresh salt and nonce', () async {
    final again = await _fast.encrypt(_data, _passphrase, createdAt: _createdAt);
    final a = jsonDecode(utf8.decode(file)) as Map;
    final b = jsonDecode(utf8.decode(again)) as Map;
    expect(a['salt'], isNot(b['salt']));
    expect(a['nonce'], isNot(b['nonce']));
  });

  test('rejects a wrong passphrase', () async {
    await expectLater(
      _fast.decrypt(file, 'momo and chiya 43'),
      _throwsBackup('Wrong passphrase'),
    );
  });

  test('detects changes to the ciphertext and to the header', () async {
    final flipped = _edit(file, (json) {
      final bytes = base64Decode(json['ciphertext'] as String);
      bytes[5] ^= 1;
      json['ciphertext'] = base64Encode(bytes);
    });
    final redated = _edit(
      file,
      (json) => json['createdAt'] = '2027-01-01T00:00:00.000Z',
    );
    for (final changed in [flipped, redated]) {
      await expectLater(
        _fast.decrypt(changed, _passphrase),
        _throwsBackup('damaged'),
      );
    }
  });

  test('rejects other files, newer versions and extreme key settings', () {
    for (final bytes in [
      Uint8List(0),
      Uint8List.fromList([0, 255, 3]),
      utf8.encode('Name,BOID'),
      utf8.encode('[]'),
      utf8.encode('{"format":"myipo-backup","version":1}'),
      _edit(file, (json) => json['memoryKiB'] = 1 << 30),
      _edit(file, (json) => json['iterations'] = 100000),
      _edit(file, (json) => json['ciphertext'] = 'AAAA'),
      _edit(file, (json) => json['kdf'] = 'md5'),
    ]) {
      expect(() => BackupService.inspect(bytes), _throwsBackup('not a myIpo'));
    }
    expect(
      () => BackupService.inspect(_edit(file, (json) => json['version'] = 2)),
      _throwsBackup('newer version'),
    );
  });

  test('opens a file written by an independent implementation', () async {
    final restored = await const BackupService().decrypt(
      utf8.encode(_pythonFile),
      'independent check 1',
    );
    expect(restored.guestBoids.single.label, 'Python');
    expect(restored.guestBoids.single.boid, '1301000000000009');
  });

  test('passphrase rules', () {
    expect(BackupService.passphraseProblem('short'), isNotNull);
    expect(BackupService.passphraseProblem('98412345678'), isNotNull);
    expect(BackupService.passphraseProblem('aaaaaaaaaaaa'), isNotNull);
    expect(BackupService.passphraseProblem(_passphrase), isNull);
  });
}

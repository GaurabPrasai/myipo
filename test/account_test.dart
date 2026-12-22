import 'package:flutter_test/flutter_test.dart';
import 'package:myipo/models/account.dart';

void main() {
  group('Account validation', () {
    test('accepts valid 8-digit BOID', () {
      expect(Account.isValidBoid('12345678'), isTrue);
      expect(Account.isValidBoid('00000001'), isTrue);
    });

    test('rejects malformed BOID', () {
      expect(Account.isValidBoid(''), isFalse);
      expect(Account.isValidBoid('1234567'), isFalse);
      expect(Account.isValidBoid('123456789'), isFalse);
      expect(Account.isValidBoid('1234567a'), isFalse);
    });

    test('accepts valid 16-digit DEMAT starting with 130', () {
      expect(Account.isValidDemat('1301234567890123'), isTrue);
    });

    test('rejects malformed DEMAT (including old 19-digit value)', () {
      expect(Account.isValidDemat(''), isFalse);
      expect(Account.isValidDemat('130123456789012'), isFalse); // 15 digits
      expect(Account.isValidDemat('13012345678901234'), isFalse); // 17
      expect(Account.isValidDemat('1301234567890123456'), isFalse); // 19
      expect(Account.isValidDemat('1401234567890123'), isFalse); // not 130
      expect(Account.isValidDemat('13012345678901ab'), isFalse);
    });
  });

  group('Account serialization', () {
    const account = Account(
      id: 'acc-1',
      name: 'Ram Sharma',
      boid: '12345678',
      demat: '1301234567890123',
      dpClientId: '146',
      dpName: 'Global IME Capital',
      username: 'ramuser',
      bankId: '42',
      bankName: 'Global IME Bank',
      crn: 'CRN12345',
      pin: '1234',
      password: 's3cret!',
      isActive: true,
      isVerified: true,
      passwordExpired: true,
    );

    test('metadata excludes secrets', () {
      final meta = account.toMetadataJson();
      expect(meta['id'], 'acc-1');
      expect(meta['name'], 'Ram Sharma');
      expect(meta['boid'], '12345678');
      expect(meta['demat'], '1301234567890123');
      expect(meta['dpClientId'], '146');
      expect(meta['username'], 'ramuser');
      expect(meta['bankId'], '42');
      expect(meta['passwordExpired'], isTrue);
      expect(meta['accountExpired'], isFalse);
      expect(meta['dematExpired'], isFalse);
      expect(meta.containsKey('password'), isFalse);
      expect(meta.containsKey('crn'), isFalse);
      expect(meta.containsKey('pin'), isFalse);
    });

    test('secure payload contains only secrets', () {
      final secure = account.toSecureJson();
      expect(secure, {
        'password': 's3cret!',
        'crn': 'CRN12345',
        'pin': '1234',
      });
    });

    test('metadata + secure round-trips all fields', () {
      final restored = Account.fromJson(
        account.toMetadataJson(),
        secure: account.toSecureJson(),
      );
      expect(restored.id, account.id);
      expect(restored.name, account.name);
      expect(restored.boid, account.boid);
      expect(restored.demat, account.demat);
      expect(restored.dpClientId, account.dpClientId);
      expect(restored.dpName, account.dpName);
      expect(restored.username, account.username);
      expect(restored.bankId, account.bankId);
      expect(restored.bankName, account.bankName);
      expect(restored.crn, account.crn);
      expect(restored.pin, account.pin);
      expect(restored.password, account.password);
      expect(restored.isActive, isTrue);
      expect(restored.isVerified, isTrue);
      expect(restored.passwordExpired, isTrue);
      expect(restored.hasExpiryWarning, isTrue);
    });

    test('legacy schema migrates plaintext fields and 16-digit boid', () {
      final legacy = {
        'id': 'legacy-1',
        'name': 'Old User',
        'boid': '1301234567890123',
        'crn': 'OLDCRN',
        'merosharePIN': '9876',
        'meorshareUsername': 'olduser',
        'isActive': true,
      };
      final restored = Account.fromJson(legacy);
      expect(restored.id, 'legacy-1');
      expect(restored.demat, '1301234567890123');
      expect(restored.boid, '67890123');
      expect(restored.pin, '9876');
      expect(restored.crn, 'OLDCRN');
      expect(restored.username, 'olduser');
      expect(restored.isVerified, isFalse);
      expect(restored.hasCredentials, isFalse);
    });

    test('legacy 16-digit non-DEMAT value falls back to last 8 digits BOID', () {
      final restored = Account.fromJson({
        'id': 'legacy-2',
        'name': 'Old User 2',
        'boid': '6446464346464654',
        'crn': 'CRN2',
        'merosharePIN': '1111',
        'meorshareUsername': 'old2',
        'isActive': true,
      });
      expect(restored.demat, '');
      expect(restored.boid, '46464654');
      expect(restored.dpClientId, '');
      expect(restored.isVerified, isFalse);
    });

    test('fromJson tolerates missing legacy fields without throwing', () {
      final restored = Account.fromJson({'id': 'x', 'name': 'Y'});
      expect(restored.id, 'x');
      expect(restored.boid, '');
      expect(restored.demat, '');
      expect(restored.pin, '');
      expect(restored.crn, '');
      expect(restored.password, '');
      expect(restored.maskedBoid, '••••');
    });

    test('masked displays hide most digits', () {
      expect(account.maskedBoid, '••••5678');
      expect(account.maskedDemat, '••••0123');
    });
  });
}

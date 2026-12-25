import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Keeps each account's MeroShare password in encrypted device storage
/// (Android Keystore / iOS Keychain), separate from the account details that
/// [StorageService] keeps in plain SharedPreferences.
class CredentialStore {
  static final CredentialStore instance = CredentialStore();

  static const _prefix = 'meroshare_password_';
  final FlutterSecureStorage _storage;

  CredentialStore([this._storage = const FlutterSecureStorage()]);

  /// Returns null when no password is saved, or when the saved value can no
  /// longer be decrypted (for example after restoring a backup to a new phone).
  Future<String?> readPassword(String accountId) async {
    try {
      final value = await _storage.read(key: '$_prefix$accountId');
      return (value == null || value.isEmpty) ? null : value;
    } catch (e) {
      debugPrint('Could not read a saved password: ${e.runtimeType}');
      return null;
    }
  }

  Future<void> savePassword(String accountId, String password) =>
      _storage.write(key: '$_prefix$accountId', value: password);

  Future<void> deletePassword(String accountId) =>
      _storage.delete(key: '$_prefix$accountId');
}

import 'dart:convert';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';

import '../models/account.dart';
import '../models/guest_boid.dart';
import '../models/holding.dart';
import '../models/portfolio.dart';

/// A backup problem with a message that is safe to show to the user.
class BackupException implements Exception {
  final String message;
  const BackupException(this.message);

  @override
  String toString() => message;
}

/// Everything a backup file carries, including account passwords and PINs.
class BackupData {
  final List<Account> accounts;
  final List<GuestBoid> guestBoids;
  final List<AllotedTrade> trades;
  final List<AccountHoldings> holdings;

  const BackupData({
    this.accounts = const [],
    this.guestBoids = const [],
    this.trades = const [],
    this.holdings = const [],
  });

  bool get isEmpty => accounts.isEmpty && guestBoids.isEmpty && trades.isEmpty;

  Map<String, dynamic> toJson() => {
    'accounts': [for (final a in accounts) a.toJson()],
    'guestBoids': [for (final g in guestBoids) g.toJson()],
    'trades': [for (final t in trades) t.toJson()],
    'holdings': [for (final h in holdings) h.toJson()],
  };

  factory BackupData.fromJson(Map<String, dynamic> json) {
    List<T> read<T>(String key, T Function(Map<String, dynamic>) parse) => [
      for (final item in json[key] as List? ?? const [])
        parse(Map<String, dynamic>.from(item as Map)),
    ];
    return BackupData(
      accounts: read(
        'accounts',
        Account.fromJson,
      ).where((a) => a.id.isNotEmpty).toList(),
      guestBoids: read(
        'guestBoids',
        GuestBoid.fromJson,
      ).where((g) => g.id.isNotEmpty && g.boid.isNotEmpty).toList(),
      trades: read('trades', AllotedTrade.fromJson),
      holdings: read('holdings', AccountHoldings.fromJson),
    );
  }
}

/// Argon2id cost settings. They are stored in each file, so raising the
/// defaults later does not break older backups.
class BackupKdf {
  final int memoryKiB;
  final int iterations;
  final int parallelism;

  const BackupKdf({
    this.memoryKiB = 65536,
    this.iterations = 3,
    this.parallelism = 1,
  });

  /// Rejects values from a damaged or hostile file that could exhaust memory.
  bool get isAcceptable =>
      parallelism >= 1 &&
      parallelism <= 4 &&
      iterations >= 1 &&
      iterations <= 10 &&
      memoryKiB >= 8 * parallelism &&
      memoryKiB <= 262144;
}

/// Reads and writes passphrase-encrypted backup files.
///
/// The file is JSON: a readable header (format, version, date, Argon2id
/// settings, salt, nonce) and an AES-256-GCM ciphertext. The header is
/// authenticated too, so changing any part of the file makes it unreadable.
class BackupService {
  static const format = 'myipo-backup';
  static const version = 1;
  static const maxFileBytes = 10 * 1024 * 1024;
  static const minPassphraseLength = 10;

  static const _saltLength = 16;
  static const _nonceLength = 12;
  static const _macLength = 16;
  static const _notABackup = BackupException(
    'This file is not a myIpo backup, or it is damaged.',
  );

  final BackupKdf kdf;

  const BackupService({this.kdf = const BackupKdf()});

  /// Returns why [passphrase] is too weak for a new backup, or null if it is
  /// fine.
  static String? passphraseProblem(String passphrase) {
    if (passphrase.length < minPassphraseLength) {
      return 'Use at least $minPassphraseLength characters.';
    }
    if (RegExp(r'^[\d\s]+$').hasMatch(passphrase)) {
      return 'Add some letters. Numbers alone are easy to guess.';
    }
    if (passphrase.split('').toSet().length < 5) {
      return 'Use a less repetitive passphrase.';
    }
    return null;
  }

  static String fileNameFor(DateTime date) =>
      'myipo-backup-${date.toIso8601String().substring(0, 10)}.json';

  /// Encrypts [data] away from the UI thread.
  Future<Uint8List> encryptInBackground(
    BackupData data,
    String passphrase, {
    required DateTime createdAt,
  }) {
    final service = this;
    return Isolate.run(
      () => service.encrypt(data, passphrase, createdAt: createdAt),
    );
  }

  /// Decrypts a backup file away from the UI thread.
  Future<BackupData> decryptInBackground(Uint8List bytes, String passphrase) {
    final service = this;
    return Isolate.run(() => service.decrypt(bytes, passphrase));
  }

  Future<Uint8List> encrypt(
    BackupData data,
    String passphrase, {
    required DateTime createdAt,
  }) async {
    final random = Random.secure();
    Uint8List randomBytes(int length) => Uint8List.fromList([
      for (var i = 0; i < length; i++) random.nextInt(256),
    ]);

    final header = _Header(
      createdAt: createdAt.toUtc().toIso8601String(),
      kdf: kdf,
      salt: randomBytes(_saltLength),
      nonce: randomBytes(_nonceLength),
    );
    final box = await DartAesGcm.with256bits().encrypt(
      utf8.encode(jsonEncode(data.toJson())),
      secretKey: await _deriveKey(passphrase, header),
      nonce: header.nonce,
      aad: header.authenticatedBytes,
    );
    return utf8.encode(
      jsonEncode({
        ...header.toJson(),
        'ciphertext': base64Encode([...box.cipherText, ...box.mac.bytes]),
      }),
    );
  }

  Future<BackupData> decrypt(Uint8List bytes, String passphrase) async {
    final (header, sealed) = _parse(bytes);
    final List<int> clear;
    try {
      clear = await DartAesGcm.with256bits().decrypt(
        SecretBox(
          sealed.sublist(0, sealed.length - _macLength),
          nonce: header.nonce,
          mac: Mac(sealed.sublist(sealed.length - _macLength)),
        ),
        secretKey: await _deriveKey(passphrase, header),
        aad: header.authenticatedBytes,
      );
    } on SecretBoxAuthenticationError {
      throw const BackupException(
        'Wrong passphrase, or the backup file is damaged.',
      );
    }
    try {
      return BackupData.fromJson(
        jsonDecode(utf8.decode(clear)) as Map<String, dynamic>,
      );
    } catch (_) {
      // Never surface the parse error itself: it can quote decrypted text.
      throw const BackupException('This backup could not be read.');
    }
  }

  /// Checks that [bytes] look like a readable backup before asking for a
  /// passphrase, and returns the date the backup was made.
  static DateTime inspect(Uint8List bytes) =>
      DateTime.parse(_parse(bytes).$1.createdAt).toLocal();

  static (_Header, Uint8List) _parse(Uint8List bytes) {
    Object? json;
    try {
      json = jsonDecode(utf8.decode(bytes));
    } catch (_) {
      throw _notABackup;
    }
    if (json is! Map<String, dynamic> || json['format'] != format) {
      throw _notABackup;
    }
    final fileVersion = json['version'];
    if (fileVersion is int && fileVersion > version) {
      throw const BackupException(
        'This backup was made by a newer version of myIpo. Update the app first.',
      );
    }
    try {
      final header = _Header.fromJson(json);
      final sealed = base64Decode(json['ciphertext'] as String);
      if (fileVersion != version ||
          !header.kdf.isAcceptable ||
          header.salt.length != _saltLength ||
          header.nonce.length != _nonceLength ||
          sealed.length < _macLength) {
        throw _notABackup;
      }
      return (header, sealed);
    } catch (_) {
      throw _notABackup;
    }
  }

  static Future<SecretKey> _deriveKey(String passphrase, _Header header) =>
      DartArgon2id(
        memory: header.kdf.memoryKiB,
        iterations: header.kdf.iterations,
        parallelism: header.kdf.parallelism,
        hashLength: 32,
      ).deriveKeyFromPassword(password: passphrase, nonce: header.salt);
}

class _Header {
  final String createdAt;
  final BackupKdf kdf;
  final Uint8List salt;
  final Uint8List nonce;

  const _Header({
    required this.createdAt,
    required this.kdf,
    required this.salt,
    required this.nonce,
  });

  /// Key order matters: these bytes are authenticated by AES-GCM.
  Map<String, dynamic> toJson() => {
    'format': BackupService.format,
    'version': BackupService.version,
    'createdAt': createdAt,
    'kdf': 'argon2id',
    'memoryKiB': kdf.memoryKiB,
    'iterations': kdf.iterations,
    'parallelism': kdf.parallelism,
    'cipher': 'aes-256-gcm',
    'salt': base64Encode(salt),
    'nonce': base64Encode(nonce),
  };

  List<int> get authenticatedBytes => utf8.encode(jsonEncode(toJson()));

  factory _Header.fromJson(Map<String, dynamic> json) {
    if (json['kdf'] != 'argon2id' || json['cipher'] != 'aes-256-gcm') {
      throw const FormatException('Unknown algorithm');
    }
    final createdAt = json['createdAt'] as String;
    DateTime.parse(createdAt);
    return _Header(
      createdAt: createdAt,
      kdf: BackupKdf(
        memoryKiB: json['memoryKiB'] as int,
        iterations: json['iterations'] as int,
        parallelism: json['parallelism'] as int,
      ),
      salt: base64Decode(json['salt'] as String),
      nonce: base64Decode(json['nonce'] as String),
    );
  }
}

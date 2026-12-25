import 'dart:convert';

/// A MeroShare account saved locally.
///
/// Secret fields ([password], [crn], [pin]) are never written to
/// `SharedPreferences` — only [toMetadataJson] is persisted there. Secrets are
/// stored in Android Keystore-backed secure storage via `toSecureJson`.
class Account {
  final String id;
  final String name;
  final String boid; // 8-digit BOID
  final String demat; // 16-digit DEMAT starting with 130
  final String dpClientId; // DP/Capital id used as auth clientId
  final String dpName; // DP display name
  final String username; // MeroShare username
  final String bankId; // Linked C-ASBA bank id
  final String bankName; // Linked C-ASBA bank name
  final String crn; // CRN number
  final String pin; // MeroShare transaction PIN
  final String password; // MeroShare password
  final bool isActive;
  final bool isVerified;
  final bool passwordExpired;
  final bool accountExpired;
  final bool dematExpired;

  static final RegExp _boidPattern = RegExp(r'^\d{8}$');
  static final RegExp _dematPattern = RegExp(r'^130\d{13}$');

  const Account({
    required this.id,
    required this.name,
    required this.boid,
    this.demat = '',
    this.dpClientId = '',
    this.dpName = '',
    this.username = '',
    this.bankId = '',
    this.bankName = '',
    required this.crn,
    required this.pin,
    this.password = '',
    this.isActive = true,
    this.isVerified = false,
    this.passwordExpired = false,
    this.accountExpired = false,
    this.dematExpired = false,
  });

  /// True when the account has everything needed to authenticate.
  bool get hasCredentials =>
      dpClientId.isNotEmpty && username.isNotEmpty && password.isNotEmpty;

  /// True when the stored DEMAT can be used for applications.
  bool get hasValidDemat => isValidDemat(demat);

  /// True when MeroShare flagged any credential / account expiry on last login.
  bool get hasExpiryWarning =>
      passwordExpired || accountExpired || dematExpired;

  /// True when the account is verified and has no known expiry blockers.
  bool get isReadyToApply =>
      isVerified && hasCredentials && hasValidDemat && !hasExpiryWarning;

  /// Non-secret key capturing identity, status, expiry flags, and credential
  /// changes so listeners know when to re-fetch account-scoped open IPOs.
  String get authStateKey =>
      '$id|$dpClientId|$username|$isVerified|$isActive|'
      '$passwordExpired|$accountExpired|$dematExpired|'
      '${Object.hash(password, crn, pin)}';

  static bool isValidBoid(String value) => _boidPattern.hasMatch(value);

  static bool isValidDemat(String value) => _dematPattern.hasMatch(value);

  Account copyWith({
    String? id,
    String? name,
    String? boid,
    String? demat,
    String? dpClientId,
    String? dpName,
    String? username,
    String? bankId,
    String? bankName,
    String? crn,
    String? pin,
    String? password,
    bool? isActive,
    bool? isVerified,
    bool? passwordExpired,
    bool? accountExpired,
    bool? dematExpired,
  }) {
    return Account(
      id: id ?? this.id,
      name: name ?? this.name,
      boid: boid ?? this.boid,
      demat: demat ?? this.demat,
      dpClientId: dpClientId ?? this.dpClientId,
      dpName: dpName ?? this.dpName,
      username: username ?? this.username,
      bankId: bankId ?? this.bankId,
      bankName: bankName ?? this.bankName,
      crn: crn ?? this.crn,
      pin: pin ?? this.pin,
      password: password ?? this.password,
      isActive: isActive ?? this.isActive,
      isVerified: isVerified ?? this.isVerified,
      passwordExpired: passwordExpired ?? this.passwordExpired,
      accountExpired: accountExpired ?? this.accountExpired,
      dematExpired: dematExpired ?? this.dematExpired,
    );
  }

  /// Non-secret display metadata safe for `SharedPreferences`.
  Map<String, dynamic> toMetadataJson() => {
    'id': id,
    'name': name,
    'boid': boid,
    'demat': demat,
    'dpClientId': dpClientId,
    'dpName': dpName,
    'username': username,
    'bankId': bankId,
    'bankName': bankName,
    'isActive': isActive,
    'isVerified': isVerified,
    'passwordExpired': passwordExpired,
    'accountExpired': accountExpired,
    'dematExpired': dematExpired,
  };

  /// Secret fields that must only be stored in Keystore-backed storage.
  Map<String, dynamic> toSecureJson() => {
    'password': password,
    'crn': crn,
    'pin': pin,
  };

  /// Full serialization (used by tests / legacy code paths).
  Map<String, dynamic> toJson() => {...toMetadataJson(), ...toSecureJson()};

  /// Builds an account from stored metadata, optionally preferring secrets
  /// loaded from secure storage. Also understands legacy plaintext keys
  /// (`merosharePIN`, `meorshareUsername`, 16-digit `boid`).
  factory Account.fromJson(
    Map<String, dynamic> json, {
    Map<String, dynamic>? secure,
  }) {
    final rawBoid = (json['boid'] ?? '').toString().trim();
    var boid = rawBoid;
    var demat = (json['demat'] ?? '').toString().trim();

    // Legacy rows sometimes stored a 16-digit DEMAT in `boid`.
    if (demat.isEmpty && Account.isValidDemat(rawBoid)) {
      demat = rawBoid;
    }
    // Keep only the 8-digit BOID when legacy rows stored a longer value.
    if (boid.length > 8) {
      boid = boid.substring(boid.length - 8);
    }

    final secrets = secure ?? const <String, dynamic>{};
    String pickSecret(String key, List<String> legacyKeys) {
      final fromSecure = secrets[key];
      if (fromSecure != null) return fromSecure.toString();
      for (final legacy in legacyKeys) {
        final value = json[legacy];
        if (value != null) return value.toString();
      }
      return '';
    }

    final username =
        (json['username'] ??
                json['meorshareUsername'] ??
                json['meroshareUsername'] ??
                '')
            .toString();
    final dpClientId = (json['dpClientId'] ?? json['clientId'] ?? '')
        .toString();

    return Account(
      id: (json['id'] ?? '').toString(),
      name: (json['name'] ?? '').toString(),
      boid: boid,
      demat: demat,
      dpClientId: dpClientId,
      dpName: (json['dpName'] ?? '').toString(),
      username: username,
      bankId: (json['bankId'] ?? '').toString(),
      bankName: (json['bankName'] ?? '').toString(),
      crn: pickSecret('crn', const ['crn', 'crnNumber']),
      pin: pickSecret('pin', const ['pin', 'merosharePIN', 'meroSharePIN']),
      password: pickSecret('password', const ['password']),
      isActive: json['isActive'] as bool? ?? true,
      isVerified: json['isVerified'] as bool? ?? false,
      passwordExpired: json['passwordExpired'] as bool? ?? false,
      accountExpired: json['accountExpired'] as bool? ?? false,
      dematExpired: json['dematExpired'] as bool? ?? false,
    );
  }

  String toJsonString() => jsonEncode(toJson());
  factory Account.fromJsonString(String source) =>
      Account.fromJson(jsonDecode(source) as Map<String, dynamic>);

  /// Masked BOID for display (show last 4 digits only).
  String get maskedBoid =>
      boid.length >= 4 ? '••••${boid.substring(boid.length - 4)}' : '••••';

  /// Masked DEMAT for display.
  String get maskedDemat => demat.length >= 4
      ? '••••${demat.substring(demat.length - 4)}'
      : '••••';

  @override
  bool operator ==(Object other) => other is Account && other.id == id;

  @override
  int get hashCode => id.hashCode;
}

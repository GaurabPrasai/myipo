import 'dart:convert';

class Account {
  final String id;
  final String name;
  final String boid; // 16-digit BOID
  final String crn;  // CRN number
  final String pin;  // MERO SHARE pin (stored locally only)
  final String bankCrn; // Bank CRN for payment
  final String bankId;  // Bank identifier
  final bool isActive;

  const Account({
    required this.id,
    required this.name,
    required this.boid,
    required this.crn,
    required this.pin,
    required this.bankCrn,
    required this.bankId,
    this.isActive = true,
  });


  Account copyWith({
    String? id,
    String? name,
    String? boid,
    String? crn,
    String? pin,
    String? bankCrn,
    String? bankId,
    bool? isActive,
  }) {
    return Account(
      id: id ?? this.id,
      name: name ?? this.name,
      boid: boid ?? this.boid,
      crn: crn ?? this.crn,
      pin: pin ?? this.pin,
      bankCrn: bankCrn ?? this.bankCrn,
      bankId: bankId ?? this.bankId,
      isActive: isActive ?? this.isActive,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'boid': boid,
        'crn': crn,
        'pin': pin,
        'bankCrn': bankCrn,
        'bankId': bankId,
        'isActive': isActive,
      };

  factory Account.fromJson(Map<String, dynamic> json) => Account(
        id: json['id'] as String,
        name: json['name'] as String,
        boid: json['boid'] as String,
        crn: json['crn'] as String,
        pin: json['pin'] as String,
        bankCrn: json['bankCrn'] as String,
        bankId: json['bankId'] as String,
        isActive: json['isActive'] as bool? ?? true,
      );

  String toJsonString() => jsonEncode(toJson());
  factory Account.fromJsonString(String source) =>
      Account.fromJson(jsonDecode(source) as Map<String, dynamic>);

  /// Masked BOID for display (show last 4 digits only)
  String get maskedBoid =>
      '••••••••••••${boid.length >= 4 ? boid.substring(boid.length - 4) : boid}';

  @override
  bool operator ==(Object other) => other is Account && other.id == id;

  @override
  int get hashCode => id.hashCode;
}

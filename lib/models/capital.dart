/// A Depository Participant (DP) / Capital entry from MeroShare.
class Capital {
  final int id;
  final String code;
  final String name;

  const Capital({required this.id, required this.code, required this.name});

  String get displayLabel =>
      code.isEmpty ? name : '$name ($code)';

  factory Capital.fromJson(Map<String, dynamic> json) => Capital(
        id: (json['id'] as num?)?.toInt() ??
            int.tryParse(json['id']?.toString() ?? '') ??
            0,
        code: json['code']?.toString() ?? '',
        name: json['name']?.toString() ?? '',
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'code': code,
        'name': name,
      };

  @override
  bool operator ==(Object other) =>
      other is Capital && other.id == id && other.code == code;

  @override
  int get hashCode => Object.hash(id, code);
}

/// Locally saved guest BOID stored only in encrypted device storage.
class GuestBoid {
  final String id;
  final String label;
  final String boid;

  const GuestBoid({
    required this.id,
    required this.label,
    required this.boid,
  });

  /// Returns a UI-safe masked representation such as `1301••••5193`.
  String get maskedBoid {
    if (boid.length >= 8) {
      return '${boid.substring(0, 4)}••••${boid.substring(boid.length - 4)}';
    }
    return '••••';
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'label': label,
    'boid': boid,
  };

  factory GuestBoid.fromJson(Map<String, dynamic> json) => GuestBoid(
    id: (json['id'] ?? '').toString(),
    label: (json['label'] ?? '').toString(),
    boid: (json['boid'] ?? '').toString(),
  );
}

import 'ipo.dart';

/// Persisted, encrypted-at-rest checkpoint for a sequential bulk apply run.
///
/// Stored via Android Keystore-backed secure storage so an interrupted or
/// paused run can be resumed safely without exposing account secrets.
class ApplyJournal {
  final Map<String, dynamic> ipoJson;

  /// Default number of units applied for accounts without an override.
  final int appliedKitta;

  /// Optional per-account unit overrides, keyed by account id.
  ///
  /// Serialized only when non-empty so journals written by older builds stay
  /// readable (and new journals remain readable by older code paths that only
  /// understand [appliedKitta]).
  final Map<String, int> kittaOverrides;

  final List<String> pendingAccountIds;
  final Map<String, ApplyResult> results;
  final bool paused;
  final DateTime updatedAt;

  ApplyJournal({
    required Ipo ipo,
    required this.appliedKitta,
    Map<String, int> kittaOverrides = const {},
    required List<String> pendingAccountIds,
    required Map<String, ApplyResult> results,
    this.paused = true,
    DateTime? updatedAt,
  }) : ipoJson = ipo.toJson(),
       kittaOverrides = Map<String, int>.of(kittaOverrides),
       pendingAccountIds = List<String>.of(pendingAccountIds),
       results = Map<String, ApplyResult>.of(results),
       updatedAt = updatedAt ?? DateTime.now();

  Ipo get ipo => Ipo.fromJson(ipoJson);

  bool get isComplete => pendingAccountIds.isEmpty;

  int get totalCount => pendingAccountIds.length + results.length;

  int get successCount => results.values.where((r) => r.success).length;

  int get failedCount => results.values.where((r) => !r.success).length;

  /// Units that should be applied for [accountId].
  int kittaFor(String accountId) =>
      kittaOverrides[accountId] ?? appliedKitta;

  /// Sum of units across [accountIds], honouring per-account overrides.
  int totalKitta(Iterable<String> accountIds) =>
      accountIds.fold(0, (sum, id) => sum + kittaFor(id));

  ApplyJournal copyWith({
    Ipo? ipo,
    int? appliedKitta,
    Map<String, int>? kittaOverrides,
    List<String>? pendingAccountIds,
    Map<String, ApplyResult>? results,
    bool? paused,
    DateTime? updatedAt,
  }) {
    return ApplyJournal(
      ipo: ipo ?? this.ipo,
      appliedKitta: appliedKitta ?? this.appliedKitta,
      kittaOverrides: kittaOverrides ?? this.kittaOverrides,
      pendingAccountIds: pendingAccountIds ?? this.pendingAccountIds,
      results: results ?? this.results,
      paused: paused ?? this.paused,
      updatedAt: updatedAt ?? DateTime.now(),
    );
  }

  Map<String, dynamic> toJson() => {
    'ipo': ipoJson,
    'appliedKitta': appliedKitta,
    if (kittaOverrides.isNotEmpty) 'kittaOverrides': kittaOverrides,
    'pendingAccountIds': pendingAccountIds,
    'results': results.map(
      (accountId, result) => MapEntry(accountId, {
        'success': result.success,
        'message': result.message,
        'errorCode': result.errorCode,
      }),
    ),
    'paused': paused,
    'updatedAt': updatedAt.toIso8601String(),
  };

  factory ApplyJournal.fromJson(Map<String, dynamic> json) {
    final rawIpo = json['ipo'];
    if (rawIpo is! Map) {
      throw const FormatException('Journal is missing IPO data');
    }
    final ipo = Ipo.fromJson(Map<String, dynamic>.from(rawIpo));
    final rawResults = json['results'];
    final results = <String, ApplyResult>{};
    if (rawResults is Map) {
      for (final entry in rawResults.entries) {
        final value = entry.value;
        if (value is! Map) continue;
        final accountId = entry.key.toString();
        results[accountId] = ApplyResult(
          accountId: accountId,
          success: value['success'] == true,
          message: value['message']?.toString(),
          errorCode: value['errorCode']?.toString(),
        );
      }
    }
    final rawOverrides = json['kittaOverrides'];
    final overrides = <String, int>{};
    if (rawOverrides is Map) {
      for (final entry in rawOverrides.entries) {
        final rawValue = entry.value;
        final value = rawValue is num
            ? rawValue.toInt()
            : int.tryParse(rawValue?.toString() ?? '');
        if (value != null && value > 0) {
          overrides[entry.key.toString()] = value;
        }
      }
    }
    final rawPending = json['pendingAccountIds'];
    final pending = rawPending is List
        ? rawPending.map((e) => e.toString()).toList()
        : <String>[];
    final kitta = (json['appliedKitta'] as num?)?.toInt() ?? ipo.minShares;

    return ApplyJournal(
      ipo: ipo,
      appliedKitta: kitta > 0 ? kitta : (ipo.minShares > 0 ? ipo.minShares : 1),
      kittaOverrides: overrides,
      pendingAccountIds: pending,
      results: results,
      paused: json['paused'] != false,
      updatedAt:
          DateTime.tryParse(json['updatedAt']?.toString() ?? '') ??
          DateTime.now(),
    );
  }
}

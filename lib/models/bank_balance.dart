/// A bank balance the user typed in for one account.
///
/// MeroShare has no balance endpoint, so [amount] is only as fresh as
/// [updatedAt]. ASBA blocks money when an application is submitted, so each
/// application made from this app is kept in [holds] and taken off the
/// [available] figure until the user enters a new balance.
class BankBalance {
  final double amount;
  final DateTime updatedAt;

  /// Amount blocked per IPO id since the balance was entered.
  final Map<String, double> holds;

  const BankBalance({
    required this.amount,
    required this.updatedAt,
    this.holds = const {},
  });

  double get held => holds.values.fold(0, (sum, value) => sum + value);

  double get available {
    final left = amount - held;
    return left > 0 ? left : 0;
  }

  /// How much is missing to apply for [ipoId] at a cost of [required].
  ///
  /// Zero when the balance covers it, or when this IPO's money is already
  /// blocked by an earlier application.
  double shortfallFor(String ipoId, double required) {
    if (holds.containsKey(ipoId)) return 0;
    final missing = required - available;
    return missing > 0 ? missing : 0;
  }

  BankBalance withHold(String ipoId, double value) => BankBalance(
    amount: amount,
    updatedAt: updatedAt,
    holds: {...holds, ipoId: value},
  );

  Map<String, dynamic> toJson() => {
    'amount': amount,
    'updatedAt': updatedAt.toIso8601String(),
    'holds': holds,
  };

  /// Returns null when the stored row is unusable, so a damaged entry reads
  /// as "no balance entered" instead of producing a wrong warning.
  static BankBalance? tryParse(Object? raw) {
    if (raw is! Map) return null;
    final amount = raw['amount'];
    final updatedAt = DateTime.tryParse('${raw['updatedAt']}');
    if (amount is! num || !amount.isFinite || amount < 0 || updatedAt == null) {
      return null;
    }
    final rawHolds = raw['holds'];
    return BankBalance(
      amount: amount.toDouble(),
      updatedAt: updatedAt,
      holds: {
        if (rawHolds is Map)
          for (final entry in rawHolds.entries)
            if (entry.value is num && (entry.value as num) > 0)
              '${entry.key}': (entry.value as num).toDouble(),
      },
    );
  }
}

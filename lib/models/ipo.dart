class Ipo {
  final String id;
  final String companyName;
  final String symbol;
  final String type; // 'IPO', 'FPO', 'RIGHT', 'DEBENTURE', 'MUTUAL_FUND'
  final DateTime openDate;
  final DateTime closeDate;
  final double sharePrice;
  final int minShares;
  final String status; // 'open', 'result_out', 'closed'
  final bool resultAvailable;

  const Ipo({
    required this.id,
    required this.companyName,
    required this.symbol,
    required this.type,
    required this.openDate,
    required this.closeDate,
    required this.sharePrice,
    required this.minShares,
    required this.status,
    this.resultAvailable = false,
  });

  bool get isOpen => status == 'open';
  bool get hasResult => status == 'result_out' || resultAvailable;
  double get minInvestment => sharePrice * minShares;

  static DateTime _day(DateTime d) => DateTime(d.year, d.month, d.day);

  /// Calendar-day distance until close as of [now] (0 = closes today, negative = past).
  int daysLeftAt(DateTime now) => _day(closeDate).difference(_day(now)).inDays;

  /// Calendar-day distance until close (0 = closes today, negative = past).
  int get daysLeft => daysLeftAt(DateTime.now());

  /// True while the issue is open through the end of its close date.
  ///
  /// This is deliberately date-based: cached listings from earlier runs must
  /// not linger once their close date has passed.
  bool isOpenAt(DateTime now) {
    if (status != 'open') return false;
    return !_day(now).isAfter(_day(closeDate));
  }

  /// True if closing today or tomorrow as of [now] (24-hour / last-day reminder band).
  bool closingUrgentAt(DateTime now) => isOpenAt(now) && daysLeftAt(now) <= 1;

  /// True if closing today or tomorrow (24-hour / last-day reminder band).
  bool get closingUrgent => closingUrgentAt(DateTime.now());

  /// Filters cached/fetched issues down to ones still open at [now], deduped
  /// by id and ordered by soonest close date first.
  static List<Ipo> filterOpenAt(Iterable<Ipo> ipos, DateTime now) {
    final seen = <String>{};
    final open = <Ipo>[];
    for (final ipo in ipos) {
      if (!ipo.isOpenAt(now)) continue;
      if (ipo.id.isNotEmpty && !seen.add(ipo.id)) continue;
      open.add(ipo);
    }
    open.sort((a, b) => a.closeDate.compareTo(b.closeDate));
    return open;
  }

  Ipo copyWith({
    String? id,
    String? companyName,
    String? symbol,
    String? type,
    DateTime? openDate,
    DateTime? closeDate,
    double? sharePrice,
    int? minShares,
    String? status,
    bool? resultAvailable,
  }) {
    return Ipo(
      id: id ?? this.id,
      companyName: companyName ?? this.companyName,
      symbol: symbol ?? this.symbol,
      type: type ?? this.type,
      openDate: openDate ?? this.openDate,
      closeDate: closeDate ?? this.closeDate,
      sharePrice: sharePrice ?? this.sharePrice,
      minShares: minShares ?? this.minShares,
      status: status ?? this.status,
      resultAvailable: resultAvailable ?? this.resultAvailable,
    );
  }

  static DateTime? _tryParseDate(dynamic value) {
    if (value == null) return null;
    final raw = value.toString().trim();
    if (raw.isEmpty) return null;
    return DateTime.tryParse(raw.split(' ').first);
  }

  factory Ipo.fromJson(Map<String, dynamic> json) {
    final open = _tryParseDate(json['openDate']);
    final close = _tryParseDate(json['closeDate']);
    final fallback = DateTime.now();
    return Ipo(
      id: (json['id'] ?? '').toString(),
      companyName: (json['companyName'] ?? '').toString(),
      symbol: (json['symbol'] ?? '').toString(),
      type: (json['type'] ?? 'IPO').toString(),
      openDate: open ?? close ?? fallback,
      closeDate: close ?? open ?? fallback,
      sharePrice: (json['sharePrice'] as num?)?.toDouble() ?? 0,
      minShares: (json['minShares'] as num?)?.toInt() ?? 10,
      status: (json['status'] ?? 'open').toString(),
      resultAvailable: json['resultAvailable'] == true,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'companyName': companyName,
    'symbol': symbol,
    'type': type,
    'openDate': openDate.toIso8601String(),
    'closeDate': closeDate.toIso8601String(),
    'sharePrice': sharePrice,
    'minShares': minShares,
    'status': status,
    'resultAvailable': resultAvailable,
  };
}

class IpoResult {
  final String accountId;
  final String ipoId;
  final bool isAllotted;
  final int? allottedShares;

  /// One of: `allotted`, `not_allotted`, `not_applied`, `error`.
  final String status;
  final String? message;

  const IpoResult({
    required this.accountId,
    required this.ipoId,
    required this.isAllotted,
    this.allottedShares,
    required this.status,
    this.message,
  });

  bool get hasError => status == 'error';
  bool get notApplied => status == 'not_applied';

  factory IpoResult.fromJson(Map<String, dynamic> json) => IpoResult(
    accountId: (json['accountId'] ?? '').toString(),
    ipoId: (json['ipoId'] ?? '').toString(),
    isAllotted: json['isAllotted'] == true,
    allottedShares: (json['allottedShares'] as num?)?.toInt(),
    status: (json['status'] ?? 'pending').toString(),
    message: json['message']?.toString(),
  );

  Map<String, dynamic> toJson() => {
    'accountId': accountId,
    'ipoId': ipoId,
    'isAllotted': isAllotted,
    'allottedShares': allottedShares,
    'status': status,
    'message': message,
  };
}

class ApplyResult {
  final String accountId;
  final bool success;
  final String? message;
  final String? errorCode;

  const ApplyResult({
    required this.accountId,
    required this.success,
    this.message,
    this.errorCode,
  });
}

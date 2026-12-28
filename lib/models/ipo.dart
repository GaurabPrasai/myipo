class Ipo {
  final String id;
  final String companyName;
  final String symbol;
  final String type; // 'IPO', 'FPO', 'RIGHT', 'DEBENTURE', 'MUTUAL_FUND'
  final DateTime openDate;
  final DateTime closeDate;
  final double sharePrice;
  final int minShares;
  final String status; // 'open', 'upcoming', 'result_out', 'closed'
  final bool resultAvailable;
  final bool datesConfirmed;
  final String? issueManager;
  final double? subscriptionRatio;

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
    this.datesConfirmed = true,
    this.issueManager,
    this.subscriptionRatio,
  });

  bool get isOpen => status == 'open';
  bool get isUpcoming => status == 'upcoming';
  bool get hasResult => status == 'result_out' || resultAvailable;
  double get minInvestment => sharePrice * minShares;

  static DateTime _day(DateTime d) => DateTime(d.year, d.month, d.day);

  /// Calendar-day distance until close as of [now] (0 = closes today, negative = past).
  int daysLeftAt(DateTime now) => _day(closeDate).difference(_day(now)).inDays;

  /// Calendar-day distance until close (0 = closes today, negative = past).
  int get daysLeft => daysLeftAt(DateTime.now());

  static String _dayKey(DateTime d) => '${d.year}-${d.month}-${d.day}';

  /// True while the issue is open with confirmed dates through the end of its
  /// close date.
  ///
  /// This is deliberately date-based: cached listings from earlier runs must
  /// not linger once their close date has passed, and undated issues are never
  /// treated as open.
  bool isOpenAt(DateTime now) {
    if (status != 'open' || !datesConfirmed) return false;
    return !_day(now).isAfter(_day(closeDate));
  }

  /// True if closing today or tomorrow as of [now] (24-hour / last-day reminder band).
  bool closingUrgentAt(DateTime now) =>
      isOpenAt(now) && datesConfirmed && daysLeftAt(now) <= 1;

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
    open.sort((a, b) {
      if (a.datesConfirmed != b.datesConfirmed) {
        return a.datesConfirmed ? -1 : 1;
      }
      return a.closeDate.compareTo(b.closeDate);
    });
    return open;
  }

  /// Filters cached/fetched issues down to upcoming issues whose close date
  /// has not passed as of [now], deduped by id and by normalized
  /// (companyName, type, dates) signature, with dated issues first.
  static List<Ipo> filterUpcomingAt(Iterable<Ipo> ipos, DateTime now) {
    final seen = <String>{};
    final seenSignatures = <(String, String, String)>{};
    final upcoming = <Ipo>[];
    final today = _day(now);
    for (final ipo in ipos) {
      if (ipo.status != 'upcoming') continue;
      if (ipo.datesConfirmed && today.isAfter(_day(ipo.closeDate))) continue;
      if (ipo.id.isNotEmpty && !seen.add(ipo.id)) continue;
      final normalizedName = ipo.companyName.trim().toLowerCase();
      if (normalizedName.isNotEmpty) {
        final dateKey = ipo.datesConfirmed
            ? '${_dayKey(ipo.openDate)}|${_dayKey(ipo.closeDate)}'
            : 'undated';
        final sig = (normalizedName, ipo.type.trim().toLowerCase(), dateKey);
        if (!seenSignatures.add(sig)) continue;
      }
      upcoming.add(ipo);
    }
    upcoming.sort((a, b) {
      if (a.datesConfirmed != b.datesConfirmed) {
        return a.datesConfirmed ? -1 : 1;
      }
      return a.openDate.compareTo(b.openDate);
    });
    return upcoming;
  }

  /// Filters cached/fetched issues down to published results, dropping dated
  /// issues whose close date is more than 90 days before [now], deduping by
  /// non-empty id, and sorting newest close date first with undated last.
  static List<Ipo> filterRecentResultsAt(Iterable<Ipo> ipos, DateTime now) {
    final seen = <String>{};
    final results = <Ipo>[];
    final todayUtc = DateTime.utc(now.year, now.month, now.day);
    for (final ipo in ipos) {
      if (!ipo.hasResult) continue;
      if (ipo.datesConfirmed) {
        final closeUtc = DateTime.utc(
          ipo.closeDate.year,
          ipo.closeDate.month,
          ipo.closeDate.day,
        );
        if (todayUtc.difference(closeUtc).inDays > 90) continue;
      }
      if (ipo.id.isNotEmpty && !seen.add(ipo.id)) continue;
      results.add(ipo);
    }
    results.sort((a, b) {
      if (a.datesConfirmed != b.datesConfirmed) {
        return a.datesConfirmed ? -1 : 1;
      }
      if (!a.datesConfirmed) return 0;
      return b.closeDate.compareTo(a.closeDate);
    });
    return results;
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
    bool? datesConfirmed,
    String? issueManager,
    double? subscriptionRatio,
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
      datesConfirmed: datesConfirmed ?? this.datesConfirmed,
      issueManager: issueManager ?? this.issueManager,
      subscriptionRatio: subscriptionRatio ?? this.subscriptionRatio,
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
    final explicitConfirmed = json['datesConfirmed'] is bool
        ? json['datesConfirmed'] as bool
        : (open != null || close != null);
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
      datesConfirmed: explicitConfirmed,
      issueManager: json['issueManager']?.toString(),
      subscriptionRatio: (json['subscriptionRatio'] as num?)?.toDouble(),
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
    'datesConfirmed': datesConfirmed,
    if (issueManager != null) 'issueManager': issueManager,
    if (subscriptionRatio != null) 'subscriptionRatio': subscriptionRatio,
  };
}

class IpoResult {
  final String accountId;
  final String ipoId;
  final bool isAllotted;
  final int? allottedShares;

  /// One of: `allotted`, `not_allotted`, `pending`, `not_applied`, `error`.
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
  bool get isPending => status == 'pending';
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

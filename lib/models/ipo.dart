class Ipo {
  final String id;
  final String companyName;
  final String symbol;
  final String type;      // 'IPO', 'FPO', 'RIGHT', 'DEBENTURE', 'MUTUAL_FUND'
  final DateTime openDate;
  final DateTime closeDate;
  final double sharePrice;
  final int minShares;
  final String status;    // 'open', 'result_out', 'closed'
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

  /// Days remaining until close (0 = today, negative = past)
  int get daysLeft => closeDate.difference(DateTime.now()).inDays;

  /// True if closing within 24 hours
  bool get closingUrgent =>
      isOpen && closeDate.difference(DateTime.now()).inHours <= 24;

  factory Ipo.fromJson(Map<String, dynamic> json) => Ipo(
        id: json['id'] as String,
        companyName: json['companyName'] as String,
        symbol: json['symbol'] as String,
        type: json['type'] as String? ?? 'IPO',
        openDate: DateTime.parse(json['openDate'] as String),
        closeDate: DateTime.parse(json['closeDate'] as String),
        sharePrice: (json['sharePrice'] as num).toDouble(),
        minShares: json['minShares'] as int? ?? 10,
        status: json['status'] as String? ?? 'open',
        resultAvailable: json['resultAvailable'] as bool? ?? false,
      );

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
  // 'allotted', 'not_allotted', 'not_applied', 'pending' or 'error'
  final String status;
  final String? message; // Why, when the status alone doesn't say it

  const IpoResult({
    required this.accountId,
    required this.ipoId,
    required this.isAllotted,
    this.allottedShares,
    required this.status,
    this.message,
  });

  factory IpoResult.fromJson(Map<String, dynamic> json) => IpoResult(
        accountId: json['accountId'] as String,
        ipoId: json['ipoId'] as String,
        isAllotted: json['isAllotted'] as bool? ?? false,
        allottedShares: json['allottedShares'] as int?,
        status: json['status'] as String? ?? 'pending',
        message: json['message'] as String?,
      );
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

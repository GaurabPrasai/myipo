import 'dart:convert';

/// A record of one allotted IPO across one account — user tracks if they sold it
class AllotedTrade {
  final String id;
  final String accountId;
  final String accountName;
  final String ipoId;
  final String companyName;
  final String symbol;
  final String ipoType;
  final int sharesAllotted;
  final double issuePrice;      // price at allotment
  final DateTime allotedDate;
  final bool sold;
  final double? soldPrice;      // per share
  final DateTime? soldDate;

  const AllotedTrade({
    required this.id,
    required this.accountId,
    required this.accountName,
    required this.ipoId,
    required this.companyName,
    required this.symbol,
    required this.ipoType,
    required this.sharesAllotted,
    required this.issuePrice,
    required this.allotedDate,
    this.sold = false,
    this.soldPrice,
    this.soldDate,
  });

  double get investedAmount => sharesAllotted * issuePrice;
  double? get revenue => sold && soldPrice != null
      ? (soldPrice! - issuePrice) * sharesAllotted
      : null;
  double? get returnPct => sold && soldPrice != null
      ? ((soldPrice! - issuePrice) / issuePrice) * 100
      : null;

  AllotedTrade copyWith({
    bool? sold,
    double? soldPrice,
    DateTime? soldDate,
  }) => AllotedTrade(
    id: id, accountId: accountId, accountName: accountName,
    ipoId: ipoId, companyName: companyName, symbol: symbol, ipoType: ipoType,
    sharesAllotted: sharesAllotted, issuePrice: issuePrice, allotedDate: allotedDate,
    sold: sold ?? this.sold,
    soldPrice: soldPrice ?? this.soldPrice,
    soldDate: soldDate ?? this.soldDate,
  );

  Map<String, dynamic> toJson() => {
    'id': id, 'accountId': accountId, 'accountName': accountName,
    'ipoId': ipoId, 'companyName': companyName, 'symbol': symbol, 'ipoType': ipoType,
    'sharesAllotted': sharesAllotted, 'issuePrice': issuePrice,
    'allotedDate': allotedDate.toIso8601String(),
    'sold': sold, 'soldPrice': soldPrice,
    'soldDate': soldDate?.toIso8601String(),
  };

  factory AllotedTrade.fromJson(Map<String, dynamic> j) => AllotedTrade(
    id: j['id'], accountId: j['accountId'], accountName: j['accountName'],
    ipoId: j['ipoId'], companyName: j['companyName'], symbol: j['symbol'],
    ipoType: j['ipoType'] ?? 'IPO',
    sharesAllotted: j['sharesAllotted'], issuePrice: (j['issuePrice'] as num).toDouble(),
    allotedDate: DateTime.parse(j['allotedDate']),
    sold: j['sold'] ?? false,
    soldPrice: j['soldPrice'] != null ? (j['soldPrice'] as num).toDouble() : null,
    soldDate: j['soldDate'] != null ? DateTime.parse(j['soldDate']) : null,
  );
}

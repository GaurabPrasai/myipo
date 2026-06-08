import '../models/account.dart';
import '../models/ipo.dart';

/// ─────────────────────────────────────────────────────────────────────────────
///  IpoApiService  —  All network calls go here.
///  Implement the 4 methods below. The app is fully wired up.
/// ─────────────────────────────────────────────────────────────────────────────
class IpoApiService {
  static IpoApiService? _instance;
  IpoApiService._();
  static IpoApiService get instance => _instance ??= IpoApiService._();

  // ── IPO Listings ──────────────────────────────────────────────────────────

  /// Returns IPOs currently open for application.
  Future<List<Ipo>> fetchOpenIpos() async {
    // TODO: implement — replace mock below with your API call
    await Future.delayed(const Duration(milliseconds: 700));
    return _mockOpenIpos;
  }

  /// Returns IPOs whose results have been published (latest first).
  Future<List<Ipo>> fetchResultIpos() async {
    // TODO: implement
    await Future.delayed(const Duration(milliseconds: 500));
    return _mockResultIpos;
  }

  // ── Application ───────────────────────────────────────────────────────────

  /// Applies [account] to [ipo]. Called once per account sequentially.
  Future<ApplyResult> applyIpo({
    required Account account,
    required Ipo ipo,
  }) async {
    // TODO: implement — POST to MeroShare API
    // Available: account.boid, account.crn, account.pin,
    //            account.bankCrn, account.bankId, ipo.id
    await Future.delayed(const Duration(milliseconds: 900));
    return ApplyResult(
      accountId: account.id,
      success: true,
      message: 'Applied successfully',
    );
  }

  // ── Results ───────────────────────────────────────────────────────────────

  /// Checks IPO allotment for [account] in [ipo].
  Future<IpoResult> checkResult({
    required Account account,
    required Ipo ipo,
  }) async {
    // TODO: implement — GET result from MeroShare
    await Future.delayed(const Duration(milliseconds: 800));
    final allotted = account.name.hashCode % 2 == 0;
    return IpoResult(
      accountId: account.id,
      ipoId: ipo.id,
      isAllotted: allotted,
      allottedShares: allotted ? 10 : null,
      status: allotted ? 'allotted' : 'not_allotted',
    );
  }

  // ── Mock data — delete once real API is wired ─────────────────────────────

  static final _mockOpenIpos = [
    Ipo(
      id: 'mock-ipo-1',
      companyName: 'Himalayan Power Partner Ltd.',
      symbol: 'HPL',
      type: 'IPO',
      openDate: DateTime.now().subtract(const Duration(days: 1)),
      closeDate: DateTime.now().add(const Duration(hours: 20)),
      sharePrice: 100,
      minShares: 10,
      status: 'open',
    ),
    Ipo(
      id: 'mock-ipo-2',
      companyName: 'Nepal Infrastructure Bank Ltd.',
      symbol: 'NIBL',
      type: 'FPO',
      openDate: DateTime.now(),
      closeDate: DateTime.now().add(const Duration(days: 4)),
      sharePrice: 250,
      minShares: 10,
      status: 'open',
    ),
  ];

  static final _mockResultIpos = [
    Ipo(
      id: 'mock-result-1',
      companyName: 'Sunrise First Mutual Fund',
      symbol: 'SFMF',
      type: 'MUTUAL_FUND',
      openDate: DateTime.now().subtract(const Duration(days: 15)),
      closeDate: DateTime.now().subtract(const Duration(days: 10)),
      sharePrice: 10,
      minShares: 100,
      status: 'result_out',
      resultAvailable: true,
    ),
    Ipo(
      id: 'mock-result-2',
      companyName: 'Everest Hydro Power Co.',
      symbol: 'EHP',
      type: 'IPO',
      openDate: DateTime.now().subtract(const Duration(days: 30)),
      closeDate: DateTime.now().subtract(const Duration(days: 25)),
      sharePrice: 100,
      minShares: 10,
      status: 'result_out',
      resultAvailable: true,
    ),
  ];
}

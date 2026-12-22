/// Result of a successful MeroShare credential verification.
class AccountVerification {
  final String demat;
  final String boid;
  final String bankId;
  final String bankName;
  final bool passwordExpired;
  final bool accountExpired;
  final bool dematExpired;

  const AccountVerification({
    required this.demat,
    required this.boid,
    required this.bankId,
    required this.bankName,
    this.passwordExpired = false,
    this.accountExpired = false,
    this.dematExpired = false,
  });
}

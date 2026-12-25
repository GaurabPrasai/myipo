/// Raised when MeroShare/CDSC returns an HTML/WAF block page instead of JSON.
class WafChallengeException implements Exception {
  final String message;
  const WafChallengeException([
    this.message =
        'CDSC blocked this request temporarily (WAF). Please wait a moment and retry.',
  ]);

  @override
  String toString() => message;
}

/// Generic API failure with a user-readable message.
class IpoApiException implements Exception {
  final String message;
  const IpoApiException(this.message);

  @override
  String toString() => message;
}

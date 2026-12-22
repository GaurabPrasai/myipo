import 'dart:convert';
import 'package:http/http.dart' as http;

/// Fetches the public CDSC IPO-result company list used to populate the
/// results feed. Replaces the old headless WebView scraper with a lightweight
/// HTTP request to the documented public endpoint.
class HeadlessScraper {
  static HeadlessScraper? _instance;
  static HeadlessScraper get instance => _instance ??= HeadlessScraper._();
  HeadlessScraper._();

  static const _uploadedListUrl =
      'https://iporesult.cdsc.com.np/result/companyShares/fileUploaded';

  Future<dynamic> scrapeResultsHeadless() async {
    try {
      final response = await http.get(
        Uri.parse(_uploadedListUrl),
        headers: const {'Accept': 'application/json'},
      ).timeout(const Duration(seconds: 15));
      if (response.statusCode != 200) return null;
      final body = response.body.trim();
      if (body.isEmpty || body.startsWith('<')) return null;
      return jsonDecode(body);
    } catch (_) {
      return null;
    }
  }
}

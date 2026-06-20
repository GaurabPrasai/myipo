import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'dart:convert';
import 'dart:async';
import 'dart:math';

class HeadlessScraper {
  static HeadlessScraper? _instance;
  static HeadlessScraper get instance => _instance ??= HeadlessScraper._();
  HeadlessScraper._();

  Future<dynamic> scrapeResultsHeadless({int maxRetries = 3}) async {
    for (int attempt = 1; attempt <= maxRetries; attempt++) {
      try {
        print('🔄 Scrape attempt $attempt/$maxRetries...');
        final result = await _scrapeOnce();
        if (result != null) {
          print('✅ Success on attempt $attempt');
          return result;
        }
        print('⚠️ Attempt $attempt returned null, retrying...');
      } catch (e) {
        print('⚠️ Attempt $attempt failed: $e');
        if (attempt < maxRetries) {
          // Wait before retrying (exponential backoff)
          await Future.delayed(Duration(seconds: 2 * attempt));
        }
      }
    }

    print('❌ All $maxRetries scrape attempts failed');
    throw Exception('Scraper failed after $maxRetries attempts');
  }

  Future<dynamic> _scrapeOnce() async {
    final completer = Completer<dynamic>();
    bool completed = false;
    HeadlessInAppWebView? headlessWebView;

    try {
      headlessWebView = HeadlessInAppWebView(
        initialUrlRequest: URLRequest(
          url: WebUri(
            "https://iporesult.cdsc.com.np/result/companyShares/fileUploaded",
          ),
        ),
        onLoadStop: (controller, url) {
          if (!completed) {
            print('✅ Page loaded: $url');
            _scrapeAndComplete(controller, completer);
            completed = true;
          }
        },
        onReceivedError: (controller, request, error) {
          if (!completed) {
            completed = true;
            final msg = "Load error: ${error.description}";
            print('❌ $msg');
            completer.completeError(msg);
          }
        },
      );

      await headlessWebView.run();

      final result = await completer.future.timeout(
        Duration(seconds: 30),
        onTimeout: () {
          print('⏱️ Timeout waiting for data');
          throw TimeoutException('Scraper timeout');
        },
      );

      return result;
    } catch (e) {
      print('❌ _scrapeOnce error: $e');
      rethrow;
    } finally {
      await headlessWebView?.dispose();
    }
  }

  static Future<void> _scrapeAndComplete(
    InAppWebViewController controller,
    Completer<dynamic> completer,
  ) async {
    try {
      // Wait for specific elements to appear (smarter than fixed delay)
      print('⏳ Waiting for data to load...');
      final dataReady = await _waitForData(controller, maxWait: 20);

      if (!dataReady) {
        print('⚠️ Data did not load after 20 seconds');
        completer.complete(null);
        return;
      }

      // Try to extract data
      var result = await _extractData(controller);

      if (result != null && _isValidData(result)) {
        print('✅ Valid data extracted');
        completer.complete(result);
        return;
      }

      print('⚠️ No valid data found');
      completer.complete(null);
    } catch (e) {
      print('❌ _scrapeAndComplete error: $e');
      completer.completeError(e);
    }
  }

  /// Wait for specific indicators that data is loaded
  static Future<bool> _waitForData(
    InAppWebViewController controller, {
    int maxWait = 20,
  }) async {
    for (int i = 0; i < maxWait; i++) {
      try {
        // Check if any of these exist:
        // 1. A <pre> tag with JSON
        // 2. A table/list with data
        // 3. Window variables with data
        final hasData = await controller.evaluateJavascript(
          source: """
            (function() {
              // Check for <pre> tag with content
              const preTag = document.querySelector('pre');
              if (preTag && preTag.innerText && preTag.innerText.length > 50) {
                return true;
              }
              
              // Check for table or data elements
              const tables = document.querySelectorAll('table, [role="grid"], [data-testid], .data-container');
              if (tables.length > 0) {
                const firstTable = tables[0];
                if (firstTable.innerText && firstTable.innerText.length > 50) {
                  return true;
                }
              }
              
              // Check window variables
              if (window.__INITIAL_STATE__ || window.__data__ || window.pageData) {
                return true;
              }
              
              return false;
            })()
          """,
        );

        if (hasData == true) {
          print('✅ Data detected after ${i + 1} seconds');
          return true;
        }

        if (i < maxWait - 1) {
          await Future.delayed(Duration(seconds: 1));
        }
      } catch (e) {
        print('⚠️ Check failed (attempt ${i + 1}): $e');
        await Future.delayed(Duration(seconds: 1));
      }
    }

    return false;
  }

  /// Try multiple strategies to extract data safely
  static Future<dynamic> _extractData(InAppWebViewController controller) async {
    // Strategy 1: <pre> tag (most reliable for APIs)
    try {
      final preResult = await controller.evaluateJavascript(
        source: "document.querySelector('pre')?.innerText || ''",
      );
      if (preResult != null && preResult.toString().isNotEmpty) {
        final trimmed = preResult.toString().trim();
        if (trimmed.isNotEmpty && trimmed.length > 20) {
          try {
            print('📦 Parsing <pre> tag content...');
            return jsonDecode(trimmed);
          } catch (e) {
            print('⚠️ <pre> tag is not valid JSON: $e');
          }
        }
      }
    } catch (e) {
      print('⚠️ <pre> extraction failed: $e');
    }

    // Strategy 2: Window variables
    try {
      final result = await controller.evaluateJavascript(
        source: """
          (function() {
            if (window.__INITIAL_STATE__) return JSON.stringify(window.__INITIAL_STATE__);
            if (window.__data__) return JSON.stringify(window.__data__);
            if (window.pageData) return JSON.stringify(window.pageData);
            return null;
          })()
        """,
      );
      if (result != null && result.toString().isNotEmpty) {
        try {
          print('📦 Parsing window variable...');
          return jsonDecode(result.toString());
        } catch (e) {
          print('⚠️ Window data is not valid JSON: $e');
        }
      }
    } catch (e) {
      print('⚠️ Window extraction failed: $e');
    }

    // Strategy 3: Script tags
    try {
      final scriptData = await controller.evaluateJavascript(
        source: """
          (function() {
            const scripts = document.querySelectorAll('script[type="application/json"], script[type="text/javascript"]');
            for (let script of scripts) {
              const text = script.textContent.trim();
              if (text.length > 50) {
                try {
                  return JSON.stringify(JSON.parse(text));
                } catch(e) {}
              }
            }
            return null;
          })()
        """,
      );
      if (scriptData != null) {
        try {
          print('📦 Parsing script tag...');
          return jsonDecode(scriptData.toString());
        } catch (e) {
          print('⚠️ Script data is not valid JSON: $e');
        }
      }
    } catch (e) {
      print('⚠️ Script extraction failed: $e');
    }

    print('⚠️ Could not extract data using any method');
    return null;
  }

  /// Validate that the data looks correct
  static bool _isValidData(dynamic data) {
    if (data == null) return false;
    if (data is! Map) return false;
    if (data.isEmpty) return false;

    // Check if it has the structure we expect
    final hasBody = data.containsKey('body');
    final hasCompanyList =
        (data['body'] as Map?)?.containsKey('companyShareList') ?? false;

    if (hasBody && hasCompanyList) {
      print('✅ Data has expected structure');
      return true;
    }

    print('⚠️ Data structure unexpected: ${data.keys.join(', ')}');
    return false;
  }
}

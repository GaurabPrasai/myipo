import 'package:flutter/foundation.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'dart:convert';
import 'dart:async';

class HeadlessScraper {
  static HeadlessScraper? _instance;
  @visibleForTesting
  static set instance(HeadlessScraper value) => _instance = value;
  static HeadlessScraper get instance => _instance ??= HeadlessScraper._();
  HeadlessScraper._();

  Future<dynamic> scrapeResultsHeadless() async {
    final completer = Completer<dynamic>();
    bool completed = false;

    final headlessWebView = HeadlessInAppWebView(
      initialUrlRequest: URLRequest(
        url: WebUri(
          "https://iporesult.cdsc.com.np/result/companyShares/fileUploaded",
        ),
      ),
      onLoadStop: (controller, url) {
        if (!completed) {
          controller
              .evaluateJavascript(source: "document.documentElement.innerText")
              .then((result) {
                completed = true;
                try {
                  completer.complete(jsonDecode(result ?? '{}'));
                } catch (e) {
                  completer.completeError(e);
                }
              });
        }
      },
      onReceivedError: (controller, request, error) {
        if (!completed) {
          completed = true;
          completer.completeError("Load error: ${error.description}");
        }
      },
    );

    await headlessWebView.run();

    final result = await completer.future.timeout(
      Duration(seconds: 15),
      onTimeout: () => null,
    );

    await headlessWebView.dispose();
    return result;
  }
}

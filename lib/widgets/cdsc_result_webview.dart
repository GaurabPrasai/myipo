import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../theme/app_theme.dart';
import 'shared_widgets.dart';

/// Embeds CDSC's official public IPO result portal (`iporesult.cdsc.com.np`)
/// inside Android's System WebView so standard browser JS/cookies work cleanly
/// with manual user interaction and manual CAPTCHA entry. Bulk automatic
/// checks use [HeadlessCdscPortalClient] + on-device ONNX OCR instead.
class CdscResultWebView extends StatefulWidget {
  static final Uri portalUri = Uri.parse('https://iporesult.cdsc.com.np/');

  /// Optional builder used by widget tests to avoid platform channels.
  final Widget Function(BuildContext)? webViewBuilder;

  const CdscResultWebView({super.key, this.webViewBuilder});

  @override
  State<CdscResultWebView> createState() => CdscResultWebViewState();
}

class CdscResultWebViewState extends State<CdscResultWebView> {
  WebViewController? _controller;
  bool _loading = true;
  int _progress = 0;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (widget.webViewBuilder == null) {
      final controller = WebViewController()
        ..setJavaScriptMode(JavaScriptMode.unrestricted)
        ..setBackgroundColor(Colors.white)
        ..setNavigationDelegate(
          NavigationDelegate(
            onNavigationRequest: (request) {
              if (!request.isMainFrame) return NavigationDecision.navigate;
              final uri = Uri.tryParse(request.url);
              if (uri != null &&
                  uri.scheme == 'https' &&
                  uri.host.toLowerCase() == 'iporesult.cdsc.com.np') {
                return NavigationDecision.navigate;
              }
              return NavigationDecision.prevent;
            },
            onProgress: (progress) {
              if (!mounted) return;
              setState(() => _progress = progress);
            },
            onPageStarted: (_) {
              if (!mounted) return;
              setState(() {
                _error = null;
                _loading = true;
              });
            },
            onPageFinished: (_) {
              if (!mounted) return;
              setState(() {
                _loading = false;
                _progress = 100;
              });
            },
            onWebResourceError: (error) {
              if (!(error.isForMainFrame ?? true)) return;
              if (!mounted) return;
              setState(() {
                _loading = false;
                _error =
                    'Could not load CDSC result portal. Check your connection and retry.';
              });
            },
          ),
        )
        ..loadRequest(CdscResultWebView.portalUri);
      _controller = controller;
    } else {
      _loading = false;
      _progress = 100;
    }
  }

  Future<void> reload() async {
    if (widget.webViewBuilder != null) return;
    final controller = _controller;
    if (controller == null) return;
    setState(() {
      _error = null;
      _loading = true;
      _progress = 0;
    });
    await controller.loadRequest(CdscResultWebView.portalUri);
  }

  @override
  Widget build(BuildContext context) {
    final testBuilder = widget.webViewBuilder;
    if (testBuilder != null) {
      return testBuilder(context);
    }

    if (_error != null) {
      return ColoredBox(
        color: context.appSurface,
        child: EmptyState(
          icon: Icons.wifi_off_rounded,
          title: 'Portal unavailable',
          subtitle: _error,
          action: ElevatedButton.icon(
            onPressed: reload,
            icon: const Icon(Icons.refresh_rounded, size: 18),
            label: const Text('Retry'),
          ),
        ),
      );
    }

    final controller = _controller;
    return Column(
      children: [
        if (_loading && _progress < 100)
          LinearProgressIndicator(
            value: _progress > 0 ? _progress / 100.0 : null,
            minHeight: 2,
            backgroundColor: context.appBorder,
            color: context.appAccent,
          ),
        Expanded(
          child: controller == null
              ? ColoredBox(
                  color: context.appSurface,
                  child: const Center(child: AppSpinner(size: 28)),
                )
              : WebViewWidget(controller: controller),
        ),
      ],
    );
  }
}

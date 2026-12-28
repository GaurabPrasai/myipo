import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:ui' show Color;

import 'package:webview_flutter/webview_flutter.dart';

import '../utils/cdsc_json.dart';
import 'captcha_ocr_service.dart';
import 'iporesult_service.dart';

/// One BOID target for a bulk guest result check.
class BulkBoidTarget {
  final String id;
  final String label;
  final String boid;

  const BulkBoidTarget({this.id = '', required this.label, required this.boid});

  String get maskedBoid {
    if (boid.length >= 8) {
      return '${boid.substring(0, 4)}••••${boid.substring(boid.length - 4)}';
    }
    return '••••';
  }
}

/// Result for one target in a bulk CAPTCHA result run.
class BulkCaptchaCheckResult {
  final BulkBoidTarget target;
  final GuestResult? result;
  final String? error;
  final int attempts;

  const BulkCaptchaCheckResult({
    required this.target,
    this.result,
    this.error,
    this.attempts = 0,
  });

  /// True whenever there is no clear allotted / not allotted answer.
  bool get hasError => error != null || result?.isAllotted == null;

  bool get isAllotted => result?.isAllotted == true;

  bool get notAllotted => result?.isAllotted == false;

  int? get allottedKitta => result?.allottedKitta;

  String? get displayMessage {
    final err = error?.trim();
    if (err != null && err.isNotEmpty) return err;
    final message = result?.displayMessage;
    if (message == null && result?.isAllotted == null) {
      return 'CDSC did not return a clear result. Please check again.';
    }
    return message;
  }
}

/// Transport for the CDSC public result portal.
///
/// The production implementation runs inside a headless WebView so F5 WAF
/// challenges and session cookies behave like a normal browser session.
abstract class CdscPortalClient {
  Future<void> open();

  Future<GuestResultSession> fetchGuestIssues();

  Future<GuestCaptcha> reloadCaptcha({String? captchaIdentifier});

  Future<GuestResult> checkGuestResult({
    required String companyShareId,
    required String boid,
    required String userCaptcha,
    required String captchaIdentifier,
  });

  Future<void> dispose();
}

/// Snapshot of the loaded CDSC portal page used to detect WAF blocks,
/// security challenges, and when the Angular app is actually ready.
class CdscPageProbe {
  final String url;
  final String readyState;
  final String title;
  final bool blocked;
  final bool challenge;
  final bool hasApp;
  final bool hasForm;
  final bool hasCaptcha;
  final String appText;
  final String bodySnippet;

  const CdscPageProbe({
    this.url = '',
    this.readyState = '',
    this.title = '',
    this.blocked = false,
    this.challenge = false,
    this.hasApp = false,
    this.hasForm = false,
    this.hasCaptcha = false,
    this.appText = '',
    this.bodySnippet = '',
  });

  factory CdscPageProbe.fromMap(Map<String, dynamic> map) {
    return CdscPageProbe(
      url: map['url']?.toString() ?? '',
      readyState: map['readyState']?.toString() ?? '',
      title: map['title']?.toString() ?? '',
      blocked: map['blocked'] == true,
      challenge: map['challenge'] == true,
      hasApp: map['hasApp'] == true,
      hasForm: map['hasForm'] == true,
      hasCaptcha: map['hasCaptcha'] == true,
      appText: map['appText']?.toString() ?? '',
      bodySnippet: map['bodySnippet']?.toString() ?? '',
    );
  }

  bool get _isComplete => readyState.toLowerCase() == 'complete';

  /// True when the page is an F5/CDSC block page instead of the portal.
  bool get isBlocked {
    if (blocked) return true;
    final titleLower = title.toLowerCase();
    final snippet = bodySnippet.toLowerCase();
    final urlLower = url.toLowerCase();
    return titleLower.contains('request rejected') ||
        snippet.contains('request rejected') ||
        snippet.contains('the requested url was rejected') ||
        urlLower.contains('reject') ||
        (snippet.contains('access denied') && snippet.contains('support id'));
  }

  bool get isChallenge => challenge || url.toLowerCase().contains('/tsb/');

  /// True when the Angular portal loaded a real CAPTCHA image, which proves
  /// the portal's own API request succeeded in this WebView session.
  bool get isReady => _isComplete && !isBlocked && !isChallenge && hasCaptcha;

  /// Fallback readiness when the CAPTCHA selector changes: the portal shell
  /// (form + app root) is rendered and no WAF/challenge is active.
  bool get isPortalShellReady =>
      _isComplete && !isBlocked && !isChallenge && hasApp && hasForm;
}

/// Raw HTTP response returned by the in-page `fetch` bridge.
class CdscFetchResponse {
  final int status;
  final String body;

  const CdscFetchResponse({required this.status, required this.body});

  /// True when the response looks like an F5 WAF block rather than an API
  /// response. These are retried after reloading the portal page.
  bool get isBlocked => status == 403 || status == 429 || isCdscWafBody(body);
}

/// Low-level headless browser session used by [HeadlessCdscPortalClient].
///
/// Injectable so tests can simulate WAF blocks, security challenges, and
/// readiness without a real WebView.
abstract class CdscHeadlessTransport {
  Future<void> loadPortal();

  Future<CdscPageProbe> probe();

  Future<CdscFetchResponse> request(
    String path, {
    String method = 'GET',
    Map<String, dynamic>? payload,
  });

  Future<void> dispose();
}

/// JavaScript injected into the portal page to report its readiness state.
String buildPortalProbeScript(String bridgeName, String id) {
  final idLiteral = jsonEncode(id);
  return '''
(function() {
  var id = $idLiteral;
  function send(payload) {
    $bridgeName.postMessage(JSON.stringify({ id: id, ok: true, probe: payload }));
  }
  try {
    var body = document.body;
    var bodyText = body && body.innerText ? String(body.innerText) : '';
    var title = document.title ? String(document.title) : '';
    var captcha = document.querySelector(
      'img[alt="captcha"], img[alt="Captcha"], img[src*="captcha"]:not([src*="blank"]), #captchaImage'
    );
    var captchaReady = false;
    if (captcha) {
      var src = String(captcha.currentSrc || captcha.src || '');
      var lowerSrc = src.toLowerCase();
      captchaReady =
        lowerSrc.indexOf('blankcaptcha') < 0 &&
        captcha.complete !== false &&
        (captcha.naturalWidth || 0) > 0;
    }
    var appRoot = document.querySelector('app-root');
    var form = document.querySelector(
      '#boid, #userCaptcha, ng-select, button[type="submit"]'
    );
    var href = String(location.href || '');
    var lowerHref = href.toLowerCase();
    var challenge =
      !!document.querySelector(
        'iframe[id*="TSBrPFrame"], iframe[src*="/tsb/"], #tsbChallenge'
      ) ||
      lowerHref.indexOf('/tsb/') >= 0;
    var lowerText = bodyText.toLowerCase();
    var lowerTitle = title.toLowerCase();
    var blocked =
      lowerTitle.indexOf('request rejected') >= 0 ||
      lowerText.indexOf('request rejected') >= 0 ||
      lowerText.indexOf('the requested url was rejected') >= 0 ||
      lowerHref.indexOf('reject') >= 0 ||
      (lowerText.indexOf('access denied') >= 0 &&
        lowerText.indexOf('support id') >= 0);
    send({
      url: href,
      readyState: String(document.readyState || ''),
      title: title,
      blocked: blocked,
      challenge: challenge,
      hasApp: !!appRoot,
      hasForm: !!form,
      hasCaptcha: captchaReady,
      appText: appRoot && appRoot.innerText
        ? String(appRoot.innerText).trim().slice(0, 200)
        : '',
      bodySnippet: bodyText.trim().slice(0, 200)
    });
  } catch (e) {
    send({ error: String(e) });
  }
})();
''';
}

/// JavaScript injected into the portal page to call an API with the page's own
/// session cookies and browser headers.
String buildPortalFetchScript({
  required String bridgeName,
  required String id,
  required String path,
  required String method,
  Map<String, dynamic>? payload,
}) {
  final idLiteral = jsonEncode(id);
  final pathLiteral = jsonEncode(path);
  final methodLiteral = jsonEncode(method.toUpperCase());
  final bodyLiteral = payload == null
      ? 'null'
      : jsonEncode(jsonEncode(payload));
  return '''
(function() {
  var id = $idLiteral;
  var headers = { 'Accept': 'application/json, text/plain, */*' };
  var options = {
    method: $methodLiteral,
    credentials: 'include',
    referrerPolicy: 'strict-origin-when-cross-origin',
    headers: headers
  };
  var bodyText = $bodyLiteral;
  if (bodyText !== null) {
    headers['Content-Type'] = 'application/json; charset=UTF-8';
    options.body = bodyText;
  }
  fetch($pathLiteral, options)
    .then(function(response) {
      return response.text().then(function(text) {
        $bridgeName.postMessage(JSON.stringify({
          id: id,
          ok: true,
          status: response.status,
          body: text
        }));
      });
    })
    .catch(function(error) {
      $bridgeName.postMessage(JSON.stringify({
        id: id,
        ok: false,
        error: String(error)
      }));
    });
})();
''';
}

/// Android System WebView implementation of [CdscHeadlessTransport].
class _WebViewCdscHeadlessTransport implements CdscHeadlessTransport {
  final Duration timeout;
  final WebViewController Function()? controllerFactory;

  WebViewController? _controller;
  bool _disposed = false;
  bool _configured = false;
  String? _lastLoadError;
  int? _lastPortalHttpStatus;
  Completer<void>? _pageLoadCompleter;
  final Map<String, Completer<Map<String, dynamic>>> _pendingRequests = {};
  int _requestCounter = 0;

  _WebViewCdscHeadlessTransport({
    required this.timeout,
    this.controllerFactory,
  });

  Future<WebViewController> _ensureController() async {
    final existing = _controller;
    if (existing != null && _configured) return existing;
    final controller = controllerFactory?.call() ?? WebViewController();
    _controller = controller;
    await controller.setJavaScriptMode(JavaScriptMode.unrestricted);
    await controller.setBackgroundColor(const Color(0x00000000));
    await controller.setUserAgent(
      HeadlessCdscPortalClient.mobileChromeUserAgent,
    );
    await controller.addJavaScriptChannel(
      HeadlessCdscPortalClient._bridgeName,
      onMessageReceived: _handleBridgeMessage,
    );
    await controller.setNavigationDelegate(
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
        onPageFinished: (_) {
          final completer = _pageLoadCompleter;
          if (completer != null && !completer.isCompleted) {
            completer.complete();
          }
        },
        onHttpError: (error) {
          final uri = error.request?.uri ?? error.response?.uri;
          if (uri == null) return;
          final path = uri.path;
          if (uri.host.toLowerCase() != 'iporesult.cdsc.com.np' ||
              (path.isNotEmpty && path != '/')) {
            return;
          }
          _lastPortalHttpStatus ??= error.response?.statusCode;
        },
        onWebResourceError: (error) {
          if (!(error.isForMainFrame ?? true)) return;
          _lastLoadError ??= error.description;
          final completer = _pageLoadCompleter;
          if (completer != null && !completer.isCompleted) {
            completer.completeError(
              IpoApiException(
                'Could not load CDSC result portal. ${error.description}',
              ),
            );
          }
        },
      ),
    );
    _configured = true;
    return controller;
  }

  @override
  Future<void> loadPortal() async {
    if (_disposed) {
      throw const IpoApiException('CDSC headless WebView was disposed.');
    }
    final controller = await _ensureController();
    _lastLoadError = null;
    _lastPortalHttpStatus = null;
    final pageLoad = Completer<void>();
    _pageLoadCompleter = pageLoad;
    try {
      await controller.loadRequest(HeadlessCdscPortalClient.portalUri);
      await pageLoad.future.timeout(timeout);
    } on TimeoutException {
      throw IpoApiException(
        'Could not load CDSC result portal in time'
        '${_lastLoadError == null ? '' : ': $_lastLoadError'}. Please retry.',
      );
    } on IpoApiException {
      rethrow;
    } catch (e) {
      throw IpoApiException(
        'Could not load CDSC result portal in the headless WebView.'
        '${_lastLoadError == null ? '' : ' $_lastLoadError'}',
      );
    } finally {
      if (identical(_pageLoadCompleter, pageLoad)) {
        _pageLoadCompleter = null;
      }
    }
  }

  void _handleBridgeMessage(JavaScriptMessage message) {
    try {
      final decoded = jsonDecode(message.message);
      if (decoded is! Map) return;
      final map = Map<String, dynamic>.from(decoded);
      final id = map['id']?.toString();
      if (id == null) return;
      final completer = _pendingRequests.remove(id);
      if (completer == null || completer.isCompleted) return;
      final ok = map['ok'] == true;
      if (!ok) {
        completer.completeError(
          IpoApiException(
            map['error']?.toString() ?? 'CDSC portal request failed.',
          ),
        );
        return;
      }
      completer.complete(map);
    } catch (_) {
      // Ignore malformed bridge messages.
    }
  }

  Future<Map<String, dynamic>> _runScript(
    String Function(String id) buildScript, {
    Duration? waitTimeout,
  }) async {
    if (_disposed) {
      throw const IpoApiException('CDSC headless WebView was disposed.');
    }
    final controller = _controller;
    if (controller == null) {
      throw const IpoApiException('CDSC headless WebView is not available.');
    }
    final id =
        'myipo_${_requestCounter++}_${DateTime.now().microsecondsSinceEpoch}';
    final completer = Completer<Map<String, dynamic>>();
    _pendingRequests[id] = completer;
    try {
      await controller.runJavaScript(buildScript(id));
      return await completer.future.timeout(waitTimeout ?? timeout);
    } finally {
      _pendingRequests.remove(id);
    }
  }

  @override
  Future<CdscPageProbe> probe() async {
    try {
      final response = await _runScript(
        (id) =>
            buildPortalProbeScript(HeadlessCdscPortalClient._bridgeName, id),
        waitTimeout: const Duration(seconds: 4),
      );
      final probe = response['probe'];
      if (probe is Map) {
        final map = Map<String, dynamic>.from(probe);
        final error = map['error']?.toString();
        if (error != null && error.isNotEmpty) {
          throw IpoApiException(error);
        }
        final parsed = CdscPageProbe.fromMap(map);
        final status = _lastPortalHttpStatus;
        if (status == 403 || status == 429) {
          return CdscPageProbe(
            url: parsed.url,
            readyState: parsed.readyState,
            title: parsed.title,
            blocked: true,
            challenge: parsed.challenge,
            hasApp: parsed.hasApp,
            hasForm: parsed.hasForm,
            hasCaptcha: parsed.hasCaptcha,
            appText: parsed.appText,
            bodySnippet: parsed.bodySnippet,
          );
        }
        return parsed;
      }
      throw const IpoApiException(
        'CDSC page probe returned an unexpected response.',
      );
    } on TimeoutException {
      throw const IpoApiException('CDSC page probe timed out.');
    }
  }

  @override
  Future<CdscFetchResponse> request(
    String path, {
    String method = 'GET',
    Map<String, dynamic>? payload,
  }) async {
    final Map<String, dynamic> response;
    try {
      response = await _runScript(
        (id) => buildPortalFetchScript(
          bridgeName: HeadlessCdscPortalClient._bridgeName,
          id: id,
          path: path,
          method: method,
          payload: payload,
        ),
      );
    } on TimeoutException {
      throw const IpoApiException(
        'CDSC result portal timed out inside the headless WebView. Please retry.',
      );
    } on IpoApiException {
      rethrow;
    } catch (e) {
      throw IpoApiException('Could not reach CDSC result portal: $e');
    }
    final status = response['status'];
    if (status is! num) {
      throw const IpoApiException(
        'CDSC result portal returned an unexpected response. Please retry.',
      );
    }
    return CdscFetchResponse(
      status: status.toInt(),
      body: response['body']?.toString() ?? '',
    );
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _controller = null;
    final pageLoad = _pageLoadCompleter;
    _pageLoadCompleter = null;
    if (pageLoad != null && !pageLoad.isCompleted) {
      pageLoad.completeError(
        const IpoApiException('CDSC headless WebView was disposed.'),
      );
    }
    final pending = List<Completer<Map<String, dynamic>>>.from(
      _pendingRequests.values,
    );
    _pendingRequests.clear();
    for (final completer in pending) {
      if (!completer.isCompleted) {
        completer.completeError(
          const IpoApiException('CDSC headless WebView was disposed.'),
        );
      }
    }
  }
}

enum _PortalReadiness { ready, blocked, challenge, loading }

/// Headless Android System WebView driver for the CDSC public result portal.
///
/// Loads `https://iporesult.cdsc.com.np/` in an unattached WebView (no UI),
/// waits for the Angular portal (and any F5 WAF challenge) to finish loading,
/// then executes same-origin `fetch` calls through a JavaScript bridge.
/// Transient 403/WAF responses reload the portal session and retry.
class HeadlessCdscPortalClient implements CdscPortalClient {
  static final Uri portalUri = Uri.parse('https://iporesult.cdsc.com.np/');
  static const String _bridgeName = 'MyIpoCdscBridge';

  /// A standard mobile Chrome UA without Android WebView's `; wv` marker,
  /// which CDSC's WAF flags as an automated client.
  static const String mobileChromeUserAgent =
      'Mozilla/5.0 (Linux; Android 10; K) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/140.0.0.0 Mobile Safari/537.36';

  static const int _shellReadyProbeThreshold = 4;

  final Duration timeout;
  final Duration retryDelay;
  final Duration probeInterval;

  /// How long an F5 bot-defense challenge iframe may stay on screen before the
  /// portal is reloaded.
  final Duration challengeGrace;
  final int maxWafRetries;
  final WebViewController Function()? controllerFactory;
  final CdscHeadlessTransport Function()? transportFactory;
  final Future<void> Function(Duration)? sleep;

  CdscHeadlessTransport? _transport;
  bool _opened = false;
  bool _disposed = false;

  HeadlessCdscPortalClient({
    this.timeout = const Duration(seconds: 25),
    this.retryDelay = const Duration(milliseconds: 800),
    this.probeInterval = const Duration(milliseconds: 500),
    this.challengeGrace = const Duration(seconds: 8),
    this.maxWafRetries = 2,
    this.controllerFactory,
    this.transportFactory,
    this.sleep,
  });

  Future<void> _wait(Duration duration) async {
    if (duration <= Duration.zero) return;
    final sleeper = sleep;
    if (sleeper != null) {
      await sleeper(duration);
    } else {
      await Future<void>.delayed(duration);
    }
  }

  CdscHeadlessTransport _createTransport() {
    final factory = transportFactory;
    if (factory != null) return factory();
    return _WebViewCdscHeadlessTransport(
      timeout: timeout,
      controllerFactory: controllerFactory,
    );
  }

  @override
  Future<void> open() async {
    if (_disposed) {
      throw const IpoApiException('CDSC headless WebView was disposed.');
    }
    if (_opened) return;

    final transport = _transport ??= _createTransport();
    try {
      await _openWithReadiness(transport);
      _opened = true;
    } catch (e) {
      if (identical(_transport, transport)) {
        _transport = null;
        await transport.dispose();
      }
      if (e is IpoApiException || e is WafChallengeException) rethrow;
      throw IpoApiException(
        'Could not open CDSC result portal in the headless WebView. $e',
      );
    }
  }

  Future<void> _openWithReadiness(CdscHeadlessTransport transport) async {
    await _loadUntilReady(transport, attempts: maxWafRetries + 1);
  }

  Future<void> _recoverFromWaf(CdscHeadlessTransport transport) async {
    await _loadUntilReady(transport, attempts: maxWafRetries + 1);
  }

  Future<void> _loadUntilReady(
    CdscHeadlessTransport transport, {
    required int attempts,
  }) async {
    for (var attempt = 0; attempt < attempts; attempt++) {
      await transport.loadPortal();
      final readiness = await _waitForReady(transport);
      if (readiness == _PortalReadiness.ready) return;
      if (readiness == _PortalReadiness.loading) {
        throw const IpoApiException(
          'CDSC result portal did not finish loading. Check your connection '
          'and retry.',
        );
      }
      if (attempt + 1 < attempts) {
        await _wait(retryDelay);
        continue;
      }
      if (readiness == _PortalReadiness.challenge) {
        throw const WafChallengeException(
          'CDSC security check did not finish in the automatic browser. Retry '
          'in a moment or use the manual portal tab.',
        );
      }
      throw const WafChallengeException(
        'CDSC blocked the automatic browser request (403/WAF). Wait a few '
        'seconds and retry, or use the manual portal tab.',
      );
    }
    throw const WafChallengeException();
  }

  Future<_PortalReadiness> _waitForReady(
    CdscHeadlessTransport transport,
  ) async {
    final deadline = DateTime.now().add(timeout);
    var shellStreak = 0;
    DateTime? challengeSince;
    CdscPageProbe? lastProbe;
    while (true) {
      try {
        final probe = await transport.probe();
        lastProbe = probe;
        if (probe.isBlocked) return _PortalReadiness.blocked;
        if (probe.isChallenge) {
          shellStreak = 0;
          challengeSince ??= DateTime.now();
          if (!DateTime.now().isBefore(challengeSince.add(challengeGrace))) {
            return _PortalReadiness.challenge;
          }
        } else if (probe.isReady) {
          return _PortalReadiness.ready;
        } else if (probe.isPortalShellReady) {
          challengeSince = null;
          shellStreak++;
          if (shellStreak >= _shellReadyProbeThreshold) {
            return _PortalReadiness.ready;
          }
        } else {
          challengeSince = null;
          shellStreak = 0;
        }
      } catch (_) {
        // The page may be navigating or its JS context may be resetting.
        shellStreak = 0;
        challengeSince = null;
      }
      final now = DateTime.now();
      if (!now.isBefore(deadline)) break;
      await _wait(probeInterval);
    }
    if (lastProbe?.isBlocked == true) return _PortalReadiness.blocked;
    if (lastProbe?.isChallenge == true) return _PortalReadiness.challenge;
    return _PortalReadiness.loading;
  }

  Future<dynamic> _callPortal(
    String path, {
    String method = 'GET',
    Map<String, dynamic>? payload,
  }) async {
    if (_disposed) {
      throw const IpoApiException('CDSC headless WebView was disposed.');
    }
    await open();
    final transport = _transport;
    if (transport == null) {
      throw const IpoApiException('CDSC headless WebView is not available.');
    }

    for (var attempt = 0; attempt <= maxWafRetries; attempt++) {
      final CdscFetchResponse response;
      try {
        response = await transport.request(
          path,
          method: method,
          payload: payload,
        );
      } on IpoApiException {
        rethrow;
      } on WafChallengeException {
        rethrow;
      } catch (e) {
        throw IpoApiException('Could not reach CDSC result portal: $e');
      }

      if (response.isBlocked) {
        if (attempt >= maxWafRetries) {
          throw const WafChallengeException(
            'CDSC temporarily blocked the portal request (403/WAF). Wait a '
            'few seconds and retry, or use the manual portal tab.',
          );
        }
        await _wait(retryDelay);
        await _recoverFromWaf(transport);
        continue;
      }

      if (response.status < 200 || response.status >= 300) {
        dynamic decodedError;
        try {
          decodedError = jsonDecode(response.body);
        } catch (_) {
          decodedError = null;
        }
        if (decodedError is Map) return decodedError;
        throw IpoApiException(
          'CDSC result portal request failed (${response.status}). '
          'Please retry.',
        );
      }
      return decodeCdscJson(response.body);
    }
    throw const WafChallengeException();
  }

  @override
  Future<GuestResultSession> fetchGuestIssues() async {
    final decoded = await _callPortal('/result/companyShares/fileUploaded');
    return parseGuestResultSession(decoded);
  }

  @override
  Future<GuestCaptcha> reloadCaptcha({String? captchaIdentifier}) async {
    final identifier = captchaIdentifier?.trim() ?? '';
    final payload = <String, dynamic>{};
    if (identifier.isNotEmpty) payload['captchaIdentifier'] = identifier;
    final decoded = await _callPortal(
      '/result/captcha/reload',
      method: 'POST',
      payload: payload,
    );
    return parseGuestCaptcha(decoded, fallbackIdentifier: identifier);
  }

  @override
  Future<GuestResult> checkGuestResult({
    required String companyShareId,
    required String boid,
    required String userCaptcha,
    required String captchaIdentifier,
  }) async {
    final decoded = await _callPortal(
      '/result/result/check',
      method: 'POST',
      payload: {
        'companyShareId': companyShareId,
        'boid': boid,
        'userCaptcha': userCaptcha,
        'captchaIdentifier': captchaIdentifier,
      },
    );
    return parseGuestResult(decoded);
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _opened = false;
    final transport = _transport;
    _transport = null;
    if (transport != null) {
      await transport.dispose();
    }
  }
}

class _CaptchaState {
  final String identifier;
  final String? data;

  const _CaptchaState(this.identifier, this.data);
}

/// Runs ONNX OCR over CDSC CAPTCHA images from the headless portal session and
/// checks a batch of BOIDs sequentially.
class CdscBulkResultRunner {
  final CdscPortalClient client;
  final CaptchaOcrEngine ocr;
  final int maxCaptchaAttempts;
  final Duration pacing;
  final int pacingJitterMs;
  final Duration retryDelay;
  final Future<void> Function(Duration)? sleep;
  final Random _random;

  _CaptchaState? _cachedCaptcha;

  CdscBulkResultRunner({
    required this.client,
    required this.ocr,
    this.maxCaptchaAttempts = 5,
    this.pacing = const Duration(milliseconds: 1000),
    this.pacingJitterMs = 400,
    this.retryDelay = const Duration(milliseconds: 350),
    this.sleep,
    Random? random,
  }) : _random = random ?? Random();

  Future<void> _wait(Duration duration) async {
    if (duration <= Duration.zero) return;
    final sleeper = sleep;
    if (sleeper != null) {
      await sleeper(duration);
    } else {
      await Future<void>.delayed(duration);
    }
  }

  /// Opens the headless portal and fetches published issues + initial CAPTCHA.
  Future<List<GuestIssue>> loadIssues() async {
    await client.open();
    final session = await client.fetchGuestIssues();
    _cachedCaptcha = _CaptchaState(
      session.captchaIdentifier,
      session.captchaData,
    );
    return session.issues;
  }

  /// Checks every [target] sequentially using ONNX OCR to read the CAPTCHA.
  Future<List<BulkCaptchaCheckResult>> checkBulk({
    required String companyShareId,
    required List<BulkBoidTarget> targets,
    void Function(int index, BulkBoidTarget target)? onTargetStarted,
    void Function(int completed, int total, BulkCaptchaCheckResult result)?
    onResult,
    bool Function()? isCancelled,
  }) async {
    if (targets.isEmpty) return const [];

    await client.open();
    var session = _cachedCaptcha;
    _cachedCaptcha = null;
    if (session == null) {
      final loaded = await client.fetchGuestIssues();
      session = _CaptchaState(loaded.captchaIdentifier, loaded.captchaData);
    }

    var currentCaptcha = session;
    var lastIdentifier = session.identifier;
    final results = <BulkCaptchaCheckResult>[];

    for (var i = 0; i < targets.length; i++) {
      if (isCancelled?.call() == true) break;
      final target = targets[i];
      onTargetStarted?.call(i, target);

      BulkCaptchaCheckResult outcome;
      try {
        outcome = await _checkTargetWithRetries(
          companyShareId: companyShareId,
          target: target,
          initialCaptcha: currentCaptcha,
          onFreshCaptcha: (fresh) {
            currentCaptcha = fresh;
            if (fresh.identifier.isNotEmpty) {
              lastIdentifier = fresh.identifier;
            }
          },
          getFallbackIdentifier: () => lastIdentifier,
        );
      } catch (e) {
        outcome = BulkCaptchaCheckResult(
          target: target,
          attempts: 0,
          error: e is IpoApiException || e is WafChallengeException
              ? e.toString()
              : 'Could not check this BOID right now.',
        );
      }
      // A submitted check consumes the captcha; always refresh for the next BOID.
      currentCaptcha = _CaptchaState(lastIdentifier, null);

      results.add(outcome);
      onResult?.call(results.length, targets.length, outcome);

      if (i < targets.length - 1 && isCancelled?.call() != true) {
        final jitter = pacingJitterMs > 0
            ? _random.nextInt(pacingJitterMs + 1)
            : 0;
        await _wait(pacing + Duration(milliseconds: jitter));
      }
    }
    return results;
  }

  Future<BulkCaptchaCheckResult> _checkTargetWithRetries({
    required String companyShareId,
    required BulkBoidTarget target,
    required _CaptchaState initialCaptcha,
    required void Function(_CaptchaState fresh) onFreshCaptcha,
    required String Function() getFallbackIdentifier,
  }) async {
    var captcha = initialCaptcha;
    var attempts = 0;
    String? lastError;

    while (attempts < maxCaptchaAttempts) {
      attempts++;
      try {
        if (captcha.data == null || captcha.data!.trim().isEmpty) {
          final fresh = await client.reloadCaptcha(
            captchaIdentifier: getFallbackIdentifier(),
          );
          captcha = _CaptchaState(fresh.captchaIdentifier, fresh.captchaData);
          onFreshCaptcha(captcha);
          if (captcha.data == null || captcha.data!.trim().isEmpty) {
            lastError = 'CDSC returned an empty CAPTCHA image.';
            await _wait(retryDelay);
            continue;
          }
        }

        final imageBytes = decodeCaptchaImage(captcha.data);
        if (imageBytes == null) {
          lastError = 'Could not decode the CAPTCHA image returned by CDSC.';
          captcha = _CaptchaState(getFallbackIdentifier(), null);
          onFreshCaptcha(captcha);
          await _wait(retryDelay);
          continue;
        }

        final reading = await ocr.recognize(imageBytes);
        final captchaText = reading.text.trim();
        if (captchaText.isEmpty) {
          lastError = 'ONNX OCR returned an empty CAPTCHA reading.';
          captcha = _CaptchaState(getFallbackIdentifier(), null);
          onFreshCaptcha(captcha);
          await _wait(retryDelay);
          continue;
        }

        final result = await client.checkGuestResult(
          companyShareId: companyShareId,
          boid: target.boid,
          userCaptcha: captchaText,
          captchaIdentifier: captcha.identifier,
        );

        if (_isCaptchaRejected(result)) {
          lastError = result.displayMessage ?? 'CAPTCHA was rejected by CDSC.';
          captcha = _CaptchaState(getFallbackIdentifier(), null);
          onFreshCaptcha(captcha);
          if (attempts < maxCaptchaAttempts) {
            await _wait(retryDelay);
          }
          continue;
        }

        return BulkCaptchaCheckResult(
          target: target,
          result: result,
          attempts: attempts,
        );
      } on CaptchaOcrException catch (e) {
        lastError = e.message;
        captcha = _CaptchaState(getFallbackIdentifier(), null);
        onFreshCaptcha(captcha);
        if (attempts < maxCaptchaAttempts) await _wait(retryDelay);
      } on IpoApiException catch (e) {
        if (_looksLikeCaptchaMessage(e.message) &&
            attempts < maxCaptchaAttempts) {
          lastError = e.message;
          captcha = _CaptchaState(getFallbackIdentifier(), null);
          onFreshCaptcha(captcha);
          await _wait(retryDelay);
          continue;
        }
        rethrow;
      }
    }

    return BulkCaptchaCheckResult(
      target: target,
      attempts: attempts,
      error:
          lastError ??
          'Could not verify CAPTCHA for this BOID after $attempts attempts.',
    );
  }

  bool _isCaptchaRejected(GuestResult result) {
    if (result.isAllotted != null) return false;
    final message = result.displayMessage;
    if (message == null) return false;
    return _looksLikeCaptchaMessage(message);
  }

  bool _looksLikeCaptchaMessage(String message) {
    final lower = message.toLowerCase();
    if (!lower.contains('captcha')) return false;
    return lower.contains('invalid') ||
        lower.contains('incorrect') ||
        lower.contains('wrong') ||
        lower.contains('expired') ||
        lower.contains('mismatch') ||
        lower.contains('try again') ||
        lower.contains('please');
  }

  Future<void> dispose() async {
    await client.dispose();
    await ocr.dispose();
  }
}

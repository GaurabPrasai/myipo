import 'dart:async';
import 'dart:convert';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';

import 'notification_service.dart';

/// Top-level background handler required by `firebase_messaging`.
@pragma('vm:entry-point')
Future<void> firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  await Firebase.initializeApp();
}

/// Parsed deep-link metadata attached to FCM topic notifications.
class PushDeepLink {
  final String type; // ipo_open | ipo_closing | ipo_result
  final String issueId;
  final String symbol;

  const PushDeepLink({
    required this.type,
    required this.issueId,
    required this.symbol,
  });

  static PushDeepLink? fromData(Map<String, dynamic> data) {
    final type = (data['type'] ?? '').toString().trim();
    if (type.isEmpty) return null;
    return PushDeepLink(
      type: type,
      issueId: (data['issueId'] ?? '').toString().trim(),
      symbol: (data['symbol'] ?? '').toString().trim(),
    );
  }

  static PushDeepLink? fromPayload(String? payload) {
    if (payload == null || payload.trim().isEmpty) return null;
    try {
      final decoded = jsonDecode(payload);
      if (decoded is Map) {
        return fromData(Map<String, dynamic>.from(decoded));
      }
    } catch (_) {}
    return null;
  }

  String toPayload() => jsonEncode({
    'type': type,
    'issueId': issueId,
    'symbol': symbol,
  });
}

/// Real Firebase Cloud Messaging topic service for `myipo` (Android).
class PushService {
  static const List<String> topics = [
    'ipo_open',
    'ipo_closing',
    'ipo_result',
  ];

  static PushService? _instance;
  static PushService get instance => _instance ??= PushService._();
  PushService._();

  final FirebaseMessaging _messaging = FirebaseMessaging.instance;
  bool _initialized = false;
  StreamSubscription<RemoteMessage>? _onMessageSub;
  StreamSubscription<RemoteMessage>? _onOpenSub;
  void Function(PushDeepLink link)? _onDeepLink;

  Future<void> initialize({
    required void Function(PushDeepLink link) onDeepLink,
  }) async {
    _onDeepLink = onDeepLink;
    if (_initialized) return;
    _initialized = true;

    await NotificationService.instance.initialize(
      onNotificationTap: (payload) {
        final link = PushDeepLink.fromPayload(payload);
        if (link != null) _onDeepLink?.call(link);
      },
    );

    _onMessageSub = FirebaseMessaging.onMessage.listen((message) {
      final notification = message.notification;
      final deepLink = PushDeepLink.fromData(message.data);
      final title = notification?.title ?? (message.data['title']?.toString() ?? '');
      final body = notification?.body ?? (message.data['body']?.toString() ?? '');
      if (title.isEmpty && body.isEmpty) return;
      final channelId = switch (deepLink?.type) {
        'ipo_closing' => 'ipo_closing',
        'ipo_result' => 'ipo_result',
        _ => 'ipo_open',
      };
      unawaited(
        NotificationService.instance.showPushNotification(
          id: message.messageId?.hashCode ?? DateTime.now().millisecondsSinceEpoch,
          title: title,
          body: body,
          channelId: channelId,
          payload: deepLink?.toPayload(),
        ),
      );
    });

    _onOpenSub = FirebaseMessaging.onMessageOpenedApp.listen((message) {
      final link = PushDeepLink.fromData(message.data);
      if (link != null) _onDeepLink?.call(link);
    });

    final initial = await _messaging.getInitialMessage();
    if (initial != null) {
      final link = PushDeepLink.fromData(initial.data);
      if (link != null) _onDeepLink?.call(link);
    }
  }

  Future<void> setAlertsEnabled(bool enabled) async {
    if (enabled) {
      await _messaging.requestPermission(
        alert: true,
        badge: true,
        sound: true,
      );
      for (final topic in topics) {
        await _messaging.subscribeToTopic(topic);
      }
      debugPrint('FCM subscribed to alert topics');
    } else {
      for (final topic in topics) {
        await _messaging.unsubscribeFromTopic(topic);
      }
      debugPrint('FCM unsubscribed from alert topics');
    }
  }

  void dispose() {
    _onMessageSub?.cancel();
    _onOpenSub?.cancel();
  }
}

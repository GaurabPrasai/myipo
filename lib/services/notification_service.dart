import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import '../models/ipo.dart';

// NotificationService -> local push notifications for IPO open/close/result alerts.
//
// Android setup -> add to AndroidManifest.xml:
//   uses-permission: android.permission.POST_NOTIFICATIONS
//   uses-permission: android.permission.RECEIVE_BOOT_COMPLETED
//   Add ScheduledNotificationBootReceiver inside application block.
//
// iOS -> no extra setup; permission is requested at runtime via requestPermission().

class NotificationService {
  static NotificationService? _instance;
  static NotificationService get instance => _instance ??= NotificationService._();
  NotificationService._();

  final _plugin = FlutterLocalNotificationsPlugin();
  bool _initialized = false;
  void Function(String? payload)? _onNotificationTap;

  static const _ipoOpenChannel    = 'ipo_open';
  static const _ipoClosingChannel = 'ipo_closing';
  static const _resultChannel     = 'ipo_result';
  static const _accentColor       = Color(0xFF0F6B41);

  Future<void> initialize({
    void Function(String? payload)? onNotificationTap,
  }) async {
    if (onNotificationTap != null) {
      _onNotificationTap = onNotificationTap;
    }
    if (_initialized) return;
    const androidSettings = AndroidInitializationSettings('@drawable/ic_notification');
    const iosSettings = DarwinInitializationSettings(
      requestAlertPermission: false,
      requestBadgePermission: false,
      requestSoundPermission: false,
    );
    await _plugin.initialize(
      const InitializationSettings(android: androidSettings, iOS: iosSettings),
      onDidReceiveNotificationResponse: (response) {
        _onNotificationTap?.call(response.payload);
      },
    );
    _initialized = true;
  }

  Future<bool> requestPermission() async {
    if (!_initialized) await initialize();
    try {
      if (Platform.isIOS) {
        final ios = _plugin.resolvePlatformSpecificImplementation<
            IOSFlutterLocalNotificationsPlugin>();
        return await ios?.requestPermissions(alert: true, badge: true, sound: true) ?? false;
      } else if (Platform.isAndroid) {
        final android = _plugin.resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin>();
        return await android?.requestNotificationsPermission() ?? false;
      }
    } catch (_) {}
    return false;
  }

  Future<bool> areEnabled() async {
    try {
      if (Platform.isAndroid) {
        final android = _plugin.resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin>();
        return await android?.areNotificationsEnabled() ?? false;
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> notifyNewIpo(Ipo ipo) async {
    if (!_initialized) return;
    final daysLeft = ipo.closeDate.difference(DateTime.now()).inDays;
    final urgency  = daysLeft <= 1 ? 'Closes tomorrow!' : '$daysLeft days left';
    await _show(
      id: ipo.id.hashCode,
      title: '${ipo.type} Open — ${ipo.symbol}',
      body: '${ipo.companyName} · Rs. ${ipo.sharePrice.toStringAsFixed(0)} · $urgency',
      channelId: _ipoOpenChannel, channelName: 'IPO Open Alerts',
      channelDesc: 'Alerts when a new IPO opens',
      importance: Importance.high, priority: Priority.high,
    );
  }

  Future<void> notifyClosingSoon(Ipo ipo) async {
    if (!_initialized) return;
    await _show(
      id: 'closing_${ipo.id}'.hashCode,
      title: '${ipo.symbol} closes tomorrow',
      body: 'Last day to apply for ${ipo.companyName}',
      channelId: _ipoClosingChannel, channelName: 'IPO Closing Alerts',
      channelDesc: 'Reminder when an IPO is about to close',
      importance: Importance.high, priority: Priority.high,
    );
  }

  Future<void> notifyResultOut(Ipo ipo) async {
    if (!_initialized) return;
    await _show(
      id: 'result_${ipo.id}'.hashCode,
      title: 'Result out — ${ipo.symbol}',
      body: 'Check your allotment for ${ipo.companyName}',
      channelId: _resultChannel, channelName: 'IPO Result Alerts',
      channelDesc: 'Alerts when IPO results are published',
      importance: Importance.defaultImportance, priority: Priority.defaultPriority,
    );
  }

  Future<void> showPushNotification({
    required int id,
    required String title,
    required String body,
    required String channelId,
    String? payload,
  }) async {
    if (!_initialized) return;
    final (channelName, channelDesc, importance, priority) = switch (channelId) {
      _ipoClosingChannel => (
        'IPO Closing Alerts',
        'Reminder when an IPO is about to close',
        Importance.high,
        Priority.high,
      ),
      _resultChannel => (
        'IPO Result Alerts',
        'Alerts when IPO results are published',
        Importance.defaultImportance,
        Priority.defaultPriority,
      ),
      _ => (
        'IPO Open Alerts',
        'Alerts when a new IPO opens',
        Importance.high,
        Priority.high,
      ),
    };
    await _show(
      id: id,
      title: title,
      body: body,
      channelId: channelId,
      channelName: channelName,
      channelDesc: channelDesc,
      importance: importance,
      priority: priority,
      payload: payload,
    );
  }

  Future<void> _show({
    required int id, required String title, required String body,
    required String channelId, required String channelName, required String channelDesc,
    required Importance importance, required Priority priority,
    String? payload,
  }) async {
    await _plugin.show(id, title, body, NotificationDetails(
      android: AndroidNotificationDetails(
        channelId, channelName,
        channelDescription: channelDesc,
        importance: importance, priority: priority,
        color: _accentColor, icon: '@drawable/ic_notification',
      ),
      iOS: DarwinNotificationDetails(
        presentAlert: true,
        presentBadge: importance == Importance.high,
        presentSound: importance == Importance.high,
      ),
    ), payload: payload);
  }

  Future<void> cancelAll() => _plugin.cancelAll();
}
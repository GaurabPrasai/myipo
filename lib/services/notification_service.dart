import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import '../models/ipo.dart';

/// ─────────────────────────────────────────────────────────────────────────────
///  NotificationService — local push notifications for IPO alerts.
///
///  Android setup (AndroidManifest.xml inside <manifest>):
///    <uses-permission android:name="android.permission.RECEIVE_BOOT_COMPLETED"/>
///    <uses-permission android:name="android.permission.POST_NOTIFICATIONS"/>
///    Inside <application>:
///      <receiver android:exported="false"
///        android:name="com.dexterous.flutterlocalnotifications.ScheduledNotificationBootReceiver">
///        <intent-filter>
///          <action android:name="android.intent.action.BOOT_COMPLETED"/>
///        </intent-filter>
///      </receiver>
///
///  iOS: Permissions are requested at runtime — no Info.plist changes needed.
/// ─────────────────────────────────────────────────────────────────────────────

class NotificationService {
  static NotificationService? _instance;
  static NotificationService get instance =>
      _instance ??= NotificationService._();
  NotificationService._();

  final _plugin = FlutterLocalNotificationsPlugin();
  bool _initialized = false;

  static const _ipoOpenChannel    = 'ipo_open';
  static const _ipoClosingChannel = 'ipo_closing';
  static const _resultChannel     = 'ipo_result';
  static const _accentColor       = Color(0xFF2D5BE3);

  Future<void> initialize() async {
    if (_initialized) return;
    const androidSettings = AndroidInitializationSettings('@mipmap/ic_launcher');
    const iosSettings = DarwinInitializationSettings(
      requestAlertPermission: false,
      requestBadgePermission: false,
      requestSoundPermission: false,
    );
    await _plugin.initialize(
      const InitializationSettings(android: androidSettings, iOS: iosSettings),
    );
    _initialized = true;
  }

  /// Request permission — call once after user opts in.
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

  // ── Alerts ──────────────────────────────────────────────────────────────────

  Future<void> notifyNewIpo(Ipo ipo) async {
    if (!_initialized) return;
    final daysLeft = ipo.closeDate.difference(DateTime.now()).inDays;
    final urgency = daysLeft <= 1 ? '⚡ Closes tomorrow!' : '$daysLeft days left';
    await _show(
      id: ipo.id.hashCode,
      title: '${ipo.type} Open — ${ipo.symbol}',
      body: '${ipo.companyName} · Rs. ${ipo.sharePrice.toStringAsFixed(0)} · $urgency',
      channelId: _ipoOpenChannel,
      channelName: 'IPO Open Alerts',
      channelDesc: 'Alerts when a new IPO opens',
      importance: Importance.high,
      priority: Priority.high,
    );
  }

  Future<void> notifyClosingSoon(Ipo ipo) async {
    if (!_initialized) return;
    await _show(
      id: 'closing_${ipo.id}'.hashCode,
      title: '⏰ ${ipo.symbol} closes tomorrow',
      body: 'Last day to apply for ${ipo.companyName}',
      channelId: _ipoClosingChannel,
      channelName: 'IPO Closing Alerts',
      channelDesc: 'Reminder when an IPO is about to close',
      importance: Importance.high,
      priority: Priority.high,
    );
  }

  Future<void> notifyResultOut(Ipo ipo) async {
    if (!_initialized) return;
    await _show(
      id: 'result_${ipo.id}'.hashCode,
      title: '📊 Result out — ${ipo.symbol}',
      body: 'Check your allotment for ${ipo.companyName}',
      channelId: _resultChannel,
      channelName: 'IPO Result Alerts',
      channelDesc: 'Alerts when IPO results are published',
      importance: Importance.defaultImportance,
      priority: Priority.defaultPriority,
    );
  }

  Future<void> _show({
    required int id,
    required String title,
    required String body,
    required String channelId,
    required String channelName,
    required String channelDesc,
    required Importance importance,
    required Priority priority,
  }) async {
    await _plugin.show(
      id,
      title,
      body,
      NotificationDetails(
        android: AndroidNotificationDetails(
          channelId, channelName,
          channelDescription: channelDesc,
          importance: importance,
          priority: priority,
          color: _accentColor,
          icon: '@mipmap/ic_launcher',
        ),
        iOS: DarwinNotificationDetails(
          presentAlert: true,
          presentBadge: importance == Importance.high,
          presentSound: importance == Importance.high,
        ),
      ),
    );
  }

  Future<void> cancelAll() async => _plugin.cancelAll();
}

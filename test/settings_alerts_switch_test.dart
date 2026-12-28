import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myipo/screens/settings_screen.dart';
import 'package:myipo/services/storage_service.dart';
import 'package:myipo/theme/app_theme.dart';
import 'package:myipo/widgets/shared_widgets.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late StorageService storage;
  late Completer<void> save;
  late List<bool> calls;

  Future<void> pumpSettings(WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({'notif_enabled': true});
    FlutterSecureStorage.setMockInitialValues({});
    storage = await StorageService.createForTesting(
      prefs: await SharedPreferences.getInstance(),
      secure: const FlutterSecureStorage(),
    );
    save = Completer<void>();
    calls = [];
    final notifier = ThemeNotifier(storage.themeMode);
    addTearDown(notifier.dispose);
    await tester.pumpWidget(
      ChangeNotifierProvider<ThemeNotifier>.value(
        value: notifier,
        child: MaterialApp(
          theme: AppTheme.light,
          home: SettingsScreen(
            storage: storage,
            setAlertsEnabled: (enabled) {
              calls.add(enabled);
              return save.future;
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('IPO alerts'));
    await tester.pumpAndSettle();
  }

  testWidgets('shows progress and ignores more taps while alerts are saving', (
    tester,
  ) async {
    await pumpSettings(tester);

    await tester.tap(find.text('IPO alerts'));
    await tester.pump();
    expect(find.text('Turning off…'), findsOneWidget);
    expect(find.byType(AppSpinner), findsOneWidget);

    await tester.tap(find.text('IPO alerts'));
    await tester.pump();
    expect(calls, [false]);

    save.complete();
    await tester.pumpAndSettle();
    expect(storage.notificationsEnabled, isFalse);
    expect(find.byType(AppSpinner), findsNothing);
    expect(find.text('Openings, closings and results'), findsOneWidget);
  });

  testWidgets('goes back to the old value when saving fails', (tester) async {
    await pumpSettings(tester);

    await tester.tap(find.text('IPO alerts'));
    await tester.pump();
    save.completeError(Exception('offline'));
    await tester.pumpAndSettle();

    expect(storage.notificationsEnabled, isTrue);
    expect(find.byType(AppSpinner), findsNothing);
    expect(
      find.text('Could not update alert subscriptions right now'),
      findsOneWidget,
    );
  });
}

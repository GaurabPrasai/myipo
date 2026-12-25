import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myipo/screens/settings_screen.dart';
import 'package:myipo/services/storage_service.dart';
import 'package:myipo/theme/app_theme.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('Settings theme picker saves and applies the choice at 320dp', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    final storage = await StorageService.createForTesting(
      prefs: await SharedPreferences.getInstance(),
      secure: const FlutterSecureStorage(),
    );
    final notifier = ThemeNotifier(storage.themeMode);
    addTearDown(notifier.dispose);

    await tester.pumpWidget(
      ChangeNotifierProvider<ThemeNotifier>.value(
        value: notifier,
        child: Selector<ThemeNotifier, ThemeMode>(
          selector: (_, n) => n.mode,
          builder: (_, mode, _) => MaterialApp(
            theme: AppTheme.light,
            darkTheme: AppTheme.dark,
            themeMode: mode,
            home: SettingsScreen(storage: storage),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    Brightness brightness() =>
        Theme.of(tester.element(find.byType(SettingsScreen))).brightness;

    expect(find.text('Following your phone'), findsOneWidget);

    await tester.tap(find.text('Dark'));
    await tester.pumpAndSettle();
    expect(storage.themeMode, ThemeMode.dark);
    expect(find.text('Always dark'), findsOneWidget);
    expect(brightness(), Brightness.dark);

    await tester.tap(find.text('System'));
    await tester.pumpAndSettle();
    expect(storage.themeMode, ThemeMode.system);
    expect(find.text('Following your phone'), findsOneWidget);
    expect(brightness(), Brightness.light);
    expect(tester.takeException(), isNull);
  });
}

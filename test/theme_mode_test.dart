import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myipo/services/storage_service.dart';
import 'package:myipo/theme/app_theme.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<(StorageService, SharedPreferences)> _createTestStorage([
  Map<String, Object> initialPrefs = const {},
]) async {
  SharedPreferences.setMockInitialValues(initialPrefs);
  FlutterSecureStorage.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  final storage = await StorageService.createForTesting(
    prefs: prefs,
    secure: const FlutterSecureStorage(),
  );
  return (storage, prefs);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('StorageService.themeMode', () {
    test('defaults to ThemeMode.system when no preference is stored', () async {
      final (storage, _) = await _createTestStorage();
      expect(storage.themeMode, ThemeMode.system);
    });

    test('reads legacy dark_mode + dark_mode_preference_set prefs', () async {
      final (darkStorage, _) = await _createTestStorage({
        'dark_mode': true,
        'dark_mode_preference_set': true,
      });
      expect(darkStorage.themeMode, ThemeMode.dark);

      final (lightStorage, _) = await _createTestStorage({
        'dark_mode': false,
        'dark_mode_preference_set': true,
      });
      expect(lightStorage.themeMode, ThemeMode.light);
    });

    test('setThemeMode round-trips all modes and system removes keys', () async {
      final (storage, prefs) = await _createTestStorage();

      await storage.setThemeMode(ThemeMode.dark);
      expect(storage.themeMode, ThemeMode.dark);
      expect(prefs.getBool('dark_mode'), isTrue);
      expect(prefs.getBool('dark_mode_preference_set'), isTrue);

      await storage.setThemeMode(ThemeMode.light);
      expect(storage.themeMode, ThemeMode.light);
      expect(prefs.getBool('dark_mode'), isFalse);
      expect(prefs.getBool('dark_mode_preference_set'), isTrue);

      await storage.setThemeMode(ThemeMode.system);
      expect(storage.themeMode, ThemeMode.system);
      expect(prefs.containsKey('dark_mode'), isFalse);
      expect(prefs.containsKey('dark_mode_preference_set'), isFalse);
    });
  });

  group('ThemeNotifier', () {
    test('setMode notifies only when mode changes', () {
      final notifier = ThemeNotifier(ThemeMode.system);
      var notifications = 0;
      notifier.addListener(() => notifications++);
      addTearDown(notifier.dispose);

      notifier.setMode(ThemeMode.system);
      expect(notifications, 0);

      notifier.setMode(ThemeMode.dark);
      expect(notifier.mode, ThemeMode.dark);
      expect(notifications, 1);

      notifier.setMode(ThemeMode.dark);
      expect(notifications, 1);

      notifier.setMode(ThemeMode.light);
      expect(notifier.mode, ThemeMode.light);
      expect(notifications, 2);
    });
  });

  testWidgets(
    'MaterialApp theme brightness follows system in system mode and stays fixed in light/dark mode',
    (tester) async {
      tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);

      final notifier = ThemeNotifier(ThemeMode.system);
      addTearDown(notifier.dispose);

      await tester.pumpWidget(
        ChangeNotifierProvider<ThemeNotifier>.value(
          value: notifier,
          child: Selector<ThemeNotifier, ThemeMode>(
            selector: (_, n) => n.mode,
            builder: (context, themeMode, _) {
              return MaterialApp(
                theme: AppTheme.light,
                darkTheme: AppTheme.dark,
                themeMode: themeMode,
                home: const Scaffold(body: SizedBox.shrink()),
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      Brightness currentBrightness() =>
          Theme.of(tester.element(find.byType(Scaffold))).brightness;

      expect(currentBrightness(), Brightness.light);

      // System mode follows live platform brightness changes.
      tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
      await tester.pumpAndSettle();
      expect(currentBrightness(), Brightness.dark);

      tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
      await tester.pumpAndSettle();
      expect(currentBrightness(), Brightness.light);

      // Light mode ignores platform brightness changes.
      notifier.setMode(ThemeMode.light);
      await tester.pumpAndSettle();
      expect(currentBrightness(), Brightness.light);

      tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
      await tester.pumpAndSettle();
      expect(currentBrightness(), Brightness.light);

      // Dark mode ignores platform brightness changes.
      notifier.setMode(ThemeMode.dark);
      await tester.pumpAndSettle();
      expect(currentBrightness(), Brightness.dark);

      tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
      await tester.pumpAndSettle();
      expect(currentBrightness(), Brightness.dark);
    },
  );
}

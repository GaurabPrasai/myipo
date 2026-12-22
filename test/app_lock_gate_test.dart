import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myipo/main.dart';
import 'package:myipo/services/storage_service.dart';
import 'package:myipo/theme/app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _StatefulProbe extends StatefulWidget {
  const _StatefulProbe();

  @override
  State<_StatefulProbe> createState() => _StatefulProbeState();
}

class _StatefulProbeState extends State<_StatefulProbe> {
  int _counter = 0;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: ElevatedButton(
          onPressed: () => setState(() => _counter++),
          child: Text('count:$_counter'),
        ),
      ),
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'AppLockGate keeps child state alive across >30s background lock/unlock',
    (tester) async {
      SharedPreferences.setMockInitialValues({'biometric_enabled': true});
      FlutterSecureStorage.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final storage = await StorageService.createForTesting(
        prefs: prefs,
        secure: const FlutterSecureStorage(),
      );

      var now = DateTime(2026, 12, 22, 12, 0, 0);
      var authCalls = 0;

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: AppLockGate(
            storage: storage,
            gracePeriod: const Duration(seconds: 30),
            now: () => now,
            authenticate: () async {
              authCalls++;
              return true;
            },
            child: const _StatefulProbe(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(authCalls, 1);
      expect(find.text('count:0'), findsOneWidget);

      await tester.tap(find.text('count:0'));
      await tester.pump();
      expect(find.text('count:1'), findsOneWidget);

      // Pause and resume within grace period -> no lock, no re-auth.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      now = now.add(const Duration(seconds: 15));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(authCalls, 1);
      expect(find.text('count:1'), findsOneWidget);

      // Pause and resume past 30s grace period -> re-auth, state preserved.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      now = now.add(const Duration(seconds: 31));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();

      expect(authCalls, 2);
      expect(find.text('count:1'), findsOneWidget);
    },
  );
}

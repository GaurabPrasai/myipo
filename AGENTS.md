# AGENTS.md — `myipo`

Welcome, agent. Read this file first before modifying anything in this repository.

## Project Mission
`myipo` is a **clean-room, local-first Flutter app** for Nepal IPO/FPO/Right Share/Mutual Fund/Debenture/Auction investors. It aims to provide:
- **Secure multi-account MeroShare vault** (hardware-backed encryption, root biometric lock, zero credential uploads by default).
- **One-tap sequential bulk IPO application** with per-account status, pre-flight validation, pause/resume journal, and retries.
- **Two-tier allotment & result checking** (authenticated MeroShare report API first; inline automatic bulk BOID checking via headless CDSC WebView + on-device ONNX OCR as the default "Check a BOID" view, opening the manual CDSC portal only when automatic checking fails).
- **Portfolio & trade tracking** (allotted trades P&L, MeroShare portfolio sync, WACC/CGT calculators, EDIS reminders).
- **Cloudflare Worker + FCM push alerts** for open/upcoming issues, closing reminders, result publications, and NEPSE calendar events.

## Non-Negotiable Rules
1. **Clean-room only:** Never copy proprietary code, assets, branding, or text from competing apps. Implement behavior and public API contracts from scratch.
2. **Local-only credential custody:** Never upload MeroShare passwords, CRNs, or transaction PINs to any backend. Never bundle `.env` in Flutter assets, and never log secrets or JWTs.
3. **Encrypt secrets at rest:** Do not persist passwords, CRNs, or PINs in plaintext `SharedPreferences`. Use Android Keystore-backed `flutter_secure_storage` (and encrypted local storage for sensitive history/caches).
4. **CDSC/MeroShare integration:** Use the official CDSC public result portal session inside the restricted WebView, pace bulk checks, keep ONNX OCR captcha solving local/on-device, and do not make live credentialed API calls inside automated tests.
5. **Lean release hygiene:** Avoid unused native/ML packages, keep cleartext HTTP disabled, and build releases with `--obfuscate --split-debug-info`.

See [`.agents/rules/security-and-clean-room.md`](.agents/rules/security-and-clean-room.md) (always on) and [`.agents/rules/flutter-conventions.md`](.agents/rules/flutter-conventions.md) for full guardrails.

## Current Codebase Map
- `lib/main.dart` — App bootstrap, `ThemeNotifier`, root `AppLockGate` (`local_auth`), 5-tab `MainShell`.
- `lib/models/` — `account.dart`, `ipo.dart`, `portfolio.dart` (`AllotedTrade`).
- `lib/screens/` — `dashboard_screen.dart`, `bulk_apply_screen.dart`, `bulk_result_screen.dart`, `accounts_screen.dart`, `portfolio_screen.dart`, `settings_screen.dart`.
- `lib/services/` — `ipo_api_service.dart`, `storage_service.dart`, `notification_service.dart`, `backup_service.dart` (encrypted backup format), `file_transfer_service.dart` (Android file picker channel, native side in `FileTransfer.kt`).
- `lib/widgets/` — `account_form_sheet.dart`, `auto_result_check_panel.dart`, `backup_settings.dart`, `guest_result_panel.dart`, `manual_result_page.dart`, `shared_widgets.dart`.
- `lib/theme/app_theme.dart` — Light/dark design tokens & `BuildContext` theme extensions.
- `lib/capitals.dart` — Offline DP/Capital lookup fallback.
- `android/app/src/main/AndroidManifest.xml` — Permissions & activity config (`POST_NOTIFICATIONS`, `RECEIVE_BOOT_COMPLETED`, `allowBackup="false"`, and `network_security_config.xml` are all set).
- `android/app/build.gradle.kts` — Android build config (`applicationId = "com.gp.myipo"`; release builds fall back to debug signing until `android/key.properties` exists).
- `pubspec.yaml` — Dependencies; `assets:` bundles only `assets/models/` (OCR model), never `.env`.

## Standard Commands
```bash
flutter pub get
flutter analyze
flutter test
```
Release builds (once signing & `applicationId` are configured):
```bash
flutter build appbundle --release --obfuscate --split-debug-info=build/symbols
```

## Deep-Dive Documentation (`.agents/`)
- [`.agents/README.md`](.agents/README.md) — Guide to the `.agents/` folder and maintenance expectations.
- [`.agents/project/architecture.md`](.agents/project/architecture.md) — Current scaffold, known bugs, and target architecture (Vault, Queue, Two-Tier Results, Cloudflare Worker + FCM).
- [`.agents/project/roadmap.md`](.agents/project/roadmap.md) — Prioritized 4-sprint implementation checklist (Sprint 1 -> Sprint 4).
- [`.agents/project/meroshare-api.md`](.agents/project/meroshare-api.md) — Clean-room MeroShare & CDSC API reference (endpoints, payloads, expiry flags, WAF handling).
- [`.agents/rules/security-and-clean-room.md`](.agents/rules/security-and-clean-room.md) — Mandatory security, privacy, and clean-room rules.
- [`.agents/rules/flutter-conventions.md`](.agents/rules/flutter-conventions.md) — Dart, Flutter UI, dependency, Android config, and verification conventions.

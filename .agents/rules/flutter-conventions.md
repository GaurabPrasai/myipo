---
trigger: model_decision
description: Dart, Flutter UI, dependency hygiene, Android release hardening, and verification conventions when editing lib/, android/, or pubspec.yaml.
---

# Flutter & Android Conventions for `myipo`

## Architecture & State Management
- Preserve the existing lightweight layered structure under `lib/`: `models/`, `services/`, `screens/`, `widgets/`, `theme/`.
- Use `provider` + `Selector` for targeted rebuilds (matching `NepseIpoApp` in `lib/main.dart`) rather than triggering full-tree rebuilds.
- Keep API calls, encryption, and persistence inside `lib/services/`; keep widgets focused on rendering and user interaction.
- Use `AppTheme` tokens and `context.app*` theme extensions from `lib/theme/app_theme.dart` so light and dark modes stay consistent.
- Never call `Theme.of(context)` inside `initState()`. Use `didChangeDependencies()` or build-time reads.
- Format money/shares cleanly using `intl` and mask BOIDs in UI lists using `Account.maskedBoid` unless explicitly revealed after biometric re-auth.

## Dependency & Binary Hygiene
- Keep the app lean and avoid dead native weight. Before adding a package, confirm it is actively imported and needed; remove unused packages promptly (e.g., Sprint 1 targets removing unused `dio`, `dio_cookie_manager`, `cookie_jar`, and `google_mlkit_text_recognition`).
- Do not add unused Firebase modules (e.g., `cloud_firestore` if not used), ad SDKs, or heavyweight asset bundles.
- Avoid bundling `.env` or debug-only localhost URLs (e.g., `10.0.2.2`) in release builds.

## Android Configuration & Release Hardening
- Keep `android:allowBackup="false"` and disable cleartext HTTP via `res/xml/network_security_config.xml` (`cleartextTrafficPermitted="false"`). Consider optional SPKI pinning for `webbackend.cdsc.com.np`, `meroshare.cdsc.com.np`, and `iporesult.cdsc.com.np` with documented pin rotation/expiry dates.
- Declare `POST_NOTIFICATIONS` and `RECEIVE_BOOT_COMPLETED` when wiring FCM/scheduled notifications.
- Replace placeholder `com.example.myipo` `applicationId` and debug release signing before shipping.
- Always test release packaging with obfuscation enabled:
  `flutter build appbundle --release --obfuscate --split-debug-info=build/symbols`

## Workflow
- Use readable branch names with a type prefix, e.g. `feature/auto-captcha-ocr`, `fix/...`, `chore/...`.
- Gemini writes the code (through `agy-delegate`); Claude then reviews the diff and runs `flutter analyze` and `flutter test` itself.

## Code Quality & Verification
- After editing Dart code, run:
  1. `flutter analyze`
  2. `flutter test` (when tests exist; add unit tests for pure logic such as ROI calculations, date/expiry parsing, BOID/DEMAT validation, and mocked `IpoApiService` error/WAF handling).
- Make minimal, focused edits scoped to the requested sprint task and keep `.agents/project/roadmap.md` and `architecture.md` updated as work lands.

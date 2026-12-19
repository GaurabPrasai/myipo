# `myipo` Architecture — Current State & Target Design

This document captures what already exists in `myipo`, the concrete bugs/debt found during codebase inspection, and the target clean-room architecture synthesized from competitive analysis.

---

## 1. Current Implemented Foundation
- **Shell & Theming (`lib/main.dart`, `lib/theme/app_theme.dart`):**
  - 5-tab `MainShell` (`IndexedStack` + bottom nav): Overview (`DashboardScreen`), Apply (`BulkApplyScreen`), Results (`BulkResultScreen`), Accounts (`AccountsScreen`), Settings (`SettingsScreen`).
  - `ThemeNotifier` (`provider` + `Selector<ThemeNotifier, ThemeMode>`) with system-brightness fallback and light/dark palettes.
  - **Root `AppLockGate` (`local_auth`):** Gates app launch and resume (`WidgetsBindingObserver`) when biometric lock is enabled — a stronger baseline than competitors that only gate isolated actions.
- **Core Screens & Widgets:**
  - `AccountsScreen` (reorder/undo support) + `AccountFormSheet`.
  - `BulkApplyScreen`, `BulkResultScreen`, `DashboardScreen`, `PortfolioScreen`, `SettingsScreen`.
  - `shared_widgets.dart`, `capitals.dart` (offline DP/Capital list fallback).
- **Services & Models:**
  - `lib/models/account.dart`, `ipo.dart`, `portfolio.dart` (`AllotedTrade`).
  - `lib/services/ipo_api_service.dart`, `storage_service.dart`, `headless_scraper.dart`, `notification_service.dart`.

---

## 2. Known Bugs & Technical Debt (To Resolve in Sprint 1–4)

| Area | File | Issue | Target Fix |
|---|---|---|---|
| **Single-account auth & `.env` leak** | `lib/services/ipo_api_service.dart`, `pubspec.yaml` | `_setToken` ignores `Account? account`, hardcodes `'clientId': "146"`, and reads a single `USERNAME`/`PASSWORD` from `.env`, which is bundled in `pubspec.yaml` assets. | Add per-account `dpClientId`, `username`, `password`; remove `.env` from `pubspec.yaml` assets. |
| **Hardcoded 20-bank dropdown** | `lib/widgets/account_form_sheet.dart` | Forces manual selection from a static bank list instead of resolving dynamically. | Fetch DP list via `GET /meroShare/capital/` (with `capitals.dart` offline fallback) and resolve C-ASBA bank via `GET /meroShare/bank/` after login. |
| **Invalid 19-digit `demat` payload** | `lib/services/ipo_api_service.dart` | Constructs `'130${account.boid}'` while `AccountFormSheet` validates `boid` as 16 digits (`130...`), sending a 19-digit `demat`. | Fetch 16-digit `demat` and 8-digit `boid` from `GET /meroShare/ownDetail/` on verification/save and validate explicitly. |
| **Hardcoded `appliedKitta`** | `lib/services/ipo_api_service.dart` | Sends `'appliedKitta': '10'`, breaking FPOs, Right Shares, Mutual Funds, and Debentures requiring different units. | Make `appliedKitta` configurable per IPO and per account. |
| **Plaintext credential storage** | `lib/services/storage_service.dart` | Persists `nepse_accounts` (including `pin`) in plaintext `SharedPreferences`. | Move `password`, `crn`, `pin` to Android Keystore-backed `flutter_secure_storage` keyed by `account.id`. |
| **Open IPO tap target bug** | `lib/screens/dashboard_screen.dart` | Tapping an Open IPO card opens `PortfolioScreen` instead of `BulkApplyScreen`. | Navigate to `BulkApplyScreen` with that IPO pre-selected. |
| **ROI calculation bug** | `lib/screens/dashboard_screen.dart` | `_RevenueCard` divides realized profit (`sold` trades) by *unsold* invested cost instead of sold-trade cost basis. | Compute ROI against cost basis of sold trades only (guarding divide-by-zero). |
| **Broken retry affordance** | `lib/screens/bulk_apply_screen.dart` | Summary says *"tap failed accounts to retry"*, but tapping only toggles selection. | Wire a real "Retry Failed" action and per-account retry trigger. |
| **Mismatched result IDs** | `lib/screens/bulk_result_screen.dart` | Pulls IPO IDs from `iporesult.cdsc.com.np` and feeds them into MeroShare `active/search/` where `companyShareId` may not match. | Split into Two-Tier Result Checker (Tier 1 MeroShare report API; Tier 2 BOID-only `iporesult.cdsc.com.np`). |
| **Unused heavy dependencies** | `pubspec.yaml` | Includes unused `dio`, `dio_cookie_manager`, `cookie_jar`, and `google_mlkit_text_recognition`. | Remove unused dependencies to keep APK lean. |
| **Foreground-only alerts & manifest gaps** | `lib/screens/dashboard_screen.dart`, `android/app/src/main/AndroidManifest.xml` | Notifications only fire when user opens/refreshes dashboard; missing `POST_NOTIFICATIONS` and `RECEIVE_BOOT_COMPLETED`. | Wire Cloudflare Cron -> FCM HTTP v1 topic pushes + add manifest permissions. |
| **Placeholder Android release config** | `android/app/build.gradle.kts`, `AndroidManifest.xml` | Uses `applicationId = "com.example.myipo"`, debug release signing, no `allowBackup="false"`, no `network_security_config.xml`. | Configure final `applicationId`, release signing, `allowBackup="false"`, cleartext block, optional CDSC SPKI pins, and obfuscated builds. |

---

## 3. Target Architecture

```text
+-----------------------------------------------------------------------+
|                     myipo Flutter App (Local-First)                   |
|                                                                       |
|  AppLockGate (Biometric + grace timeout + secret-reveal re-auth)      |
|       |                                                               |
|  SecureVaultService (flutter_secure_storage + encrypted local store)  |
|       |                                                               |
|  +-------------------------+   +-----------------------------------+  |
|  | MeroShareClient         |   | Two-Tier ResultEngine             |  |
|  | - Per-acct RAM JWT (2.5m)|  | - Tier 1: MeroShare report/detail |  |
|  | - Expiry flag checks    |   |   (zero CAPTCHA, add to portfolio)|  |
|  | - WAF HTML detection    |   | - Tier 2: iporesult.cdsc.com.np   |  |
|  | - Sequential queue      |   |   (manual CAPTCHA batch modal)    |  |
|  |   (2.5-3.5s jitter)     |   +-----------------------------------+  |
|  | - Resumable journal     |                                          |
|  +-------------------------+   Portfolio & Calculators                |
|                                - AllotedTrade P&L + myPortfolio sync  |
|  Notifications & Widget        - WACC, CGT, C-ASBA balance, EDIS      |
|  - FCM topics + local alerts   - Encrypted local backup / CSV import  |
|  - home_widget (Open/Upcoming)                                        |
+-----------------------------------------------------------------------+
          | Direct HTTPS (creds stay on device)          | HTTPS JSON
          v                                              v
+----------------------------------+   +--------------------------------+
| CDSC / MeroShare                 |   | Cloudflare Edge Backend        |
| - webbackend.cdsc.com.np/api     |   | - Worker: /v1/issues,          |
| - iporesult.cdsc.com.np          |   |   /v1/calendar, /v1/market/ltp |
+----------------------------------+   | - KV / D1 normalized cache     |
                                       | - Cron -> FCM HTTP v1 pushes   |
                                       |   (ipo_open, ipo_closing,      |
                                       |    ipo_result)                 |
                                       +--------------------------------+
```

### Key Architectural Decisions (Clean-Room Synthesis)
- **Strict Local-First Vault:** MeroShare credentials never leave the device; optional backup uses a user-chosen passphrase (`PBKDF2`/`Argon2id` + `AES-256-GCM`) instead of an app-wide static key.
- **No Direct Client Scraping:** Mobile clients consume normalized JSON from our **Cloudflare Worker** (KV/D1 cached) rather than coupling directly to brittle third-party scrapers (`sharehubnepal.com`, `nepsesignal.com`, `nepseuncle.com`, or third-party PHP hosts).
- **Lean, Compliant Result Checking:** No 10–30 MB embedded LiteRT/ONNX CAPTCHA solvers. Saved accounts check directly via MeroShare's authenticated API; BOID-only checks use a fast, user-assisted manual CAPTCHA sheet.
- **Root Biometric Lock Without Destructive Auto-Wipe:** Keep `AppLockGate` at the root `Activity`/widget tree with a background grace timeout (e.g., 30s) and per-action re-auth for secret reveal/export. Never silently wipe all user data after failed attempts.
- **Focus & Scope:** Prioritize IPO/FPO/Right/MF/Auction/ASBA/Allotment/Portfolio excellence; skip unrelated bloat (gold/fuel/forex trackers, paper-trading games, ad SDKs, manual QR billing).

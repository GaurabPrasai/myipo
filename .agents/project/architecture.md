# `myipo` Architecture — Current State & Target Design

This document captures what already exists in `myipo`, the concrete bugs/debt found during codebase inspection, and the target clean-room architecture synthesized from competitive analysis.

---

## 1. Current Implemented Foundation
- **Shell & Theming (`lib/main.dart`, `lib/theme/app_theme.dart`):**
  - 5-tab `MainShell` (`IndexedStack` + bottom nav): Home (`DashboardScreen`), Apply (`BulkApplyScreen`), Results (`BulkResultScreen`), Portfolio (`PortfolioScreen`), Accounts (`AccountsScreen`). Calendar and Settings open from the shared `AppHeader`.
  - `ThemeNotifier` (`provider` + `Selector<ThemeNotifier, ThemeMode>`) with system-brightness fallback and light/dark palettes.
  - **Root `AppLockGate` (`local_auth`):** Gates app launch and resume (`WidgetsBindingObserver`) when biometric lock is enabled — a stronger baseline than competitors that only gate isolated actions.
- **Core Screens & Widgets:**
  - `AccountsScreen` (reorder/undo support) + `AccountFormSheet`.
  - `BulkApplyScreen`, `BulkResultScreen`, `DashboardScreen`, `PortfolioScreen`, `SettingsScreen`.
  - `shared_widgets.dart`, `capitals.dart` (offline DP/Capital list fallback).
- **Services & Models:**
  - `lib/models/account.dart`, `account_verification.dart`, `capital.dart`, `guest_boid.dart`, `ipo.dart`, `portfolio.dart` (`AllotedTrade`).
  - `lib/services/ipo_api_service.dart` (per-account auth, injectable `http.Client`/clock, RAM JWT cache with 2.5 min TTL, expiry flag persistence + early `applyIpo` blocker, WAF detection, 6-month/`size: 50` `active/search/` lookback, cached `applicantFormId` reuse, DP/capital fetch, linked-bank resolution), `iporesult_service.dart` (unit-tested public CDSC parser utilities), `storage_service.dart` (`ChangeNotifier` syncing all 5 tabs, `SharedPreferences` metadata + Android Keystore `flutter_secure_storage` for `password`/`crn`/`pin` and encrypted `GuestBoid`s, loud `SecureStorageException` on write failures, encrypted apply journal, all-or-nothing `restoreBackup` merge), `backup_service.dart` (`Argon2id` + `AES-256-GCM` backup file; new sensitive data must be added to `BackupData` to be backed up), `file_transfer_service.dart`, `apply_queue.dart`, `notification_service.dart`.
  - `lib/utils/portfolio_math.dart` (realized ROI over sold-trade cost basis).
  - `lib/utils/share_tax.dart` (broker/SEBON/DP charges, WACC, CGT rates **by sale date**; add a new date branch when rates change), `lib/services/holdings_sync.dart`, `lib/models/holding.dart`, `lib/widgets/holdings_panel.dart`, `lib/screens/share_calculator_screen.dart`.
- **Sprint 1 security/UI fixes landed:** per-account credentials, `.env` removed from assets, encrypted secret storage with migration, verified 16-digit DEMAT / 8-digit BOID via `/meroShare/ownDetail/`, searchable DP picker backed by `/meroShare/capital/`, Dashboard → Apply IPO preselection, corrected ROI math, working Retry Failed actions, and removal of unused heavy dependencies (`dio`, `dio_cookie_manager`, `cookie_jar`, `google_mlkit_text_recognition`, `flutter_inappwebview`, `flutter_dotenv`).
- **Sprint 2 bulk apply & two-tier results landed:** configurable per-IPO/per-account `appliedKitta`, sequential `2.5s–3.5s` jittered `ApplyQueue` with pause/cancel/resume encrypted `ApplyJournal`, pre-flight `customerType` eligibility checks, Tier 1 MeroShare `active/search/` → `report/detail/{formId}` (with cached `applicantFormId`, light pacing, skipped redundant searches for non-applied accounts, and 1-tap *Add allotted to Portfolio*), Tier 2 BOID-only `iporesult.cdsc.com.np` guest result portal, removed redundant `headless_scraper.dart`, fixed `decodeCaptchaImage` recursion, reactive `StorageService` cross-tab sync, consistent `AppLockGate` (`Stack`/`Offstage` state preservation + 30s grace timeout + secret-reveal & Clear-All re-auth), and mocked Sprint 2 unit/widget tests.
- **Phase B Android release hardening landed:** final `applicationId`/`namespace` `com.gp.myipo`, unified `myipo` label, `android:allowBackup="false"`, `POST_NOTIFICATIONS` + `RECEIVE_BOOT_COMPLETED`, `network_security_config.xml` (`cleartextTrafficPermitted="false"`), R8 minification & resource shrinking with plugin keep rules (`proguard-rules.pro`), `android/key.properties.example` + conditional signing config (debug fallback with warning until upload keystore exists), and gitignored `build/symbols/` + keystore files.
- **Sprint 3 Cloudflare Worker & real FCM integration landed:** zero-credential TypeScript Worker deployed at `https://myipo-api.gauravprasaigp.workers.dev` (KV `f46d5c4fd5d8459f89cbc63934ade8d8`) serving live ShareHub Nepal `public-offering` + `holiday` feeds merged with CDSC results (`100` issues, `47` calendar events), Cron diffing + Web Crypto RS256 FCM HTTP v1 topic sender + Vitest suite (`10/10`); Flutter `FeedService` (defaulting to live Worker URL with offline cache & authoritative MeroShare merge), `CalendarScreen`, Dashboard Upcoming section, `Ipo.datesConfirmed` TBA handling, and real `firebase_core` / `firebase_messaging` `PushService` topic subscriptions + deep-link routing.
- **Post-Sprint-3 branding, perf, USB QA & CDSC WebView fix landed:** original `myIpo` vector adaptive/monochrome icons + light/dark splash (`branding/` masters outside `assets:`), lazy-mounted `MainShell` tabs, cached `ThemeData`, hoisted formatters, instant offline-seeded DP picker, crisp `#7B95FA` dark-mode accent, tightened ProGuard rules, and **Tier 2 BOID Guest** ("Check a BOID") upgraded to default to inline automatic bulk checking (`AutoResultCheckPanel` inside `GuestResultPanel`, using headless CDSC WebView + on-device ONNX OCR over encrypted local Saved BOIDs) and open the visible `CdscResultWebView` manual portal (`ManualResultPage` with 1-tap masked BOID copy chips) only when automatic checking fails and the user chooses manual fallback, alongside expanded 6-month Tier 1 MeroShare lookback (removing the wasted WAF-blocked Dashboard `iporesult.cdsc.com.np` HTTP fetch). Measured on `4a451da9`: **`18.66 MB`** (`18.7MB` CLI) `arm64-v8a` release APK (`+0.23 MB` with `webview_flutter`, down 63% from `51.04 MB` universal APK), **`1553ms`** cold start, **`4.69%`** janky frames, live CDSC portal renders cleanly with CAPTCHA and zero WAF blocking, zero crashes/R8/TLS errors.

---

## 2. Known Bugs & Technical Debt (To Resolve in Sprint 4 / Pre-Publish)

| Area | File | Issue | Target Fix |
|---|---|---|---|
| **Pre-publish upload keystore** | `android/key.properties` | Upload keystore (`key.properties` + `upload-keystore.jks`) not yet generated locally (release builds currently use debug key fallback with warning). | Generate upload keystore offline from `android/key.properties.example` and rebuild AAB before Google Play upload. |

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
|  | - Sequential queue      |   |   (headless WebView + ONNX OCR)   |  |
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
- **Two-Tier Result Checking:** Saved accounts check directly via MeroShare's authenticated API; the "Check a BOID" view defaults to inline automatic bulk checking via a restricted headless CDSC WebView plus on-device ONNX OCR (`flutter_onnxruntime`), opening the visible manual portal (`ManualResultPage`) only when automatic checking fails and the user chooses manual fallback.
- **Root Biometric Lock Without Destructive Auto-Wipe:** Keep `AppLockGate` at the root `Activity`/widget tree with a background grace timeout (e.g., 30s) and per-action re-auth for secret reveal/export. Never silently wipe all user data after failed attempts.
- **Focus & Scope:** Prioritize IPO/FPO/Right/MF/Auction/ASBA/Allotment/Portfolio excellence; skip unrelated bloat (gold/fuel/forex trackers, paper-trading games, ad SDKs, manual QR billing).

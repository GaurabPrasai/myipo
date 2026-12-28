# `myipo` Implementation Roadmap

Work through sprints in order unless explicitly redirected. Mark items `[x]` and update `architecture.md` as each lands.

---

## Sprint 1 — Critical Bug Fixes & Security Hardening (Do First)
*Goal: Make multi-account usage actually work safely and eliminate plaintext secrets / known UI bugs.*

- [x] **Multi-account auth & remove `.env` asset leak**
  - Update `lib/models/account.dart` and `lib/widgets/account_form_sheet.dart` to store per-account `dpClientId`, `username`, and `password`.
  - Replace hardcoded 20-bank dropdown with searchable DP picker backed by `GET /meroShare/capital/` (falling back to `lib/capitals.dart` offline) and resolve linked C-ASBA bank dynamically via `GET /meroShare/bank/` after login.
  - Refactor `lib/services/ipo_api_service.dart` `_setToken()` to authenticate using the passed `Account` instead of hardcoded `'clientId': "146"` and `.env` `USERNAME`/`PASSWORD`.
  - Remove `.env` from `pubspec.yaml` `assets:`.
- [x] **Fix 19-digit `demat` payload bug**
  - Fetch valid 16-digit `demat` and 8-digit `boid` from `GET /meroShare/ownDetail/` during account verification/save and validate both formats explicitly instead of building `'130${account.boid}'`.
- [x] **Encrypt credentials at rest**
  - Add `flutter_secure_storage` (Android Keystore AES-GCM) for `password`, `crn`, and `pin` keyed by `account.id`.
  - Keep only non-secret display metadata (label, DP name, masked BOID, active flag) in `SharedPreferences` / encrypted local DB.
  - Provide clean migration for any existing plaintext `nepse_accounts` entries.
- [x] **Fix existing UI & calculation bugs**
  - `lib/screens/dashboard_screen.dart`: tapping an Open IPO card navigates to `BulkApplyScreen` with that IPO pre-selected (currently opens `PortfolioScreen`).
  - `lib/screens/dashboard_screen.dart`: fix `_RevenueCard` ROI to divide realized profit by *sold-trade* cost basis instead of unsold invested cost (handle divide-by-zero).
  - `lib/screens/bulk_apply_screen.dart`: wire a real "Retry Failed" button / per-account retry action matching the summary hint.
- [x] **Trim unused heavy dependencies**
  - Audit and remove unused `dio`, `dio_cookie_manager`, `cookie_jar`, and `google_mlkit_text_recognition` from `pubspec.yaml`.
- [x] **Verification:** `flutter pub get`, `flutter analyze`, unit tests for `Account` serialization, BOID/DEMAT validation, and ROI math.

---

## Sprint 2 — Production-Grade Bulk Apply & Two-Tier Result Checker
*Goal: Reliable, resumable bulk operations and accurate allotment checking without ML bloat.*

- [x] **Per-account token cache, expiry flags & WAF handling (`IpoApiService`)**
  - Cache JWTs **in RAM only** keyed by `"{dpClientId}|{username}"` with a `2.5 min` (`150,000 ms`) TTL.
  - Parse `passwordExpired`, `accountExpired`, and `dematExpired` from `/meroShare/auth/` and surface clear status badges in `AccountsScreen` and `BulkApplyScreen`.
  - Detect CDSC WAF HTML responses (`<html`, `tspd`, `request rejected`, `go.cdsc`) cleanly, pause/retry once, and show actionable error text instead of JSON parse exceptions.
- [x] **Resilient sequential bulk apply queue (`BulkApplyScreen`)**
  - Make `appliedKitta` configurable per IPO and per account (replacing hardcoded `'10'`) so FPOs, Right Shares, Mutual Funds, and Debentures work.
  - Run sequential 1-by-1 submissions with a `2.5s–3.5s` jittered delay between accounts.
  - Add pause/cancel/resume controls backed by a persisted encrypted local apply journal.
  - Run pre-flight `customerType/{companyShareId}/{demat}` eligibility checks to flag already-applied/ineligible accounts before submitting.
- [x] **Two-tier result checker (`BulkResultScreen`)**
  - Stop mixing `iporesult.cdsc.com.np` IDs into MeroShare `active/search/`.
  - **Tier 1 (Saved MeroShare Accounts — No CAPTCHA):** Fetch applied/published issues via `applicantForm/active/search/` -> `report/detail/{formId}` per account, and add a 1-tap **"Add Allotted to Portfolio"** action creating `AllotedTrade` entries.
  - **Tier 2 (BOID-Only Guest Check):** Embeds CDSC's official public `iporesult.cdsc.com.np` portal inside Android's System WebView (`webview_flutter`, restricted strictly to `https://iporesult.cdsc.com.np/`) so F5 WAF session JS/cookies work naturally. Saved Guest BOIDs are stored encrypted (masked in UI) and can be bulk-checked via a restricted headless WebView + on-device ONNX OCR CAPTCHA auto-fill (`flutter_onnxruntime`, `assets/models/captcha_ocr.onnx`), with manual entry retained as fallback.
  - Tier 1 lookback expanded to 6 months (`size: 50`) and redundant WAF-blocked Dashboard `iporesult` HTTP fetch removed.
- [x] **Verification:** Mocked unit tests for auth TTL cache, expiry flags, WAF detection, sequential queue/resume, and Tier 1 result parsing (`ALLOTED` spelling).

---

## Sprint 3 — Cloudflare Worker Backend & Real Push Notifications
*Goal: Deliver reliable background alerts and decouple the app from brittle third-party scrapers.*

- [x] **Cloudflare Worker normalized feed API (KV cached)**
  - `GET /v1/issues` — live ShareHub Nepal `public-offering` feed merged with CDSC `fileUploaded` (`100` items: `open`, `upcoming`, `result_out`, `closed`) with last-good-KV fallback and cold-start lazy sync (`worker/src/normalize.ts`, `index.ts`).
  - `GET /v1/calendar` — live ShareHub Nepal holidays merged with derived IPO open/close/book-close milestones (`47` events).
  - `GET /v1/market/ltp` — cached scrip LTP map for future portfolio P&L.
- [x] **Cloudflare Cron -> FCM HTTP v1 push pipeline**
  - Cron detects state transitions (`upcoming -> open`, `closes_in_24h`, `result_published`, each sent once per issue via the `alert_ledger:v1` KV record; last good copies of each source cover outages) with cold-start guard and dispatches real RS256 OAuth2 FCM HTTP v1 topic messages (`ipo_open`, `ipo_closing`, `ipo_result`) with deep-link `{ type, issueId, symbol }`.
  - Deployed to `https://myipo-api.gauravprasaigp.workers.dev` (KV `f46d5c4fd5d8459f89cbc63934ade8d8`).
- [x] **Flutter FCM & Feed integration**
  - Integrated `firebase_core`, `firebase_messaging`, `com.google.gms.google-services`, `PushService`, `FeedService` (defaulting to live Worker URL), Dashboard Upcoming section, and `CalendarScreen`.
  - Original clean-room `myIpo` branding: royal blue `#3D5FE8` + emerald `#4CC38A` geometric rising-M logo, vector adaptive & Android 13 monochrome icons, light/dark splash screens, unified `myIpo` label, and `1024`/`512` masters under `branding/`.
  - Perf & size polish: lazy-mounted `MainShell` tabs, cached `ThemeData`, hoisted `DateFormat`/`NumberFormat`, instant offline-seeded DP picker, and tightened ProGuard rules → **`18.47 MB`** `arm64-v8a` release APK (down 64% from `51.04 MB` universal APK), **`1535ms` cold start** (down from `2105ms`), **`4.69%` janky frames**. *Size since then:* the `arm64-v8a` release APK grew to `53.6 MB` (Dec 2026), nearly all of it the CAPTCHA reader: ONNX Runtime is `27.3 MB` and the OCR model `6.5 MB` inside the APK. Keeping only `en`/`ne`/`hi` library translations (`localeFilters`) brought it to **`53.3 MB`**. The OCR model stays as is by the owner's decision.
  - Verified via USB `adb` on `4a451da9` (Firebase init OK, zero crashes/R8/TLS errors, visual QA fixes landed for undated TBA issues, dark-mode accent contrast `#7B95FA`, upcoming-first Calendar, and adaptive icon padding).

---

## Sprint 4 — High-Value Differentiators & Release Polish (v1 -> v2)
*Goal: Ship standout features cleanly and harden the app for Play Store / production release.*

- [ ] **Account health & EDIS**
  - MeroShare / Demat / Password expiry countdowns + in-app `POST /meroShare/changePassword/` (enforcing MeroShare rules).
  - **EDIS Center** (`GET /EDIS/statusName/`, `POST /EDIS/transfer/active/`, `/report/search/`) with local settlement deadline reminders.
- [x] **Portfolio sync & calculators**
  - Portfolio → MeroShare tab syncs holdings (`myPortfolio/`) and average costs (`myPurchase/waccReport/`) per account, stored encrypted on the device. Shares without a MeroShare cost accept a typed-in one.
  - Once two or more accounts have shares, a row of names (Everyone, then each account) filters both Portfolio tabs.
  - `ShareCalculatorScreen` works out WACC, selling charges, CGT by sale date and break-even price.
  - MeroShare already returns last traded prices, so `/v1/market/ltp` stays unused.
- [ ] **C-ASBA balance & encrypted backup**
  - Optional per-account C-ASBA bank balance tracker for pre-apply sufficiency warnings.
  - **Done:** passphrase-encrypted backup/restore of accounts, saved BOIDs, trades and synced holdings with typed-in costs (`Argon2id` + `AES-256-GCM` JSON file) and CSV family BOID import/export, in Settings.
- [ ] **Home-screen widget (`home_widget`)**
  - Compact `Open Now & Upcoming IPOs` Android widget powered by cached `/v1/issues` (zero credentials needed).
- [x] **Android release hardening**
  - Replaced `com.example.myipo` with `com.gp.myipo` in `android/app/build.gradle.kts` and `MainActivity.kt`; added `android/key.properties.example` + conditional `key.properties` release signing (debug-key fallback with Gradle warning until upload keystore is created).
  - Set `android:allowBackup="false"`, added `POST_NOTIFICATIONS` & `RECEIVE_BOOT_COMPLETED`, and added `res/xml/network_security_config.xml` (`cleartextTrafficPermitted="false"`, debug-only user CA override, documented optional CDSC pin note).
  - Enabled R8 minification & resource shrinking with plugin keep rules in `android/app/proguard-rules.pro`.
  - Hardened `AppLockGate` with a 30s background grace timeout and re-auth before revealing passwords/PINs (Phase A).
  - Verified obfuscated release APK & AAB builds with `--obfuscate --split-debug-info=build/symbols` (gitignored).
  - *Pre-publish TODO:* Generate real upload keystore (`android/key.properties` + `upload-keystore.jks`) before Play Store upload.
- [x] **Green redesign**
  - Every screen restyled to the green design, with the new tab order.
- [x] **Automatic result checking by default**
  - "Check a BOID" runs the on-device bulk check automatically; the CDSC web page opens only for a manual check after automatic checking fails.
- [x] **Logo in the green theme**
  - Kept the rising-M logo and moved it from royal blue to hero green `#153F35` with a white and lime `#D4F46E` mark, across the launcher, notification, splash, app header, iOS, macOS, web and Windows icons. Vector master: `branding/myipo_icon.svg`.
- [ ] **Future v2 candidates (keep out of MVP)**
  - Watchlist + custom price alerts (Worker Cron -> FCM), lightweight OHLCV charts (TradingView Lightweight Charts), dividend history & promoter lock-in tracker, optional Google Play Billing strictly for server-costly features.

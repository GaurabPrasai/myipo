---
trigger: always_on
description: Mandatory clean-room, credential-security, privacy, and CDSC/MeroShare compliance rules for myipo.
---

# Security, Privacy & Clean-Room Guardrails

Apply these rules to every change in `myipo`.

## 1. Clean-Room Implementation
- Never copy proprietary source code, obfuscated algorithms, UI copy, icons, images, QR assets, or branding from competing Nepal IPO apps.
- Learn strictly from documented public API contracts, high-level user workflows, and architectural lessons captured in `.agents/project/`.

## 2. Zero Server Custody of MeroShare Credentials
- MeroShare `password`, `crn`, `pin`, and auth JWTs **must stay on the device** by default. Do not send them to Cloudflare Workers, analytics, crash reporters, or any third-party backend.
- If optional backup/restore is built later (Sprint 4), encrypt locally with a **user-chosen passphrase** (`PBKDF2`/`Argon2id` + `AES-256-GCM`) — never use an app-wide static or APK-certificate-derived key, and never fall back to plaintext storage when a user is signed out.
- Be accurate in UI privacy copy: only claim "never leaves your device" if no code path transmits credentials off-device.

## 3. Secrets & Local Storage Hygiene
- Store sensitive per-account secrets (`password`, `crn`, `pin`) in Android Keystore-backed `flutter_secure_storage`, not plaintext `SharedPreferences`.
- Keep MeroShare auth JWTs **in RAM only** with a short TTL (`2.5 min`).
- Never bundle `.env` in `pubspec.yaml` `assets:`. Keep `.env` gitignored and avoid committing real credentials, tokens, BOIDs, CRNs, or PINs.
- Never print or log passwords, CRNs, PINs, full 16-digit BOIDs, or `Authorization` headers in `print()`, `debugPrint()`, or crash telemetry.
- Require `AppLockGate` (`local_auth`) at the root app lifecycle (launch/resume) with a configurable grace timeout, plus re-authentication before revealing/copying secrets or exporting backups. Do **not** implement destructive silent auto-wipe on failed unlock attempts.

## 4. CDSC / MeroShare Integration
- BOID-only `iporesult.cdsc.com.np` bulk checks may use the headless restricted WebView session with on-device ONNX OCR to read and submit each CAPTCHA automatically. Keep the OCR model and inference local to the device.
- For saved MeroShare accounts, prefer the authenticated MeroShare `applicantForm/active/search/` -> `report/detail/{formId}` API (no CAPTCHA required).
- Never execute live credentialed requests against `webbackend.cdsc.com.np` or `iporesult.cdsc.com.np` inside automated tests or scripts — use mocked HTTP/bridge responses and fake OCR engines.
- Keep `User-Agent` and request headers honest and pace sequential bulk requests (`2.5s–3.5s` jittered delay for apply; paced delay between guest BOID checks) to avoid hammering CDSC servers.

## 5. Payments & Permissions
- Do not implement out-of-band manual QR payment verification for digital in-app subscriptions; if monetization is added later, use Google Play Billing.
- Request only minimal Android permissions needed by active features (avoid `REQUEST_IGNORE_BATTERY_OPTIMIZATIONS`, legacy storage permissions, or ad/tracking IDs without ads).

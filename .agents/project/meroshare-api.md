# Clean-Room MeroShare & CDSC API Reference

Reference notes on observed public API contracts for `myipo` implementation. Do **not** test against live endpoints with real credentials inside automated tests or scripts — use mocks.

---

## 1. MeroShare Backend (`https://webbackend.cdsc.com.np/api`)

### Common Headers & Pacing
- `Content-Type: application/json`, `Accept: application/json`, `Authorization: <jwt>` (for authenticated endpoints).
- Use honest, clean headers (no hardcoded fake device UA spoofing required unless verified necessary).
- **WAF Detection:** CDSC occasionally returns HTML block pages instead of JSON. Before `jsonDecode`, check lowercased body for markers: `<html`, `tspd`, `go.cdsc`, `this request was blocked`, `request rejected`, `incident id`. Surface a typed `WafChallengeException` and allow a single pause/retry rather than throwing a format error.
- **Sequential Bulk Pacing:** Apply **one account at a time** with a `2.5s–3.5s` jittered delay between accounts. Persist progress locally so interrupted runs can resume.

### Observed Endpoints

| Method & Path | Purpose | Key Request / Response Notes |
|---|---|---|
| `POST /meroShare/auth/` | Authenticate account | Req: `{clientId (int DP ID), username, password}`. Res: `Authorization` HTTP header holds JWT; JSON contains `passwordExpired`, `accountExpired`, `dematExpired` booleans. Cache JWT **in RAM only** keyed by `"{dpClientId}|{username}"` with `2.5 min` (`150,000 ms`) TTL. |
| `GET /meroShare/capital/` | Fetch DP (Capital) list | Returns array of `{id, code, name}`. Cache locally with `lib/capitals.dart` as offline fallback. |
| `GET /meroShare/ownDetail/` | Fetch account profile & DEMAT | Returns canonical 16-digit `demat` (starts with `130...`) and profile/expiry details. Derive 8-digit `boid` accurately instead of prepending `'130'` to a 16-digit string. |
| `GET /meroShare/bank/` | Fetch linked C-ASBA banks | Returns list of linked banks (`id` -> `bankId`, `name`). |
| `GET /meroShare/bank/{bankId}` | Fetch branch & account info | Returns branch entries containing `id` (`customerId`), `accountNumber`, `accountBranchId`, `accountTypeId`. |
| `POST /meroShare/companyShare/applicableIssue/` | List open issues | Filter uses `searchRoleViewConstants: "VIEW_APPLICABLE_SHARE"`. Returns `object[]` with `companyShareId`, `companyName`, `scrip`, `shareTypeName`, `shareGroupName`, `subGroup`, `issueOpenDate`, `issueCloseDate`, `minPrice`, `minUnit`. |
| `GET /meroShare/applicantForm/customerType/{companyShareId}/{demat}` | Pre-flight eligibility check | Response `message` indicates whether the account can apply (or already applied / ineligible). Always run before `share/apply`. |
| `POST /meroShare/applicantForm/share/apply` | Submit share application | Req: `{demat, boid, accountNumber, customerId, accountBranchId, accountTypeId, appliedKitta (string!), crnNumber, transactionPIN, companyShareId, bankId}`. |
| `POST /meroShare/applicantForm/share/reapply/{applicantFormId}` | Re-apply rejected/edited form | Optional support for editing/reapplying if needed. |
| `POST /meroShare/applicantForm/active/search/` | List applied issues / status | Filter uses `searchRoleViewConstants: "VIEW_APPLICANT_FORM_COMPLETE"` + `appliedDate` `BETWEEN 'YYYY-MM-DD' AND 'YYYY-MM-DD'` (default last 2 months, paginate cleanly). Returns `applicantFormId`, `companyShareId`, `statusName`, `statusDescription`, `appliedKitta`. |
| `GET /meroShare/applicantForm/report/detail/{applicantFormId}` | Detailed allotment result | **Note exact CDSC spelling:** allotted status is `'ALLOTED'` (single `T`). Read `receivedKitta` when allotted. |
| `POST /meroShare/changePassword/` | Rotate MeroShare password | Req: `{oldPassword, newPassword, confirmPassword}`. Enforce MeroShare rules client-side (4–15 chars, >=3 lowercase letters, differs from current). |
| `POST /meroShareView/myPortfolio/` | Fetch holdings | Req: `{sortBy: "script", demat: [demat], clientCode (5-digit DP code, DEMAT digits 4-8), page, size, sortAsc}`. Res: `meroShareMyPortfolio[]` with `script`, `scriptDesc`, `currentBalance`, `lastTransactionPrice` (numbers may arrive as strings), plus `totalItems`. |
| `POST /meroShareView/myTransaction/` | Transaction history | Optional Sprint 4 sync. |
| `POST /myPurchase/waccReport/` | Confirmed average costs | Req: `{demat}`. Res: `waccReportResponse[]` with `scrip`, `averageBuyRate`, `totalQuantity`. **Not yet confirmed against a live account**; the app treats any other shape as "no costs" and keeps the holdings. |
| `POST /myPurchase/search/wacc/`, `/upload/` | Calculate and submit WACC | Unused. `/upload/` changes the user's MeroShare record; the app only reads. |
| `GET /EDIS/statusName/`, `POST /EDIS/transfer/active/`, `/report/search/`, `/nodel/` | EDIS settlement tracking | Sprint 4 EDIS Center & settlement reminders. |

---

## 2. CDSC Public IPO Result Portal (`https://iporesult.cdsc.com.np`)

Use for Tier 2 (BOID-only guest checks). The app loads the portal in a restricted headless WebView, reads the CAPTCHA image with on-device ONNX OCR, and submits it per saved BOID; the visible embedded portal remains available for manual fallback. Never mix `iporesult.cdsc.com.np` company IDs into MeroShare `active/search/` queries — their IDs do not always correspond.

| Method & Path | Purpose | Key Notes |
|---|---|---|
| `GET /result/companyShares/fileUploaded` | Published IPO list + initial CAPTCHA | Returns `body.companyShareList` (`id`, `name`, `scrip`) and initial `captchaData` / `captchaIdentifier`. |
| `POST /result/captcha/reload` | Refresh CAPTCHA image | Returns fresh `captcha` / `captchaData` and `captchaIdentifier`. |
| `POST /result/result/check` | Check allotment for 1 BOID | Req: `{companyShareId, boid, userCaptcha, captchaIdentifier}`. Parse allotment status and `allottedKitta` / `allotedKitta`. |

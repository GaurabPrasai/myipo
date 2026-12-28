# `myipo` Cloudflare Worker API & Push Pipeline

Lightweight, **zero-credential** edge backend for `myipo`:
- Serves normalized `GET /v1/issues`, `GET /v1/calendar`, and `GET /v1/market/ltp` from Cloudflare KV.
- Runs a Cron Trigger every 15 minutes (`*/15 * * * *`) to refresh KV, detect issue transitions (`upcoming -> open`, `closes_in_24h`, `result_published`), and send **real FCM HTTP v1** topic notifications (`ipo_open`, `ipo_closing`, `ipo_result`) with `data: { type, issueId, symbol }`.
- Sends each alert once per issue (`alert_ledger:v1`) and reuses the last good copy of a source (`source_primary:v1`, `source_cdsc:v1`) while it is down, so an outage never repeats alerts. The app itself sends no "IPO open" alerts.
- Never accepts, stores, or forwards MeroShare passwords, CRNs, PINs, BOIDs, or JWTs.

## Local Development & Tests

```bash
cd worker
npm install
npm run typecheck
npm test
```

## Deploy to Cloudflare

1. **Authenticate with Cloudflare:**
   ```bash
   npx wrangler login
   ```

2. **Create the KV namespace:**
   ```bash
   npx wrangler kv namespace create MYIPO_KV
   ```
   Copy the returned `id` into `worker/wrangler.toml` replacing `REPLACE_WITH_KV_NAMESPACE_ID`.

3. **Upload secrets (never commit these):**
   ```bash
   # Paste the full contents of your Firebase Service Account JSON key
   npx wrangler secret put FIREBASE_SERVICE_ACCOUNT_JSON

   # Optional: random Bearer token for manual POST /v1/admin/sync triggers
   npx wrangler secret put ADMIN_TRIGGER_TOKEN
   ```

4. **Optional upstream public feeds:**
   Set `ISSUES_UPSTREAM_URL`, `CALENDAR_UPSTREAM_URL`, and/or `LTP_UPSTREAM_URL` in `wrangler.toml` `[vars]` or as secrets. When unset, the Worker still syncs public CDSC `fileUploaded` results and synthesizes calendar entries from stored issues.

5. **Deploy:**
   ```bash
   npx wrangler deploy
   ```

6. **Verify endpoints & manual sync:**
   ```bash
   curl https://myipo-api.<your-subdomain>.workers.dev/v1/health
   curl https://myipo-api.<your-subdomain>.workers.dev/v1/issues
   curl https://myipo-api.<your-subdomain>.workers.dev/v1/calendar

   # Trigger one immediate sync + diff cycle:
   curl -X POST https://myipo-api.<your-subdomain>.workers.dev/v1/admin/sync \
     -H "Authorization: Bearer <ADMIN_TRIGGER_TOKEN>"
   ```

## Privacy Guarantee
This Worker only processes public market/issue metadata and sends anonymous FCM topic broadcasts. User MeroShare credentials stay strictly encrypted on-device.

import { detectTransitions, type AlertLedger } from './diff';
import { sendFcmTopics } from './fcm';
import {
  mergeIssuesWithResults,
  normalizeCalendarEvents,
  normalizeCdscResults,
  normalizeIssues,
  nepalToday,
  normalizeLtpMap,
  refreshIssueStatuses,
} from './normalize';
import type {
  CalendarResponse,
  Env,
  IssuesResponse,
  LtpResponse,
  NormalizedIssue,
} from './types';

const KV_ISSUES = 'issues:v1';
const KV_CALENDAR = 'calendar:v1';
const KV_LTP = 'ltp:v1';
// Written before the ledger existed; read once to carry reminders over.
const KV_CLOSING_SENT = 'closing_sent:v1';
const KV_ALERT_LEDGER = 'alert_ledger:v1';
// Last good copy of each source, reused while that source is unavailable.
const KV_SOURCE_PRIMARY = 'source_primary:v1';
const KV_SOURCE_CDSC = 'source_cdsc:v1';

const DEFAULT_CDSC_RESULTS_URL =
  'https://iporesult.cdsc.com.np/result/companyShares/fileUploaded';

const CORS_HEADERS = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Methods': 'GET, POST, OPTIONS',
  'Access-Control-Allow-Headers': 'Content-Type, Authorization',
};

function jsonResponse(body: unknown, status = 200, maxAge = 120): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      'Content-Type': 'application/json; charset=utf-8',
      'Cache-Control': `public, max-age=${maxAge}`,
      ...CORS_HEADERS,
    },
  });
}

async function fetchJsonOrNull(url: string): Promise<unknown | null> {
  try {
    const resp = await fetch(url, {
      headers: {
        Accept: 'application/json',
        'User-Agent': 'myipo-worker/0.1',
      },
    });
    if (!resp.ok) return null;
    const text = await resp.text();
    if (!text.trim() || text.trimStart().startsWith('<')) return null;
    return JSON.parse(text);
  } catch {
    return null;
  }
}

/** Skips unchanged writes to stay well inside the daily KV write limit. */
async function putIfChanged(
  env: Env,
  key: string,
  previous: unknown,
  value: unknown,
): Promise<void> {
  const body = JSON.stringify(value);
  if (previous !== null && JSON.stringify(previous) === body) return;
  await env.MYIPO_KV.put(key, body);
}

async function loadAlertLedger(
  env: Env,
  stored: AlertLedger | null,
  now: Date,
): Promise<AlertLedger> {
  if (stored) return { ...stored };
  const closingIds =
    (await env.MYIPO_KV.get<string[]>(KV_CLOSING_SENT, 'json')) ?? [];
  const today = nepalToday(now);
  return Object.fromEntries(closingIds.map((id) => [`closing:${id}`, today]));
}

export async function runSync(
  env: Env,
  now: Date = new Date(),
): Promise<{
  primaryCount: number;
  cdscCount: number;
  issuesCount: number;
  calendarCount: number;
  ltpCount: number;
  pushesSent: number;
  pushesFailed: number;
}> {
  const updatedAt = now.toISOString();
  const prevRaw = await env.MYIPO_KV.get<IssuesResponse>(KV_ISSUES, 'json');
  const prevIssues: NormalizedIssue[] = prevRaw?.issues ?? [];
  const storedPrimary = await env.MYIPO_KV.get<NormalizedIssue[]>(
    KV_SOURCE_PRIMARY,
    'json',
  );
  const storedCdsc = await env.MYIPO_KV.get<NormalizedIssue[]>(
    KV_SOURCE_CDSC,
    'json',
  );
  const storedLedger = await env.MYIPO_KV.get<AlertLedger>(
    KV_ALERT_LEDGER,
    'json',
  );

  let primaryIssues: NormalizedIssue[] = [];
  if (env.ISSUES_UPSTREAM_URL) {
    const rawIssues = await fetchJsonOrNull(env.ISSUES_UPSTREAM_URL);
    if (rawIssues) primaryIssues = normalizeIssues(rawIssues, now);
  }

  const cdscUrl = env.CDSC_RESULTS_URL || DEFAULT_CDSC_RESULTS_URL;
  const cdscRaw = await fetchJsonOrNull(cdscUrl);
  const cdscIssues = cdscRaw ? normalizeCdscResults(cdscRaw) : [];

  // A source that returns nothing is treated as unavailable: keep its last good
  // data (or the previous merged feed, before any was stored) so its issues do
  // not vanish now and look brand new when it recovers.
  const lastPrimary =
    storedPrimary ?? prevIssues.filter((i) => !i.id.startsWith('cdsc-'));
  const lastCdsc = storedCdsc ?? prevIssues.filter((i) => i.resultAvailable);
  const mergedIssues = mergeIssuesWithResults(
    primaryIssues.length > 0
      ? primaryIssues
      : refreshIssueStatuses(lastPrimary, now),
    cdscIssues.length > 0 ? cdscIssues : lastCdsc,
  );
  const isFirstPrimary = primaryIssues.length > 0 && lastPrimary.length === 0;

  const priorLedger = await loadAlertLedger(env, storedLedger, now);
  if (cdscIssues.length > 0 && storedCdsc === null) {
    // The first CDSC list holds every past result, so none of it is news.
    for (const { id } of cdscIssues) priorLedger[`result:${id}`] = nepalToday(now);
  }

  if (primaryIssues.length > 0) {
    await putIfChanged(env, KV_SOURCE_PRIMARY, storedPrimary, primaryIssues);
  }
  if (cdscIssues.length > 0) {
    await putIfChanged(env, KV_SOURCE_CDSC, storedCdsc, cdscIssues);
  }

  const issuesPayload: IssuesResponse = { updatedAt, issues: mergedIssues };
  await env.MYIPO_KV.put(KV_ISSUES, JSON.stringify(issuesPayload));

  const prevCal = await env.MYIPO_KV.get<CalendarResponse>(KV_CALENDAR, 'json');
  const calendarRaw = env.CALENDAR_UPSTREAM_URL
    ? await fetchJsonOrNull(env.CALENDAR_UPSTREAM_URL)
    : null;
  const events = normalizeCalendarEvents(
    calendarRaw,
    mergedIssues,
    'holiday',
    now,
  );
  const finalEvents =
    events.length > 0 ? events : (prevCal?.events ?? []);
  const calendarPayload: CalendarResponse = { updatedAt, events: finalEvents };
  await env.MYIPO_KV.put(KV_CALENDAR, JSON.stringify(calendarPayload));

  let ltpCount = 0;
  if (env.LTP_UPSTREAM_URL) {
    const ltpRaw = await fetchJsonOrNull(env.LTP_UPSTREAM_URL);
    if (ltpRaw) {
      const prices = normalizeLtpMap(ltpRaw);
      ltpCount = Object.keys(prices).length;
      const ltpPayload: LtpResponse = { updatedAt, prices };
      await env.MYIPO_KV.put(KV_LTP, JSON.stringify(ltpPayload));
    }
  }

  const { notifications, ledger } = detectTransitions(
    prevIssues,
    mergedIssues,
    now,
    priorLedger,
    isFirstPrimary,
  );
  await putIfChanged(env, KV_ALERT_LEDGER, storedLedger, ledger);

  let pushesSent = 0;
  let pushesFailed = 0;
  if (notifications.length > 0 && env.FIREBASE_SERVICE_ACCOUNT_JSON) {
    const pushResult = await sendFcmTopics(
      env.FIREBASE_SERVICE_ACCOUNT_JSON,
      notifications,
    );
    pushesSent = pushResult.sent;
    pushesFailed = pushResult.failed;
  }

  return {
    primaryCount: primaryIssues.length,
    cdscCount: cdscIssues.length,
    issuesCount: mergedIssues.length,
    calendarCount: finalEvents.length,
    ltpCount,
    pushesSent,
    pushesFailed,
  };
}

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    if (request.method === 'OPTIONS') {
      return new Response(null, { status: 204, headers: CORS_HEADERS });
    }

    const url = new URL(request.url);
    const path = url.pathname;

    if (request.method === 'GET' && path === '/v1/health') {
      return jsonResponse({ ok: true, service: 'myipo-api' }, 200, 0);
    }

    if (request.method === 'GET' && path === '/v1/issues') {
      let cached = await env.MYIPO_KV.get<IssuesResponse>(KV_ISSUES, 'json');
      if (!cached || cached.issues.length === 0) {
        await runSync(env);
        cached = await env.MYIPO_KV.get<IssuesResponse>(KV_ISSUES, 'json');
      }
      return jsonResponse(
        cached ?? { updatedAt: new Date(0).toISOString(), issues: [] },
        200,
        120,
      );
    }

    if (request.method === 'GET' && path === '/v1/calendar') {
      let cached = await env.MYIPO_KV.get<CalendarResponse>(
        KV_CALENDAR,
        'json',
      );
      if (!cached || cached.events.length === 0) {
        await runSync(env);
        cached = await env.MYIPO_KV.get<CalendarResponse>(KV_CALENDAR, 'json');
      }
      return jsonResponse(
        cached ?? { updatedAt: new Date(0).toISOString(), events: [] },
        200,
        300,
      );
    }

    if (request.method === 'GET' && path === '/v1/market/ltp') {
      const cached = await env.MYIPO_KV.get<LtpResponse>(KV_LTP, 'json');
      return jsonResponse(
        cached ?? { updatedAt: new Date(0).toISOString(), prices: {} },
        200,
        60,
      );
    }

    if (request.method === 'POST' && path === '/v1/admin/sync') {
      const expected = env.ADMIN_TRIGGER_TOKEN?.trim();
      const auth = request.headers.get('Authorization') ?? '';
      if (!expected || auth !== `Bearer ${expected}`) {
        return jsonResponse({ error: 'Unauthorized' }, 401, 0);
      }
      const summary = await runSync(env);
      return jsonResponse({ ok: true, ...summary }, 200, 0);
    }

    return jsonResponse({ error: 'Not found' }, 404, 0);
  },

  async scheduled(
    _controller: ScheduledController,
    env: Env,
    ctx: ExecutionContext,
  ): Promise<void> {
    ctx.waitUntil(runSync(env));
  },
};

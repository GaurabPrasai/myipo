import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import * as fcm from '../src/fcm';
import { runSync } from '../src/index';
import type { Env, PushNotification } from '../src/types';

const PRIMARY = 'https://primary.test/issues';
const CDSC = 'https://cdsc.test/results';

const issue = (id: number, symbol: string, extra: object = {}) => ({
  id,
  symbol,
  name: `${symbol} Ltd`,
  status: 'Open',
  openingDate: '2026-12-20',
  closingDate: '2026-12-23',
  ...extra,
});
const result = (id: number, symbol: string) => ({
  id,
  scrip: symbol,
  name: `${symbol} Ltd`,
  isFileUploaded: true,
});

let primary: object[] | null;
let cdsc: object[] | null;
let sent: PushNotification[];
let store: Map<string, string>;
let env: Env;

async function sync(at = '2026-12-22T06:00:00Z'): Promise<string[]> {
  sent = [];
  await runSync(env, new Date(at));
  return sent.map((n) => `${n.topic}:${n.data.symbol}`);
}

const feed = () =>
  (JSON.parse(store.get('issues:v1')!) as { issues: { symbol: string; status: string }[] })
    .issues.map((i) => `${i.symbol}:${i.status}`);

beforeEach(() => {
  store = new Map();
  env = {
    MYIPO_KV: {
      get: async (key: string) => JSON.parse(store.get(key) ?? 'null'),
      put: async (key: string, value: string) => void store.set(key, value),
    } as unknown as KVNamespace,
    ISSUES_UPSTREAM_URL: PRIMARY,
    CDSC_RESULTS_URL: CDSC,
    FIREBASE_SERVICE_ACCOUNT_JSON: '{}',
  };
  vi.stubGlobal('fetch', async (url: string) => {
    if (url === PRIMARY && primary) return Response.json({ data: primary });
    if (url === CDSC && cdsc) {
      return Response.json({ body: { companyShareList: cdsc } });
    }
    return new Response('down', { status: 503 });
  });
  vi.spyOn(fcm, 'sendFcmTopics').mockImplementation(async (_json, notes) => {
    sent.push(...notes);
    return { sent: notes.length, failed: 0 };
  });
  primary = [issue(1, 'AAA'), issue(2, 'BBB', { status: 'Closed' })];
  cdsc = [result(90, 'BBB'), result(91, 'OLD')];
});

afterEach(() => {
  vi.unstubAllGlobals();
  vi.restoreAllMocks();
});

describe('runSync alerts', () => {
  it('stays quiet and keeps the feed when either source drops out', async () => {
    expect(await sync()).toEqual([]);
    expect(await sync()).toEqual(['ipo_closing:AAA']);
    const healthy = feed();

    for (const outage of ['primary', 'cdsc', 'both']) {
      const saved = { primary, cdsc };
      if (outage !== 'cdsc') primary = null;
      if (outage !== 'primary') cdsc = null;
      expect(await sync(), `${outage} down`).toEqual([]);
      expect(feed(), `${outage} down`).toEqual(healthy);
      ({ primary, cdsc } = saved);
      expect(await sync(), `${outage} back`).toEqual([]);
    }
  });

  it('still alerts once for issues and results that are really new', async () => {
    await sync();
    await sync();
    primary = null;
    await sync();
    primary = [
      issue(1, 'AAA'),
      issue(2, 'BBB', { status: 'Closed' }),
      issue(3, 'NEW', { closingDate: '2026-12-29' }),
    ];
    cdsc = [...cdsc!, result(92, 'AAA')];
    expect(await sync()).toEqual(['ipo_result:AAA', 'ipo_open:NEW']);
    expect(await sync()).toEqual([]);
  });

  it('does not alert for old results when an issue leaves the primary feed', async () => {
    await sync();
    await sync();
    primary = [issue(1, 'AAA')];
    expect(await sync()).toEqual([]);
  });

  it('treats the first data from a late source as a baseline', async () => {
    const late = primary;
    primary = null;
    expect(await sync()).toEqual([]);
    primary = late;
    expect(await sync()).toEqual([]);
  });

  it('stays quiet about old results when CDSC answers for the first time', async () => {
    const late = cdsc;
    cdsc = null;
    primary!.push(issue(4, 'VLB', { resultPublishedDate: '2026-02-01' }));
    await sync();
    await sync();
    cdsc = late;
    primary!.push(issue(3, 'NEW', { closingDate: '2026-12-29' }));
    expect(await sync()).toEqual(['ipo_open:NEW']);
    cdsc = [...late!, result(92, 'AAA')];
    expect(await sync()).toEqual(['ipo_result:AAA']);
  });

  it('closes a reused issue by date during a long outage', async () => {
    await sync();
    primary = null;
    await sync('2026-12-25T06:00:00Z');
    expect(feed()).toContain('AAA:closed');
  });

  it('upgrades from data saved before this version without repeats', async () => {
    await sync();
    await sync();
    for (const key of ['alert_ledger:v1', 'source_primary:v1', 'source_cdsc:v1']) {
      store.delete(key);
    }
    store.set('closing_sent:v1', '["1"]');
    const saved = primary;
    primary = null;
    expect(await sync()).toEqual([]);
    primary = saved;
    expect(await sync()).toEqual([]);
  });
});

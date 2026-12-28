import type {
  CalendarEvent,
  CalendarEventType,
  IssueStatus,
  IssueType,
  NormalizedIssue,
} from './types';

const ISO_DATE_RE = /^\d{4}-\d{2}-\d{2}$/;
const NEPAL_OFFSET_MS = 345 * 60_000;

export function nepalToday(now: Date = new Date()): string {
  return new Date(now.getTime() + NEPAL_OFFSET_MS).toISOString().slice(0, 10);
}

function toIsoDate(raw: unknown, fallback: string): string {
  if (typeof raw !== 'string') return fallback;
  const trimmed = raw.trim();
  if (!trimmed) return fallback;
  const match = trimmed.match(/^(\d{4}-\d{2}-\d{2})/);
  if (match) return match[1];
  const parsed = new Date(trimmed);
  if (Number.isNaN(parsed.getTime())) return fallback;
  return parsed.toISOString().slice(0, 10);
}

function toNumber(raw: unknown, fallback: number): number {
  if (typeof raw === 'number' && Number.isFinite(raw)) return raw;
  if (typeof raw === 'string') {
    const cleaned = raw.replaceAll(',', '').trim();
    const parsed = Number(cleaned);
    if (Number.isFinite(parsed)) return parsed;
  }
  return fallback;
}

export function normalizeIssueType(raw: unknown): IssueType {
  const value = String(raw ?? '')
    .toUpperCase()
    .replace(/[^A-Z]/g, '');
  if (value.includes('FPO')) return 'FPO';
  if (value.includes('RIGHT')) return 'RIGHT';
  if (value.includes('MUTUAL') || value === 'MF') return 'MUTUAL_FUND';
  if (value.includes('DEBENTURE') || value.includes('BOND')) return 'DEBENTURE';
  if (value.includes('AUCTION')) return 'AUCTION';
  return 'IPO';
}

export function normalizeIssueStatus(
  rawStatus: unknown,
  openDate: string,
  closeDate: string,
  resultAvailable: boolean,
  todayIso: string,
): IssueStatus {
  if (resultAvailable) return 'result_out';
  const status = String(rawStatus ?? '')
    .toLowerCase()
    .replace(/[^a-z]/g, '');
  if (status.includes('result')) return 'result_out';
  if (
    status.includes('upcoming') ||
    status.includes('comingsoon') ||
    status.includes('soon') ||
    status.includes('pending')
  ) {
    // If explicit dates show the issue is already open or closed, honor dates.
    if (ISO_DATE_RE.test(openDate) && openDate <= todayIso) {
      if (ISO_DATE_RE.test(closeDate) && closeDate < todayIso) return 'closed';
      return 'open';
    }
    return 'upcoming';
  }
  if (status.includes('closed') || status.includes('expired')) {
    return 'closed';
  }
  if (status === 'open') {
    if (ISO_DATE_RE.test(closeDate) && closeDate < todayIso) return 'closed';
    return 'open';
  }
  if (ISO_DATE_RE.test(openDate) && openDate > todayIso) return 'upcoming';
  if (ISO_DATE_RE.test(closeDate) && closeDate < todayIso) return 'closed';
  return ISO_DATE_RE.test(openDate) && ISO_DATE_RE.test(closeDate)
    ? 'open'
    : 'upcoming';
}

export function normalizeIssues(
  raw: unknown,
  now: Date = new Date(),
): NormalizedIssue[] {
  const todayIso = nepalToday(now);
  const items = extractArray(raw, [
    'issues',
    'content',
    'object',
    'data',
    'items',
    'list',
  ]);
  const byId = new Map<string, NormalizedIssue>();

  for (const entry of items) {
    if (!entry || typeof entry !== 'object') continue;
    const map = entry as Record<string, unknown>;
    if (map.isActive === false) continue;
    if (String(map.status ?? '').trim().toLowerCase() === 'proposed') continue;

    const id = String(map.id ?? map.companyShareId ?? map.issueId ?? '').trim();
    const companyName = String(
      map.companyName ?? map.name ?? map.company ?? '',
    ).trim();
    if (!id || !companyName) continue;

    const symbol = String(map.symbol ?? map.scrip ?? map.ticker ?? '')
      .trim()
      .toUpperCase();
    const type = normalizeIssueType(
      map.type ?? map.shareTypeName ?? map.issueType,
    );
    const openDate = toIsoDate(
      map.openDate ?? map.issueOpenDate ?? map.openingDate,
      '',
    );
    const closeDate = toIsoDate(
      map.extendedClosingDate ??
        map.closeDate ??
        map.issueCloseDate ??
        map.closingDate,
      openDate,
    );
    const hasResultDate =
      typeof map.resultPublishedDate === 'string' &&
      map.resultPublishedDate.trim().length > 0;
    const resultAvailable =
      map.resultAvailable === true ||
      map.isFileUploaded === true ||
      hasResultDate;
    const status = normalizeIssueStatus(
      map.status,
      openDate,
      closeDate,
      resultAvailable,
      todayIso,
    );

    const sharePrice = toNumber(map.sharePrice ?? map.price ?? map.minPrice, 100);
    const defaultMinShares = type === 'MUTUAL_FUND' ? 100 : 10;
    const minShares = Math.max(
      1,
      Math.round(
        toNumber(map.minShares ?? map.minimumUnit ?? map.minUnit, defaultMinShares),
      ),
    );
    const issueManager =
      typeof map.issueManager === 'string' && map.issueManager.trim()
        ? map.issueManager.trim()
        : undefined;
    const rawRatio = map.subscriptionRatio ?? map.timesSubscribed;
    const subscriptionRatio =
      rawRatio !== undefined && rawRatio !== null && rawRatio !== ''
        ? toNumber(rawRatio, 0)
        : undefined;
    const bookClosureDate = toIsoDate(map.bookClosureDate, '');

    byId.set(id, {
      id,
      companyName,
      symbol,
      type,
      status,
      openDate,
      closeDate,
      sharePrice,
      minShares,
      resultAvailable,
      ...(issueManager ? { issueManager } : {}),
      ...(subscriptionRatio !== undefined && subscriptionRatio > 0
        ? { subscriptionRatio }
        : {}),
      ...(bookClosureDate ? { bookClosureDate } : {}),
    } as NormalizedIssue);
  }

  return Array.from(byId.values()).sort((a, b) => {
    const ad = a.closeDate || a.openDate || '9999-12-31';
    const bd = b.closeDate || b.openDate || '9999-12-31';
    return ad.localeCompare(bd);
  });
}

/**
 * Re-derives date-based statuses for issues reused from an earlier sync, so a
 * long upstream outage never leaves a finished issue marked open.
 */
export function refreshIssueStatuses(
  issues: NormalizedIssue[],
  now: Date = new Date(),
): NormalizedIssue[] {
  const todayIso = nepalToday(now);
  return issues.map((issue) => ({
    ...issue,
    status: normalizeIssueStatus(
      issue.status,
      issue.openDate,
      issue.closeDate,
      issue.resultAvailable,
      todayIso,
    ),
  }));
}

/**
 * Extracts published public results from CDSC `companyShares/fileUploaded`.
 */
export function normalizeCdscResults(raw: unknown): NormalizedIssue[] {
  if (!raw || typeof raw !== 'object') return [];
  const root = raw as Record<string, unknown>;
  const body =
    root.body && typeof root.body === 'object'
      ? (root.body as Record<string, unknown>)
      : root;
  const list = Array.isArray(body.companyShareList)
    ? body.companyShareList
    : Array.isArray(body.companyShares)
      ? body.companyShares
      : [];

  const out: NormalizedIssue[] = [];
  for (const item of list) {
    if (!item || typeof item !== 'object') continue;
    const map = item as Record<string, unknown>;
    const id = String(map.id ?? map.companyShareId ?? '').trim();
    const companyName = String(map.name ?? map.companyName ?? '').trim();
    if (!id || !companyName) continue;
    const symbol = String(map.scrip ?? map.symbol ?? '').trim().toUpperCase();
    const resultAvailable =
      map.isFileUploaded === true || map.resultAvailable === true;
    out.push({
      id: `cdsc-${id}`,
      companyName,
      symbol,
      type: 'IPO',
      status: 'result_out',
      openDate: '',
      closeDate: '',
      sharePrice: 100,
      minShares: 10,
      resultAvailable,
    });
  }
  return out;
}

/**
 * Merges primary issue feed with CDSC published results, marking matching
 * issues `result_out` by symbol or normalized company name.
 */
export function mergeIssuesWithResults(
  primary: NormalizedIssue[],
  cdscResults: NormalizedIssue[],
): NormalizedIssue[] {
  const merged = primary.map((item) => ({ ...item }));
  const bySymbol = new Map<string, NormalizedIssue>();
  const byName = new Map<string, NormalizedIssue>();

  for (const item of merged) {
    if (item.symbol) bySymbol.set(item.symbol.toUpperCase(), item);
    byName.set(item.companyName.toLowerCase().trim(), item);
  }

  for (const res of cdscResults) {
    const match =
      (res.symbol ? bySymbol.get(res.symbol.toUpperCase()) : undefined) ??
      byName.get(res.companyName.toLowerCase().trim());
    if (match) {
      if (res.resultAvailable) {
        match.resultAvailable = true;
        match.status = 'result_out';
        match.cdscResultIds = [...(match.cdscResultIds ?? []), res.id];
      }
    } else {
      merged.push(res);
    }
  }

  return merged;
}

function normalizeEventType(
  raw: unknown,
  fallback: CalendarEventType = 'other',
): CalendarEventType {
  if (raw === undefined || raw === null || String(raw).trim() === '') {
    return fallback;
  }
  const value = String(raw)
    .toLowerCase()
    .replace(/[^a-z]/g, '');
  if (value.includes('holiday')) return 'holiday';
  if (value.includes('bookclose')) return 'book_close';
  if (value.includes('agm')) return 'agm';
  if (value.includes('lockin') || value.includes('promoter')) return 'lock_in';
  if (value.includes('open')) return 'ipo_open';
  if (value.includes('close')) return 'ipo_close';
  return fallback;
}

export function normalizeCalendarEvents(
  raw: unknown,
  issues: NormalizedIssue[] = [],
  defaultEventType: CalendarEventType = 'other',
  now: Date = new Date(),
): CalendarEvent[] {
  const todayIso = nepalToday(now);
  const items = extractArray(raw, [
    'events',
    'content',
    'calendar',
    'data',
    'items',
  ]);
  const byId = new Map<string, CalendarEvent>();

  for (const entry of items) {
    if (!entry || typeof entry !== 'object') continue;
    const map = entry as Record<string, unknown>;
    if (map.isActive === false) continue;

    const title = String(
      map.title ?? map.name ?? map.description ?? '',
    ).trim();
    const date = toIsoDate(map.date ?? map.eventDate, '');
    if (!title || !date) continue;
    const id = String(
      map.id ?? `${date}-${title.toLowerCase().replace(/\s+/g, '-')}`,
    );
    const symbol =
      typeof map.symbol === 'string' && map.symbol.trim()
        ? map.symbol.trim().toUpperCase()
        : undefined;
    const issueId =
      map.issueId !== undefined && map.issueId !== null
        ? String(map.issueId).trim() || undefined
        : undefined;
    const description =
      map.title &&
      typeof map.description === 'string' &&
      map.description.trim()
        ? map.description.trim()
        : undefined;

    byId.set(id, {
      id,
      title,
      date,
      type: normalizeEventType(map.type ?? map.category, defaultEventType),
      ...(symbol ? { symbol } : {}),
      ...(issueId ? { issueId } : {}),
      ...(description ? { description } : {}),
    });
  }

  // Synthesize open/close/book-close milestones for dated active or upcoming issues.
  for (const issue of issues) {
    const bookClose = (issue as NormalizedIssue & { bookClosureDate?: string })
      .bookClosureDate;
    if (bookClose && ISO_DATE_RE.test(bookClose) && bookClose >= todayIso) {
      const bcId = `issue-bookclose-${issue.id}`;
      if (!byId.has(bcId)) {
        byId.set(bcId, {
          id: bcId,
          title: `${issue.companyName} book close`,
          date: bookClose,
          type: 'book_close',
          symbol: issue.symbol || undefined,
          issueId: issue.id,
          description: `${issue.type} book closure date`,
        });
      }
    }

    if (issue.status !== 'open' && issue.status !== 'upcoming') continue;
    const openId = `issue-open-${issue.id}`;
    if (
      !byId.has(openId) &&
      ISO_DATE_RE.test(issue.openDate) &&
      issue.openDate >= todayIso
    ) {
      byId.set(openId, {
        id: openId,
        title: `${issue.companyName} opens`,
        date: issue.openDate,
        type: 'ipo_open',
        symbol: issue.symbol || undefined,
        issueId: issue.id,
        description: `${issue.type} · Rs. ${issue.sharePrice} (min ${issue.minShares} units)`,
      });
    }
    const closeId = `issue-close-${issue.id}`;
    if (
      !byId.has(closeId) &&
      ISO_DATE_RE.test(issue.closeDate) &&
      issue.closeDate >= todayIso
    ) {
      byId.set(closeId, {
        id: closeId,
        title: `${issue.companyName} closes`,
        date: issue.closeDate,
        type: 'ipo_close',
        symbol: issue.symbol || undefined,
        issueId: issue.id,
        description: `Last day to apply for ${issue.type}`,
      });
    }
  }

  return Array.from(byId.values()).sort((a, b) => a.date.localeCompare(b.date));
}

export function normalizeLtpMap(raw: unknown): Record<string, number> {
  const prices: Record<string, number> = {};
  if (!raw || typeof raw !== 'object') return prices;

  const root = raw as Record<string, unknown>;
  if (
    root.prices &&
    typeof root.prices === 'object' &&
    !Array.isArray(root.prices)
  ) {
    for (const [symbol, value] of Object.entries(
      root.prices as Record<string, unknown>,
    )) {
      const price = toNumber(value, 0);
      if (price > 0) prices[symbol.toUpperCase()] = price;
    }
    return prices;
  }

  const list = extractArray(raw, ['content', 'data', 'items', 'securities', 'object']);
  if (list.length > 0) {
    for (const item of list) {
      if (!item || typeof item !== 'object') continue;
      const map = item as Record<string, unknown>;
      const symbol = String(map.symbol ?? map.scrip ?? '').trim().toUpperCase();
      const price = toNumber(
        map.ltp ?? map.lastTradedPrice ?? map.closePrice,
        0,
      );
      if (symbol && price > 0) prices[symbol] = price;
    }
    return prices;
  }

  for (const [symbol, value] of Object.entries(root)) {
    const price = toNumber(value, 0);
    if (price > 0) prices[symbol.toUpperCase()] = price;
  }
  return prices;
}

function extractArray(raw: unknown, keys: string[]): unknown[] {
  if (Array.isArray(raw)) return raw;
  if (!raw || typeof raw !== 'object') return [];
  const obj = raw as Record<string, unknown>;
  for (const key of keys) {
    const value = obj[key];
    if (Array.isArray(value)) return value;
    if (value && typeof value === 'object' && key === 'data') {
      const nested = extractArray(value, ['content', 'items', 'events', 'issues', 'list']);
      if (nested.length > 0) return nested;
    }
  }
  if (obj.body && typeof obj.body === 'object') {
    return extractArray(obj.body, keys);
  }
  return [];
}

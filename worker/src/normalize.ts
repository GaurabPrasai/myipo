import type {
  CalendarEvent,
  CalendarEventType,
  IssueStatus,
  IssueType,
  NormalizedIssue,
} from './types';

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
  if (status.includes('upcoming') || status.includes('soon') || status.includes('pending')) {
    return 'upcoming';
  }
  if (status.includes('closed') || status.includes('expired')) {
    return 'closed';
  }
  if (status === 'open') return 'open';
  if (openDate > todayIso) return 'upcoming';
  if (closeDate < todayIso) return 'closed';
  return 'open';
}

export function normalizeIssues(
  raw: unknown,
  now: Date = new Date(),
): NormalizedIssue[] {
  const todayIso = now.toISOString().slice(0, 10);
  const items = extractArray(raw, ['issues', 'object', 'data', 'items', 'list']);
  const byId = new Map<string, NormalizedIssue>();

  for (const entry of items) {
    if (!entry || typeof entry !== 'object') continue;
    const map = entry as Record<string, unknown>;
    const id = String(map.id ?? map.companyShareId ?? map.issueId ?? '').trim();
    const companyName = String(
      map.companyName ?? map.name ?? map.company ?? '',
    ).trim();
    if (!id || !companyName) continue;

    const symbol = String(map.symbol ?? map.scrip ?? map.ticker ?? '')
      .trim()
      .toUpperCase();
    const openDate = toIsoDate(map.openDate ?? map.issueOpenDate, todayIso);
    const closeDate = toIsoDate(map.closeDate ?? map.issueCloseDate, openDate);
    const resultAvailable =
      map.resultAvailable === true || map.isFileUploaded === true;
    const sharePrice = toNumber(map.sharePrice ?? map.price ?? map.minPrice, 100);
    const minShares = Math.max(
      1,
      Math.round(toNumber(map.minShares ?? map.minUnit, 10)),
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

    byId.set(id, {
      id,
      companyName,
      symbol,
      type: normalizeIssueType(map.type ?? map.shareTypeName ?? map.issueType),
      status: normalizeIssueStatus(
        map.status,
        openDate,
        closeDate,
        resultAvailable,
        todayIso,
      ),
      openDate,
      closeDate,
      sharePrice,
      minShares,
      resultAvailable,
      ...(issueManager ? { issueManager } : {}),
      ...(subscriptionRatio !== undefined && subscriptionRatio > 0
        ? { subscriptionRatio }
        : {}),
    });
  }

  return Array.from(byId.values()).sort((a, b) =>
    a.closeDate.localeCompare(b.closeDate),
  );
}

/**
 * Extracts published public results from CDSC `companyShares/fileUploaded`.
 */
export function normalizeCdscResults(
  raw: unknown,
  now: Date = new Date(),
): NormalizedIssue[] {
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
  const todayIso = now.toISOString().slice(0, 10);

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
      openDate: todayIso,
      closeDate: todayIso,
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
      }
    } else {
      merged.push(res);
    }
  }

  return merged;
}

function normalizeEventType(raw: unknown): CalendarEventType {
  const value = String(raw ?? '')
    .toLowerCase()
    .replace(/[^a-z]/g, '');
  if (value.includes('holiday')) return 'holiday';
  if (value.includes('bookclose')) return 'book_close';
  if (value.includes('agm')) return 'agm';
  if (value.includes('lockin') || value.includes('promoter')) return 'lock_in';
  if (value.includes('open')) return 'ipo_open';
  if (value.includes('close')) return 'ipo_close';
  return 'other';
}

export function normalizeCalendarEvents(
  raw: unknown,
  issues: NormalizedIssue[] = [],
): CalendarEvent[] {
  const todayIso = new Date().toISOString().slice(0, 10);
  const items = extractArray(raw, ['events', 'calendar', 'data', 'items']);
  const byId = new Map<string, CalendarEvent>();

  for (const entry of items) {
    if (!entry || typeof entry !== 'object') continue;
    const map = entry as Record<string, unknown>;
    const title = String(map.title ?? map.name ?? '').trim();
    const date = toIsoDate(map.date ?? map.eventDate, '');
    if (!title || !date) continue;
    const id = String(map.id ?? `${date}-${title.toLowerCase().replace(/\s+/g, '-')}`);
    const symbol =
      typeof map.symbol === 'string' && map.symbol.trim()
        ? map.symbol.trim().toUpperCase()
        : undefined;
    const issueId =
      map.issueId !== undefined && map.issueId !== null
        ? String(map.issueId).trim() || undefined
        : undefined;
    const description =
      typeof map.description === 'string' && map.description.trim()
        ? map.description.trim()
        : undefined;

    byId.set(id, {
      id,
      title,
      date,
      type: normalizeEventType(map.type ?? map.category),
      ...(symbol ? { symbol } : {}),
      ...(issueId ? { issueId } : {}),
      ...(description ? { description } : {}),
    });
  }

  // Synthesize open/close milestones for active or upcoming issues.
  for (const issue of issues) {
    if (issue.status !== 'open' && issue.status !== 'upcoming') continue;
    const openId = `issue-open-${issue.id}`;
    if (!byId.has(openId) && issue.openDate >= todayIso) {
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
    if (!byId.has(closeId) && issue.closeDate >= todayIso) {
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
  if (root.prices && typeof root.prices === 'object' && !Array.isArray(root.prices)) {
    for (const [symbol, value] of Object.entries(root.prices as Record<string, unknown>)) {
      const price = toNumber(value, 0);
      if (price > 0) prices[symbol.toUpperCase()] = price;
    }
    return prices;
  }

  const list = extractArray(raw, ['data', 'items', 'securities', 'object']);
  if (list.length > 0) {
    for (const item of list) {
      if (!item || typeof item !== 'object') continue;
      const map = item as Record<string, unknown>;
      const symbol = String(map.symbol ?? map.scrip ?? '').trim().toUpperCase();
      const price = toNumber(map.ltp ?? map.lastTradedPrice ?? map.closePrice, 0);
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
    if (Array.isArray(obj[key])) return obj[key] as unknown[];
  }
  if (obj.body && typeof obj.body === 'object') {
    return extractArray(obj.body, keys);
  }
  return [];
}

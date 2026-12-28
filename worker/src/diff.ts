import { nepalToday } from './normalize';
import type { NormalizedIssue, PushNotification } from './types';

/** Ledger entries are dropped once their issue has been gone this long. */
const LEDGER_RETENTION_DAYS = 60;

type AlertKind = 'open' | 'closing' | 'result';

/**
 * Alerts already handled, keyed `<kind>:<issue id>`, with the last Nepal date
 * the issue was seen. It outlives issues that briefly vanish from a feed, so
 * their return never repeats an alert.
 */
export type AlertLedger = Record<string, string>;

function dayDiff(fromIso: string, toIso: string): number {
  const [fy, fm, fd] = fromIso.split('-').map(Number);
  const [ty, tm, td] = toIso.split('-').map(Number);
  const fromUtc = Date.UTC(fy, fm - 1, fd);
  const toUtc = Date.UTC(ty, tm - 1, td);
  return Math.round((toUtc - fromUtc) / 86_400_000);
}

export interface TransitionResult {
  notifications: PushNotification[];
  ledger: AlertLedger;
}

/** Every id an issue is known by: its own, plus the CDSC results merged in. */
function issueIds(issue: NormalizedIssue): string[] {
  return [issue.id, ...(issue.cdscResultIds ?? [])];
}

/**
 * Compares previous and next KV issue snapshots and emits FCM topic pushes,
 * each at most once per issue.
 *
 * With `baseline` (or an empty `previous`), open and result issues are recorded
 * as already handled without a push, so the first data from a source never
 * spams subscribers with historical issues.
 */
export function detectTransitions(
  previous: NormalizedIssue[],
  next: NormalizedIssue[],
  now: Date,
  priorLedger: AlertLedger = {},
  baseline = false,
): TransitionResult {
  const todayIso = nepalToday(now);
  const ledger: AlertLedger = {};
  for (const [key, lastSeen] of Object.entries(priorLedger)) {
    if (dayDiff(lastSeen, todayIso) <= LEDGER_RETENTION_DAYS) {
      ledger[key] = lastSeen;
    }
  }

  const record = (kind: AlertKind, issue: NormalizedIssue) => {
    for (const id of issueIds(issue)) ledger[`${kind}:${id}`] = todayIso;
  };
  const isRecorded = (kind: AlertKind, issue: NormalizedIssue) =>
    issueIds(issue).some((id) => `${kind}:${id}` in ledger);
  const recordState = (issue: NormalizedIssue) => {
    if (issue.status === 'open') record('open', issue);
    if (issue.resultAvailable) record('result', issue);
  };

  // Whatever the last snapshot already showed was handled by an earlier sync.
  previous.forEach(recordState);

  if (baseline || previous.length === 0) {
    next.forEach(recordState);
    return { notifications: [], ledger };
  }

  const prevById = new Map(previous.map((i) => [i.id, i]));
  const notifications: PushNotification[] = [];

  for (const issue of next) {
    const prev = prevById.get(issue.id);
    const label = issue.symbol || issue.type;

    // 1. Newly opened issue (new open or upcoming -> open).
    if (
      issue.status === 'open' &&
      (!prev || prev.status === 'upcoming') &&
      !isRecorded('open', issue)
    ) {
      notifications.push({
        topic: 'ipo_open',
        title: `${issue.type} Open — ${label}`,
        body: `${issue.companyName} · Rs. ${issue.sharePrice} (min ${issue.minShares} units)`,
        data: {
          type: 'ipo_open',
          issueId: issue.id,
          symbol: issue.symbol,
        },
      });
    }

    // 2. Closing reminder (closes today or tomorrow, sent once per issue).
    if (isRecorded('closing', issue)) {
      record('closing', issue);
    } else if (issue.status === 'open') {
      const daysLeft = dayDiff(todayIso, issue.closeDate);
      if (daysLeft >= 0 && daysLeft <= 1) {
        record('closing', issue);
        notifications.push({
          topic: 'ipo_closing',
          title:
            daysLeft === 0
              ? `${label} closes today`
              : `${label} closes tomorrow`,
          body: `Last chance to apply for ${issue.companyName}`,
          data: {
            type: 'ipo_closing',
            issueId: issue.id,
            symbol: issue.symbol,
          },
        });
      }
    }

    // 3. Result published.
    if (issue.resultAvailable && !isRecorded('result', issue)) {
      notifications.push({
        topic: 'ipo_result',
        title: `Result Out — ${label}`,
        body: `Allotment result published for ${issue.companyName}`,
        data: {
          type: 'ipo_result',
          issueId: issue.id,
          symbol: issue.symbol,
        },
      });
    }

    recordState(issue);
  }

  return { notifications, ledger };
}

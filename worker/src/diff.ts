import { nepalToday } from './normalize';
import type { NormalizedIssue, PushNotification } from './types';

function dayDiff(fromIso: string, toIso: string): number {
  const [fy, fm, fd] = fromIso.split('-').map(Number);
  const [ty, tm, td] = toIso.split('-').map(Number);
  const fromUtc = Date.UTC(fy, fm - 1, fd);
  const toUtc = Date.UTC(ty, tm - 1, td);
  return Math.round((toUtc - fromUtc) / 86_400_000);
}

export interface TransitionResult {
  notifications: PushNotification[];
  updatedClosingIds: string[];
}

/**
 * Compares previous and next KV issue snapshots and emits FCM topic pushes.
 *
 * Cold-start guard: when `previous` is empty (first ever KV seed), no pushes
 * are emitted so historical open/result issues never spam subscribers.
 */
export function detectTransitions(
  previous: NormalizedIssue[],
  next: NormalizedIssue[],
  now: Date,
  sentClosingIds: string[] = [],
): TransitionResult {
  const sentClosing = new Set(sentClosingIds);
  const activeClosingIds = new Set<string>();
  for (const issue of next) {
    if (issue.status === 'open') activeClosingIds.add(issue.id);
  }

  if (previous.length === 0) {
    return {
      notifications: [],
      updatedClosingIds: Array.from(sentClosing).filter((id) =>
        activeClosingIds.has(id),
      ),
    };
  }

  const todayIso = nepalToday(now);
  const prevById = new Map(previous.map((i) => [i.id, i]));
  const notifications: PushNotification[] = [];

  for (const issue of next) {
    const prev = prevById.get(issue.id);
    const label = issue.symbol || issue.type;

    // 1. Newly opened issue (new open or upcoming -> open).
    if (issue.status === 'open' && (!prev || prev.status === 'upcoming')) {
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
    if (issue.status === 'open' && !sentClosing.has(issue.id)) {
      const daysLeft = dayDiff(todayIso, issue.closeDate);
      if (daysLeft >= 0 && daysLeft <= 1) {
        sentClosing.add(issue.id);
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
    const becameResult =
      issue.resultAvailable && !(prev?.resultAvailable === true);
    if (becameResult) {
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
  }

  return {
    notifications,
    updatedClosingIds: Array.from(sentClosing).filter((id) =>
      activeClosingIds.has(id),
    ),
  };
}

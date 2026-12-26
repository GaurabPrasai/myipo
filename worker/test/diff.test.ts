import { describe, expect, it } from 'vitest';
import { detectTransitions } from '../src/diff';
import type { NormalizedIssue } from '../src/types';

const baseIssue: NormalizedIssue = {
  id: '101',
  companyName: 'Peak Hydro Ltd',
  symbol: 'PHL',
  type: 'IPO',
  status: 'upcoming',
  openDate: '2026-12-22',
  closeDate: '2026-12-23',
  sharePrice: 100,
  minShares: 10,
  resultAvailable: false,
};

describe('detectTransitions', () => {
  it('suppresses notifications on cold-start empty previous snapshot', () => {
    const result = detectTransitions(
      [],
      [{ ...baseIssue, status: 'open' }],
      new Date('2026-12-22T06:00:00Z'),
    );
    expect(result.notifications).toEqual([]);
  });

  it('detects upcoming -> open, closes_in_24h (deduped), and result_published', () => {
    const now = new Date('2026-12-22T06:00:00Z');
    const prev = [baseIssue];
    const next: NormalizedIssue[] = [
      { ...baseIssue, status: 'open', closeDate: '2026-12-23' },
    ];

    const first = detectTransitions(prev, next, now, []);
    expect(first.notifications.map((n) => n.topic)).toEqual([
      'ipo_open',
      'ipo_closing',
    ]);
    expect(first.updatedClosingIds).toEqual(['101']);

    // Running again with closing ID already sent does not duplicate reminder.
    const second = detectTransitions(next, next, now, first.updatedClosingIds);
    expect(second.notifications).toEqual([]);

    // Result published emits ipo_result.
    const published = detectTransitions(
      next,
      [{ ...baseIssue, status: 'result_out', resultAvailable: true }],
      now,
      first.updatedClosingIds,
    );
    expect(published.notifications.map((n) => n.topic)).toEqual(['ipo_result']);
    expect(published.notifications[0].data).toEqual({
      type: 'ipo_result',
      issueId: '101',
      symbol: 'PHL',
    });
  });

  it('uses Nepal calendar day for closing reminders', () => {
    // 2026-12-25T19:00:00Z is 2026-12-26 00:45 NPT.
    const now = new Date('2026-12-25T19:00:00Z');
    const prev: NormalizedIssue[] = [
      { ...baseIssue, status: 'open', closeDate: '2026-12-26' },
    ];
    const next: NormalizedIssue[] = [
      { ...baseIssue, status: 'open', closeDate: '2026-12-26' },
    ];

    const res = detectTransitions(prev, next, now, []);
    expect(res.notifications).toHaveLength(1);
    expect(res.notifications[0].title).toBe('PHL closes today');
  });
});

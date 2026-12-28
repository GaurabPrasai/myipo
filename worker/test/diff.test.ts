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

    const first = detectTransitions(prev, next, now);
    expect(first.notifications.map((n) => n.topic)).toEqual([
      'ipo_open',
      'ipo_closing',
    ]);
    expect(first.ledger).toEqual({
      'open:101': '2026-12-22',
      'closing:101': '2026-12-22',
    });

    // Running again with closing ID already sent does not duplicate reminder.
    const second = detectTransitions(next, next, now, first.ledger);
    expect(second.notifications).toEqual([]);

    // Result published emits ipo_result.
    const published = detectTransitions(
      next,
      [{ ...baseIssue, status: 'result_out', resultAvailable: true }],
      now,
      first.ledger,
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

    const res = detectTransitions(prev, next, now);
    expect(res.notifications).toHaveLength(1);
    expect(res.notifications[0].title).toBe('PHL closes today');
  });

  it('does not repeat alerts when an issue vanishes and comes back', () => {
    const now = new Date('2026-12-22T06:00:00Z');
    const other: NormalizedIssue = { ...baseIssue, id: '7', symbol: 'OTH' };
    const open: NormalizedIssue = { ...baseIssue, status: 'open' };

    const first = detectTransitions([baseIssue, other], [open, other], now);
    expect(first.notifications).toHaveLength(2);
    const gone = detectTransitions([open, other], [other], now, first.ledger);
    const back = detectTransitions([other], [open, other], now, gone.ledger);
    expect(back.notifications).toEqual([]);
  });

  it('does not repeat a result when only the CDSC copy of an issue is left', () => {
    const now = new Date('2026-12-30T06:00:00Z');
    const open: NormalizedIssue = { ...baseIssue, status: 'open' };
    const result: NormalizedIssue = {
      ...baseIssue,
      status: 'result_out',
      resultAvailable: true,
      cdscResultIds: ['cdsc-55'],
    };
    const first = detectTransitions([open], [result], now);
    expect(first.notifications.map((n) => n.topic)).toEqual(['ipo_result']);

    const cdscOnly = { ...result, id: 'cdsc-55', cdscResultIds: undefined };
    const second = detectTransitions([result], [cdscOnly], now, first.ledger);
    expect(second.notifications).toEqual([]);
  });

  it('forgets issues that have been gone for more than 60 days', () => {
    const res = detectTransitions(
      [baseIssue],
      [baseIssue],
      new Date('2026-12-22T06:00:00Z'),
      { 'open:old': '2026-10-01', 'open:recent': '2026-12-01' },
    );
    expect(res.ledger).toEqual({ 'open:recent': '2026-12-01' });
  });
});

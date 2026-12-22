import { describe, expect, it } from 'vitest';
import {
  mergeIssuesWithResults,
  normalizeCalendarEvents,
  normalizeCdscResults,
  normalizeIssues,
  normalizeLtpMap,
} from '../src/normalize';

describe('normalizeIssues', () => {
  it('normalizes types, statuses, prices, and sorts soonest closeDate first', () => {
    const now = new Date('2026-12-22T06:00:00Z');
    const issues = normalizeIssues(
      {
        issues: [
          {
            id: 2,
            companyName: 'Future Hydro Ltd',
            scrip: 'fhl',
            shareTypeName: 'FPO',
            issueOpenDate: '2026-12-28',
            issueCloseDate: '2027-01-02',
            minPrice: '150.5',
            minUnit: '10',
          },
          {
            id: 1,
            companyName: 'Active Mutual Fund',
            scrip: 'AMF',
            type: 'Mutual Fund',
            openDate: '2026-12-20',
            closeDate: '2026-12-24',
            sharePrice: 10,
            minShares: 100,
            subscriptionRatio: 2.5,
            issueManager: 'Test Capital',
          },
        ],
      },
      now,
    );

    expect(issues).toHaveLength(2);
    expect(issues[0]).toMatchObject({
      id: '1',
      symbol: 'AMF',
      type: 'MUTUAL_FUND',
      status: 'open',
      sharePrice: 10,
      minShares: 100,
      subscriptionRatio: 2.5,
      issueManager: 'Test Capital',
    });
    expect(issues[1]).toMatchObject({
      id: '2',
      symbol: 'FHL',
      type: 'FPO',
      status: 'upcoming',
      sharePrice: 150.5,
    });
  });

  it('merges CDSC fileUploaded results into existing issues', () => {
    const now = new Date('2026-12-22T06:00:00Z');
    const primary = normalizeIssues(
      [
        {
          id: '10',
          companyName: 'Alpha Power Ltd',
          symbol: 'APL',
          type: 'IPO',
          openDate: '2026-12-01',
          closeDate: '2026-12-05',
        },
      ],
      now,
    );
    const cdsc = normalizeCdscResults(
      {
        body: {
          companyShareList: [
            { id: 99, name: 'Alpha Power Ltd', scrip: 'APL', isFileUploaded: true },
            { id: 100, name: 'Beta Bank Ltd', scrip: 'BBL', isFileUploaded: true },
          ],
        },
      },
      now,
    );

    const merged = mergeIssuesWithResults(primary, cdsc);
    expect(merged).toHaveLength(2);
    expect(merged[0].status).toBe('result_out');
    expect(merged[0].resultAvailable).toBe(true);
    expect(merged[1].id).toBe('cdsc-100');
  });
});

describe('normalizeCalendarEvents & normalizeLtpMap', () => {
  it('merges external events and synthesizes open/close milestones', () => {
    const events = normalizeCalendarEvents(
      {
        events: [
          { title: 'Constitution Day', date: '2026-12-30', type: 'holiday' },
        ],
      },
      [
        {
          id: '5',
          companyName: 'Demo Hydro',
          symbol: 'DHO',
          type: 'IPO',
          status: 'upcoming',
          openDate: '2099-01-10',
          closeDate: '2099-01-14',
          sharePrice: 100,
          minShares: 10,
          resultAvailable: false,
        },
      ],
    );

    expect(events.map((e) => e.type)).toEqual(['holiday', 'ipo_open', 'ipo_close']);
  });

  it('normalizes array and map LTP payloads', () => {
    expect(normalizeLtpMap({ prices: { nabil: '520.5', bad: 0 } })).toEqual({
      NABIL: 520.5,
    });
    expect(
      normalizeLtpMap({ data: [{ scrip: 'hdl', ltp: 1450 }] }),
    ).toEqual({ HDL: 1450 });
  });
});

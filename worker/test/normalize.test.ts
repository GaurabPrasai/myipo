import { describe, expect, it } from 'vitest';
import {
  mergeIssuesWithResults,
  nepalToday,
  normalizeCalendarEvents,
  normalizeCdscResults,
  normalizeIssues,
  normalizeIssueStatus,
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
    const cdsc = normalizeCdscResults({
      body: {
        companyShareList: [
          { id: 99, name: 'Alpha Power Ltd', scrip: 'APL', isFileUploaded: true },
          { id: 100, name: 'Beta Bank Ltd', scrip: 'BBL', isFileUploaded: true },
        ],
      },
    });

    expect(cdsc[1].openDate).toBe('');
    expect(cdsc[1].closeDate).toBe('');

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

  it('normalizes ShareHub public-offering data.content shape including undated ComingSoon items', () => {
    const now = new Date('2026-12-23T06:00:00Z');
    const issues = normalizeIssues(
      {
        success: true,
        data: {
          content: [
            {
              id: 3855,
              symbol: 'KEF2',
              name: 'Kumari Equity Fund 2',
              type: 'MutualFund',
              status: 'ComingSoon',
              price: 10,
              minimumUnit: null,
              openingDate: '2027-01-05T00:00:00',
              closingDate: '2027-01-08T00:00:00',
              extendedClosingDate: '2027-01-19T00:00:00',
              issueManager: 'Kumari Capital Limited',
              isActive: true,
            },
            {
              id: 3637,
              symbol: 'SANIMAPNP',
              name: '8.25% Sanima Perpetual Non-cumulative Preference Share',
              type: 'BondOrDebenture',
              status: 'ComingSoon',
              price: 100,
              minimumUnit: null,
              openingDate: null,
              closingDate: null,
              issueManager: 'Muktinath Capital Limited',
              isActive: true,
            },
            {
              id: 9999,
              symbol: 'OLD',
              name: 'Inactive Entry',
              type: 'Ipo',
              isActive: false,
            },
          ],
        },
      },
      now,
    );

    expect(issues).toHaveLength(2);
    expect(issues[0]).toMatchObject({
      id: '3855',
      symbol: 'KEF2',
      type: 'MUTUAL_FUND',
      status: 'upcoming',
      openDate: '2027-01-05',
      closeDate: '2027-01-19',
      minShares: 100,
    });
    expect(issues[1]).toMatchObject({
      id: '3637',
      symbol: 'SANIMAPNP',
      type: 'DEBENTURE',
      status: 'upcoming',
      openDate: '',
      closeDate: '',
    });
  });

  it('normalizes ShareHub holiday data.content shape and ignores undated issues for calendar', () => {
    const events = normalizeCalendarEvents(
      {
        success: true,
        data: {
          content: [
            {
              id: 144,
              date: '2026-12-30T00:00:00',
              description: 'Tamu Lhosar',
              isActive: true,
            },
            {
              id: 145,
              date: '2026-12-31T00:00:00',
              description: 'Disabled Holiday',
              isActive: false,
            },
          ],
        },
      },
      [
        {
          id: '3637',
          companyName: 'Undated Pipeline',
          symbol: 'UND',
          type: 'DEBENTURE',
          status: 'upcoming',
          openDate: '',
          closeDate: '',
          sharePrice: 100,
          minShares: 10,
          resultAvailable: false,
        },
      ],
      'holiday',
      new Date('2026-12-23T06:00:00Z'),
    );

    expect(events).toEqual([
      {
        id: '144',
        title: 'Tamu Lhosar',
        date: '2026-12-30',
        type: 'holiday',
      },
    ]);
  });

  it('normalizes array and map LTP payloads', () => {
    expect(normalizeLtpMap({ prices: { nabil: '520.5', bad: 0 } })).toEqual({
      NABIL: 520.5,
    });
    expect(
      normalizeLtpMap({ data: [{ scrip: 'hdl', ltp: 1450 }] }),
    ).toEqual({ HDL: 1450 });
  });

  it('skips Proposed rows (e.g. DORDI with null openingDate)', () => {
    const now = new Date('2026-12-26T06:00:00Z');
    const issues = normalizeIssues(
      {
        data: {
          content: [
            {
              id: 4001,
              symbol: 'DORDI',
              name: 'Dordi Khola Jal Vidyut Company Ltd',
              type: 'Right',
              status: 'Proposed',
              openingDate: null,
              closingDate: null,
              isActive: true,
            },
            {
              id: 4002,
              symbol: 'PROP2',
              name: 'Proposed Case Variant',
              type: 'Ipo',
              status: 'proposed',
              openingDate: null,
              closingDate: null,
              isActive: true,
            },
            {
              id: 4003,
              symbol: 'APP',
              name: 'Approved Upcoming Co',
              type: 'Ipo',
              status: 'ComingSoon',
              openingDate: null,
              closingDate: null,
              isActive: true,
            },
          ],
        },
      },
      now,
    );

    expect(issues.map((i) => i.symbol)).toEqual(['APP']);
    expect(issues[0].status).toBe('upcoming');
  });

  it('treats unknown undated status as upcoming while preserving explicit open', () => {
    expect(normalizeIssueStatus('Unknown', '', '', false, '2026-12-26')).toBe(
      'upcoming',
    );
    expect(normalizeIssueStatus('open', '', '', false, '2026-12-26')).toBe(
      'open',
    );
    expect(
      normalizeIssueStatus('Unknown', '2026-12-25', '2026-12-28', false, '2026-12-26'),
    ).toBe('open');

    const issues = normalizeIssues(
      [
        {
          id: 'u-1',
          companyName: 'Unknown Status Pipeline',
          status: 'UnderReview',
          openingDate: null,
          closingDate: null,
        },
      ],
      new Date('2026-12-26T06:00:00Z'),
    );
    expect(issues).toHaveLength(1);
    expect(issues[0].status).toBe('upcoming');
  });

  it('computes Nepal calendar day (UTC+5:45) in nepalToday', () => {
    expect(nepalToday(new Date('2026-12-25T19:00:00Z'))).toBe('2026-12-26');
    expect(nepalToday(new Date('2026-12-25T18:14:59Z'))).toBe('2026-12-25');
    expect(nepalToday(new Date('2026-12-25T18:15:00Z'))).toBe('2026-12-26');
  });
});

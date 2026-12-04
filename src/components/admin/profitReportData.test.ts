import { describe, expect, it } from 'vitest';
import { addDays, isCurrentPeriod, periodBounds, periodLabel, presetRange, todayIst } from './profitReportData';

describe('profit report helpers', () => {
  it('labels a week by its Sunday-to-Saturday days, like partner weeks', () => {
    // 2026-11-30 is a Monday: the week runs Sun 29 Nov to Sat 5 Dec.
    expect(periodLabel('2026-11-30', 'week')).toBe('29 Nov – 5 Dec');
    expect(periodBounds('2026-11-30', 'week')).toEqual({ from: '2026-11-29', to: '2026-12-05' });
  });

  it('labels and bounds a month', () => {
    expect(periodLabel('2026-02-01', 'month')).toBe('Feb 2026');
    expect(periodBounds('2026-02-01', 'month')).toEqual({ from: '2026-02-01', to: '2026-02-28' });
    expect(periodBounds('2026-12-01', 'month')).toEqual({ from: '2026-12-01', to: '2026-12-31' });
  });

  it('builds "last N" ranges ending today', () => {
    expect(presetRange('week', 8, '2026-12-04')).toEqual({ from: '2026-10-16', to: '2026-12-04' });
    expect(presetRange('month', 6, '2026-12-04')).toEqual({ from: '2026-07-01', to: '2026-12-04' });
    expect(presetRange('month', 3, '2026-01-15')).toEqual({ from: '2025-11-01', to: '2026-01-15' });
  });

  it('knows which period is still running', () => {
    expect(isCurrentPeriod('2026-11-30', 'week', '2026-11-29')).toBe(true); // Sunday starts the week
    expect(isCurrentPeriod('2026-11-30', 'week', '2026-12-05')).toBe(true);
    expect(isCurrentPeriod('2026-11-30', 'week', '2026-12-06')).toBe(false);
    expect(isCurrentPeriod('2026-12-01', 'month', '2026-12-31')).toBe(true);
  });

  it('uses the IST date, not UTC', () => {
    // 20:00 UTC on 3 Dec is 01:30 IST on 4 Dec.
    expect(todayIst(new Date('2026-12-03T20:00:00Z'))).toBe('2026-12-04');
    expect(addDays('2026-12-31', 1)).toBe('2027-01-01');
  });
});

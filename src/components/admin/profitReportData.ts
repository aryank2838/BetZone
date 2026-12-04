/** Helpers for the owner's profit & loss report (admin_profit_report). */

export type ReportGroup = 'week' | 'month';

export interface ProfitPeriod {
  period: string;
  staked: number;
  paid_out: number;
  gaming_profit: number;
  bonuses: number;
  adjustments: number;
  partner_share: number;
  net_profit: number;
  deposits: number;
  withdrawals: number;
  net_cash: number;
}

export type ProfitTotals = Omit<ProfitPeriod, 'period'>;

export interface ProfitGame {
  game: string;
  staked: number;
  paid_out: number;
  gaming_profit: number;
  players: number;
}

export interface ProfitPlayer {
  user_id: string;
  name: string;
  staked: number;
  won: number;
  player_net: number;
  bets: number;
  return_ratio: number | null;
}

export interface ProfitReport {
  from: string;
  to: string;
  group: ReportGroup;
  periods: ProfitPeriod[];
  totals: ProfitTotals;
  games: ProfitGame[];
  top_winners: ProfitPlayer[];
  top_losers: ProfitPlayer[];
}

/** Today's date in IST as YYYY-MM-DD. */
export function todayIst(now: Date = new Date()): string {
  return now.toLocaleDateString('en-CA', { timeZone: 'Asia/Kolkata' });
}

const parse = (day: string) => new Date(`${day}T00:00:00Z`);
const format = (date: Date) => date.toISOString().slice(0, 10);

export function addDays(day: string, days: number): string {
  const date = parse(day);
  date.setUTCDate(date.getUTCDate() + days);
  return format(date);
}

/** The range for "last N weeks / months", ending today. The server widens it to whole periods. */
export function presetRange(group: ReportGroup, count: number, today: string = todayIst()): { from: string; to: string } {
  if (group === 'week') return { from: addDays(today, -7 * (count - 1)), to: today };
  const date = parse(today);
  date.setUTCDate(1);
  date.setUTCMonth(date.getUTCMonth() - (count - 1));
  return { from: format(date), to: today };
}

const MONTHS = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
const short = (day: string) => {
  const date = parse(day);
  return `${date.getUTCDate()} ${MONTHS[date.getUTCMonth()]}`;
};

/**
 * Weeks are labelled by their Monday but run Sunday to Saturday (as partner
 * weeks do): period 2026-11-30 (Mon) -> "29 Nov – 5 Dec" (Sun 29 Nov to Sat 5 Dec).
 */
export function periodLabel(period: string, group: ReportGroup): string {
  if (group === 'month') {
    const date = parse(period);
    return `${MONTHS[date.getUTCMonth()]} ${date.getUTCFullYear()}`;
  }
  return `${short(addDays(period, -1))} – ${short(addDays(period, 5))}`;
}

/** First and last IST day of a period. */
export function periodBounds(period: string, group: ReportGroup): { from: string; to: string } {
  if (group === 'week') return { from: addDays(period, -1), to: addDays(period, 5) };
  const end = parse(period);
  end.setUTCMonth(end.getUTCMonth() + 1);
  end.setUTCDate(0);
  return { from: period, to: format(end) };
}

/** Whether a period is still running, so its numbers will change. */
export function isCurrentPeriod(period: string, group: ReportGroup, today: string = todayIst()): boolean {
  if (group === 'month') return period.slice(0, 7) === today.slice(0, 7);
  return today >= addDays(period, -1) && today <= addDays(period, 5);
}

/** Daily Lottery: types for get_lottery() and helpers shared by the player and admin screens. */

export const PICK_COUNT = 3;
export const MAX_NUMBER = 30;

export type LotteryDrawState = 'open' | 'closed' | 'drawn' | 'void';
export type LotteryTicketStatus = 'open' | 'jackpot' | 'second' | 'lost' | 'refunded';

export interface LotteryTicket {
  id: string;
  numbers: number[];
  matches?: number | null;
  status?: LotteryTicketStatus;
  payout?: number;
}

export interface LotteryDraw {
  id: string;
  draw_date: string;
  state: LotteryDrawState;
  closes_at: string;
  draw_at: string;
  pick_count: number;
  max_number: number;
  ticket_price: number;
  must_win: boolean;
  seed_hash: string;
  seed: string | null;
  tickets_count: number;
  players: number;
  jackpot: number;
  second_prize: number;
  numbers: number[] | null;
  jackpot_winners: number | null;
  second_winners: number | null;
  jackpot_each: number | null;
  second_each: number | null;
  carried_out: number | null;
  void_reason: string | null;
  drawn_at: string | null;
  my_tickets: LotteryTicket[];
}

export interface LotteryResponse {
  enabled: boolean;
  max_tickets: number;
  must_win_after: number;
  rollover_streak: number;
  server_now: string;
  current: LotteryDraw | null;
  recent: LotteryDraw[];
}

/** "4-12-27, 3-9-30 +2" for a share message: at most 3 tickets, so a big order does not flood it. */
export function shareNumbers(tickets: number[][]): string {
  const shown = tickets.slice(0, 3).map((numbers) => numbers.join('-')).join(', ');
  return tickets.length > 3 ? `${shown} +${tickets.length - 3}` : shown;
}

/** A fresh random pick of 3 different numbers, sorted. */
export function quickPick(random: () => number = Math.random): number[] {
  const picked = new Set<number>();
  while (picked.size < PICK_COUNT) picked.add(1 + Math.floor(random() * MAX_NUMBER));
  return [...picked].sort((a, b) => a - b);
}

/** Adds or removes a number; returns the same list when it is already full. */
export function togglePick(current: number[], value: number): number[] {
  if (current.includes(value)) return current.filter((n) => n !== value);
  if (current.length >= PICK_COUNT) return current;
  return [...current, value].sort((a, b) => a - b);
}

export const ticketKey = (numbers: number[]) => [...numbers].sort((a, b) => a - b).join('-');

export function countMatches(ticket: number[], drawn: number[] | null): number {
  if (!drawn) return 0;
  return ticket.filter((n) => drawn.includes(n)).length;
}

/** Chance that one ticket matches exactly k of the 3 drawn numbers (3 picked from 30). */
export function matchOdds(k: 2 | 3): number {
  const choose = (n: number, r: number) => {
    let value = 1;
    for (let i = 0; i < r; i += 1) value = (value * (n - i)) / (i + 1);
    return value;
  };
  const total = choose(MAX_NUMBER, PICK_COUNT);
  return (choose(PICK_COUNT, k) * choose(MAX_NUMBER - PICK_COUNT, PICK_COUNT - k)) / total;
}

/** "1 in 4,060" */
export const oneIn = (chance: number) => Math.round(1 / chance);

async function sha256Hex(text: string): Promise<string> {
  const digest = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(text));
  return [...new Uint8Array(digest)].map((byte) => byte.toString(16).padStart(2, '0')).join('');
}

/** The numbers a seed gives, exactly as the server draws them (lottery_numbers_from_seed). */
export async function numbersFromSeed(seed: string, count = PICK_COUNT, max = MAX_NUMBER): Promise<number[]> {
  const limit = Math.floor(4294967296 / max) * max;
  const numbers: number[] = [];
  for (let i = 0; numbers.length < count; i += 1) {
    if (i > 10000) throw new Error('Could not draw numbers');
    const value = parseInt((await sha256Hex(`${seed}:${i}`)).slice(0, 8), 16);
    if (value >= limit) continue;
    const n = (value % max) + 1;
    if (!numbers.includes(n)) numbers.push(n);
  }
  return numbers;
}

/** Checks a finished draw: the seed matches the hash shown before sales closed, and gives these numbers. */
export async function verifyDraw(draw: Pick<LotteryDraw, 'seed' | 'seed_hash' | 'numbers' | 'pick_count' | 'max_number'>): Promise<boolean> {
  if (!draw.seed || !draw.numbers) return false;
  if ((await sha256Hex(draw.seed)) !== draw.seed_hash) return false;
  const numbers = await numbersFromSeed(draw.seed, draw.pick_count, draw.max_number);
  return ticketKey(numbers) === ticketKey(draw.numbers);
}

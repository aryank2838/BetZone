/**
 * Fake Daily Lottery for the local preview (dev only, see lotteryApi.ts).
 * Nothing touches the database. A short cycle runs so the whole flow can be
 * seen in a few minutes: sales close 2 minutes after a draw opens and the draw
 * runs 30 seconds later, then the next draw opens. Other "players" buy
 * tickets in the background so the jackpot grows.
 */
import { countMatches, numbersFromSeed, type LotteryDraw, type LotteryResponse, type LotteryTicket } from '@/lib/lottery';

const SALES_MS = 2 * 60_000;
const DRAW_DELAY_MS = 30_000;
const PRICE = 10;
const HOUSE = 0.2;
const SECOND = 0.3;

interface PreviewState {
  current: LotteryDraw & { sales: number; carried_in: number };
  recent: LotteryDraw[];
  streak: number;
  lastTick: number;
}

let state: PreviewState | null = null;
let counter = 0;

async function sha256Hex(text: string): Promise<string> {
  const digest = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(text));
  return [...new Uint8Array(digest)].map((byte) => byte.toString(16).padStart(2, '0')).join('');
}

const randomSeed = () => [...crypto.getRandomValues(new Uint8Array(30))].map((b) => b.toString(16).padStart(2, '0')).join('');
const istDate = (ms: number) => new Date(ms + 5.5 * 3600_000).toISOString().slice(0, 10);

async function newDraw(openMs: number, carriedIn: number, mustWin: boolean): Promise<PreviewState['current']> {
  const seed = randomSeed();
  counter += 1;
  return {
    id: `preview-${counter}`,
    draw_date: istDate(openMs + SALES_MS),
    state: 'open',
    closes_at: new Date(openMs + SALES_MS).toISOString(),
    draw_at: new Date(openMs + SALES_MS + DRAW_DELAY_MS).toISOString(),
    pick_count: 3,
    max_number: 30,
    ticket_price: PRICE,
    must_win: mustWin,
    seed_hash: await sha256Hex(seed),
    seed,
    tickets_count: 0,
    players: 0,
    jackpot: carriedIn,
    second_prize: 0,
    numbers: null,
    jackpot_winners: null,
    second_winners: null,
    jackpot_each: null,
    second_each: null,
    carried_out: null,
    void_reason: null,
    drawn_at: null,
    my_tickets: [],
    sales: 0,
    carried_in: carriedIn,
  };
}

/** Other players' tickets: a few at a time. */
function addCrowd(draw: PreviewState['current'], tickets: number, players: number) {
  draw.tickets_count += tickets;
  draw.players += players;
  draw.sales += tickets * PRICE;
  draw.second_prize = Math.floor(draw.sales * SECOND);
  draw.jackpot = draw.sales - Math.floor(draw.sales * HOUSE) - draw.second_prize + draw.carried_in;
}

/** A finished past draw, with the numbers really coming from its seed. */
async function pastDraw(daysAgo: number, jackpot: number, tickets: number, mine: number[][], jackpotWinners = 0): Promise<LotteryDraw> {
  const seed = randomSeed();
  const numbers = await numbersFromSeed(seed);
  const at = Date.now() - daysAgo * 86_400_000;
  const sales = tickets * PRICE;
  const secondPool = Math.floor(sales * SECOND);
  const secondWinners = Math.max(1, Math.round(tickets / 50));
  // Show one of the player's tickets winning match-2 in the latest draw.
  const myTickets: LotteryTicket[] = mine.map((picked, i) => {
    let ticket = picked;
    if (i === 0 && daysAgo === 1) {
      const third = Array.from({ length: 30 }, (_, k) => k + 1).find((n) => !numbers.includes(n)) ?? 30;
      ticket = [numbers[0], numbers[1], third].sort((a, b) => a - b);
    }
    const matches = countMatches(ticket, numbers);
    const payout = matches === 2 ? Math.floor(secondPool / secondWinners) : matches === 3 ? jackpot : 0;
    return { id: `past-${daysAgo}-${i}`, numbers: ticket, matches, status: payout > 0 ? (matches === 3 ? 'jackpot' : 'second') : 'lost', payout };
  });
  return {
    id: `past-${daysAgo}`,
    draw_date: istDate(at),
    state: 'drawn',
    closes_at: new Date(at - 5 * 60_000).toISOString(),
    draw_at: new Date(at).toISOString(),
    pick_count: 3,
    max_number: 30,
    ticket_price: PRICE,
    must_win: false,
    seed_hash: await sha256Hex(seed),
    seed,
    tickets_count: tickets,
    players: Math.round(tickets / 3),
    jackpot,
    second_prize: secondPool,
    numbers,
    jackpot_winners: jackpotWinners,
    second_winners: secondWinners,
    jackpot_each: jackpotWinners ? Math.floor(jackpot / jackpotWinners) : 0,
    second_each: Math.floor(secondPool / secondWinners),
    carried_out: jackpotWinners ? 0 : jackpot,
    void_reason: null,
    drawn_at: new Date(at).toISOString(),
    my_tickets: myTickets,
  };
}

async function init(): Promise<PreviewState> {
  const recent = [
    await pastDraw(1, 14_820, 238, [[4, 11, 27], [2, 9, 30]]),
    await pastDraw(2, 11_360, 205, [[7, 15, 22]]),
    await pastDraw(3, 9_240, 196, []),
    await pastDraw(4, 21_570, 312, [[1, 2, 3]], 1),
  ];
  const current = await newDraw(Date.now() - 20_000, recent[0].carried_out ?? 0, false);
  addCrowd(current, 186, 57);
  return { current, recent, streak: 3, lastTick: Date.now() };
}

async function settle(s: PreviewState) {
  const draw = s.current;
  const numbers = await numbersFromSeed(draw.seed ?? '');
  const crowdSecond = Math.round(draw.tickets_count / 50);
  const mine = draw.my_tickets.map((ticket) => ({ ...ticket, matches: countMatches(ticket.numbers, numbers) }));
  const mySecond = mine.filter((ticket) => ticket.matches === 2).length;
  const myJackpot = mine.filter((ticket) => ticket.matches === 3).length;
  const secondWinners = crowdSecond + mySecond;
  const secondEach = secondWinners ? Math.floor(draw.second_prize / secondWinners) : 0;
  const jackpotEach = myJackpot ? Math.floor(draw.jackpot / myJackpot) : 0;
  const finished: LotteryDraw = {
    ...draw,
    state: 'drawn',
    numbers,
    jackpot_winners: myJackpot,
    second_winners: secondWinners,
    jackpot_each: jackpotEach,
    second_each: secondEach,
    carried_out: myJackpot ? 0 : draw.jackpot,
    drawn_at: new Date().toISOString(),
    my_tickets: mine.map((ticket) => {
      const payout = ticket.matches === 3 ? jackpotEach : ticket.matches === 2 ? secondEach : 0;
      return { ...ticket, payout, status: payout > 0 ? (ticket.matches === 3 ? 'jackpot' : 'second') : 'lost' };
    }),
  };
  s.recent = [finished, ...s.recent].slice(0, 10);
  s.streak = myJackpot ? 0 : s.streak + 1;
  s.current = await newDraw(Date.now(), finished.carried_out ?? 0, s.streak >= 30);
  addCrowd(s.current, 12, 9);
}

export async function previewGetLottery(): Promise<LotteryResponse> {
  state ??= await init();
  const now = Date.now();
  if (now >= Date.parse(state.current.draw_at)) {
    await settle(state);
  } else if (now < Date.parse(state.current.closes_at)) {
    // Someone buys a few tickets every few seconds.
    const seconds = Math.floor((now - state.lastTick) / 1000);
    if (seconds > 0) addCrowd(state.current, Math.min(40, Math.round(seconds * (0.4 + Math.random()))), Math.random() < 0.5 ? 1 : 0);
  } else {
    state.current.state = 'closed';
  }
  state.lastTick = now;
  return {
    enabled: true,
    max_tickets: 50,
    must_win_after: 30,
    rollover_streak: state.streak,
    server_now: new Date().toISOString(),
    // Like the server: the seed stays secret until the draw is done.
    current: { ...state.current, seed: null },
    recent: state.recent,
  };
}

export async function previewBuy(tickets: number[][]): Promise<{ draw: LotteryDraw }> {
  state ??= await init();
  if (state.current.state !== 'open' || Date.now() >= Date.parse(state.current.closes_at)) {
    throw new Error('Ticket sales for this draw are closed.');
  }
  if (state.current.my_tickets.length + tickets.length > 50) {
    throw new Error('You can buy at most 50 tickets for one draw.');
  }
  for (const numbers of tickets) {
    state.current.my_tickets.push({ id: `mine-${Date.now()}-${Math.random()}`, numbers: [...numbers].sort((a, b) => a - b) });
  }
  if (state.current.my_tickets.length === tickets.length) state.current.players += 1;
  addCrowd(state.current, tickets.length, 0);
  return { draw: state.current };
}

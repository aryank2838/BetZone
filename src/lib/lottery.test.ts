import { describe, expect, it } from 'vitest';
import { countMatches, matchOdds, numbersFromSeed, oneIn, quickPick, shareNumbers, ticketKey, togglePick, verifyDraw } from './lottery';

async function sha256Hex(text: string) {
  const digest = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(text));
  return [...new Uint8Array(digest)].map((b) => b.toString(16).padStart(2, '0')).join('');
}

describe('quickPick', () => {
  it('gives 3 different sorted numbers from 1 to 30', () => {
    for (let i = 0; i < 200; i += 1) {
      const pick = quickPick();
      expect(pick).toHaveLength(3);
      expect(new Set(pick).size).toBe(3);
      expect(pick.every((n) => n >= 1 && n <= 30)).toBe(true);
      expect([...pick].sort((a, b) => a - b)).toEqual(pick);
    }
  });
});

describe('togglePick', () => {
  it('adds, removes and stops at 3', () => {
    expect(togglePick([], 5)).toEqual([5]);
    expect(togglePick([5, 9], 1)).toEqual([1, 5, 9]);
    expect(togglePick([1, 5, 9], 12)).toEqual([1, 5, 9]);
    expect(togglePick([1, 5, 9], 5)).toEqual([1, 9]);
  });
});

describe('odds', () => {
  it('matches 3 of 3 from 30 is 1 in 4060, matches 2 is 1 in 50', () => {
    expect(oneIn(matchOdds(3))).toBe(4060);
    expect(oneIn(matchOdds(2))).toBe(50);
  });
});

describe('countMatches and ticketKey', () => {
  it('counts shared numbers in any order', () => {
    expect(countMatches([3, 7, 21], [21, 3, 30])).toBe(2);
    expect(countMatches([3, 7, 21], null)).toBe(0);
    expect(ticketKey([21, 3, 7])).toBe('3-7-21');
  });
});

describe('fair draw check', () => {
  it('is repeatable from the seed', async () => {
    const a = await numbersFromSeed('abc123');
    expect(a).toHaveLength(3);
    expect(new Set(a).size).toBe(3);
    expect(await numbersFromSeed('abc123')).toEqual(a);
  });

  it('accepts the real numbers and rejects anything else', async () => {
    const seed = 'f1e2d3c4b5a69788f1e2d3c4b5a69788f1e2d3c4b5a69788f1e2d3c4b5a6';
    const numbers = await numbersFromSeed(seed);
    const base = { seed, seed_hash: await sha256Hex(seed), numbers, pick_count: 3, max_number: 30 };
    expect(await verifyDraw(base)).toBe(true);
    expect(await verifyDraw({ ...base, numbers: [...numbers].reverse() })).toBe(true);
    const other = [1, 2, 3].every((n) => numbers.includes(n)) ? [4, 5, 6] : [1, 2, 3];
    expect(await verifyDraw({ ...base, numbers: other })).toBe(false);
    expect(await verifyDraw({ ...base, seed_hash: '0'.repeat(64) })).toBe(false);
    expect(await verifyDraw({ ...base, seed: null })).toBe(false);
  });
});

describe('shareNumbers', () => {
  it('lists up to 3 tickets and counts the rest', () => {
    expect(shareNumbers([[4, 12, 27]])).toBe('4-12-27');
    expect(shareNumbers([[1, 2, 3], [4, 5, 6], [7, 8, 9], [10, 11, 12], [13, 14, 15]])).toBe('1-2-3, 4-5-6, 7-8-9 +2');
  });
});

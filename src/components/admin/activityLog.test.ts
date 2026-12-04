import { describe, expect, it } from 'vitest';
import { ACTIVITY_CATEGORIES, actorLabel, describeAction, type ActivityRow } from './activityLog';

const row = (overrides: Partial<ActivityRow>): ActivityRow => ({
  id: 1, created_at: '2026-12-04T10:00:00Z', action: 'approve_add_funds',
  actor_id: 'a1', actor_name: 'Elrio', actor_is_owner: false,
  subject_id: 'u1', subject_name: 'Vedhant', amount: null, game: null, round_date: null, metadata: {},
  ...overrides,
});

describe('describeAction', () => {
  it('describes deposits and withdrawals with amount, UTR and UPI', () => {
    expect(describeAction(row({ amount: 250, metadata: { payment_ref: '633841142361', first_deposit_bonus: 0 } })))
      .toBe('Approved deposit of ₹250 · UTR 633841142361');
    expect(describeAction(row({ action: 'reject_add_funds', amount: 100, metadata: { payment_ref: '5698', reason: 'No payment received' } })))
      .toBe('Rejected deposit of ₹100 · UTR 5698 · reason: No payment received');
    expect(describeAction(row({ action: 'approve_withdrawal', amount: 400, metadata: { upi_id: 'v@okicici' } })))
      .toBe('Approved withdrawal of ₹400 to v@okicici');
  });

  it('describes balance adjustments with sign, new balance and reason', () => {
    expect(describeAction(row({ action: 'adjust_wallet', amount: -200, metadata: { reason: 'Duplicate credit', new_balance: 300 } })))
      .toBe('Changed wallet by -200 (now 300) · reason: Duplicate credit');
  });

  it('describes an automatic result with its payout', () => {
    const auto = row({
      action: 'post_close_result', actor_id: null, actor_name: null, game: 'kalyan', round_date: '2026-12-03',
      metadata: { patti: '467', digit: '7', payout: { total_paid: 450, winners: 1 } },
    });
    expect(describeAction(auto)).toBe('Posted kalyan close result for 2026-12-03: 467-7 · paid ₹450 to 1 winner');
    expect(actorLabel(auto)).toBe('Automatic');
  });

  it('describes settings and UPI list changes', () => {
    expect(describeAction(row({ action: 'set_setting', metadata: { key: 'winners_ticker', value: 'off' } })))
      .toBe('Changed winners ticker to “off”');
    expect(describeAction(row({ action: 'set_deposit_upis', metadata: { after: [
      { upi_id: 'ab@ybl', active: true, daily_limit: 50000 }, { upi_id: 'cd@okaxis', active: false },
    ] } }))).toBe('Saved deposit UPI IDs: ab@ybl limit ₹50,000, cd@okaxis (off)');
  });

  it('marks the owner and falls back for unknown actions', () => {
    expect(actorLabel(row({ actor_name: 'Aryan', actor_is_owner: true }))).toBe('Aryan (owner)');
    expect(describeAction(row({ action: 'something_new' }))).toBe('something new');
  });

  it('puts every action in at most one category', () => {
    const seen = ACTIVITY_CATEGORIES.flatMap((category) => category.actions);
    expect(new Set(seen).size).toBe(seen.length);
  });
});

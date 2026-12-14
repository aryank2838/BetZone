import { afterEach, describe, expect, it, vi } from 'vitest';
import { cleanup, fireEvent, render, screen } from '@testing-library/react';
import LotteryPage from '@/components/LotteryPage';

const { getLotteryMock, getPurchaseMock, buyLotteryMock, authState } = vi.hoisted(() => ({
  getLotteryMock: vi.fn(),
  getPurchaseMock: vi.fn(),
  buyLotteryMock: vi.fn(),
  authState: { user: { id: 'user-1' }, points: 15, wallet: 0 },
}));

vi.mock('@/lib/lotteryApi', () => ({
  getLottery: getLotteryMock,
  getLotteryPurchase: getPurchaseMock,
  buyLotteryTickets: buyLotteryMock,
  isLotteryPreview: () => false,
}));
vi.mock('@/lib/auth', () => ({
  useAuth: () => ({ user: authState.user, profile: authState, refreshProfile: vi.fn() }),
}));
vi.mock('@/lib/useVisibleInterval', () => ({ useVisibleInterval: () => undefined }));
vi.mock('@/lib/useCountUp', () => ({ useCountUp: (value: number) => value }));
vi.mock('@/components/ReferralCard', () => ({ useMyReferral: () => null }));
vi.mock('@/components/PushNotifications', () => ({ PushPrompt: () => null }));
vi.mock('@/components/WinnersTicker', () => ({ default: () => null }));
vi.mock('@/components/ui/toastContext', () => ({ useToast: () => ({ show: vi.fn() }) }));

function lotteryData() {
  const closesAt = new Date(Date.now() + 60 * 60_000).toISOString();
  const drawAt = new Date(Date.now() + 65 * 60_000).toISOString();
  return {
    enabled: true,
    max_tickets: 10,
    must_win_after: 5,
    rollover_streak: 0,
    server_now: new Date().toISOString(),
    current: {
      id: 'draw-1',
      draw_date: '2026-12-14',
      state: 'open' as const,
      closes_at: closesAt,
      draw_at: drawAt,
      pick_count: 3,
      max_number: 30,
      ticket_price: 10,
      must_win: false,
      seed_hash: '0'.repeat(64),
      seed: null,
      tickets_count: 0,
      players: 0,
      jackpot: 0,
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
    },
    recent: [],
  };
}

afterEach(() => {
  cleanup();
  vi.clearAllMocks();
  sessionStorage.removeItem('betzone_lottery_pending_purchase');
  authState.points = 15;
  authState.wallet = 0;
  getPurchaseMock.mockResolvedValue({ status: 'not_found' });
});

async function addOneTicket() {
  fireEvent.click(await screen.findByRole('button', { name: '1' }));
  fireEvent.click(screen.getByRole('button', { name: '2' }));
  fireEvent.click(screen.getByRole('button', { name: '3' }));
  fireEvent.click(screen.getByRole('button', { name: 'Add ticket' }));
  return screen.findByText('Total cost');
}

describe('LotteryPage checkout summary', () => {
  it('shows the ticket cost and remaining balance before confirming a purchase', async () => {
    getLotteryMock.mockResolvedValue(lotteryData());
    render(<LotteryPage onBack={vi.fn()} onAddFunds={vi.fn()} />);

    await addOneTicket();

    expect(screen.getByText('1 ticket × ₹10')).toBeInTheDocument();
    expect(screen.getByText('₹10', { selector: 'dd' })).toBeInTheDocument();
    expect(screen.getByText('Balance after purchase')).toBeInTheDocument();
    expect(screen.getByText('Play balance: ₹5 · Withdrawable balance: ₹0')).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Buy 1 ticket · ₹10' })).toBeEnabled();
  });

  it('shows the shortfall and disables checkout when the balance is insufficient', async () => {
    authState.points = 5;
    getLotteryMock.mockResolvedValue(lotteryData());
    render(<LotteryPage onBack={vi.fn()} onAddFunds={vi.fn()} />);

    await addOneTicket();

    expect(screen.getByText('Not enough balance · short by ₹5')).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Buy 1 ticket · ₹10' })).toBeDisabled();
  });

  it('checks status after a network error and safely retries with the same request ID', async () => {
    getLotteryMock.mockResolvedValue(lotteryData());
    getPurchaseMock.mockResolvedValue({ status: 'not_found' });
    buyLotteryMock
      .mockRejectedValueOnce(new Error('Failed to fetch'))
      .mockResolvedValueOnce({ draw: lotteryData().current });
    render(<LotteryPage onBack={vi.fn()} onAddFunds={vi.fn()} />);

    await addOneTicket();
    fireEvent.click(screen.getByRole('button', { name: 'Buy 1 ticket · ₹10' }));
    expect(await screen.findAllByText(/couldn't confirm this purchase/i)).not.toHaveLength(0);
    expect(getPurchaseMock).toHaveBeenCalledWith(expect.any(String));

    fireEvent.click(screen.getByRole('button', { name: 'Retry safely · ₹10' }));
    await vi.waitFor(() => expect(buyLotteryMock).toHaveBeenCalledTimes(2));
    expect(buyLotteryMock.mock.calls[0][2]).toBe(buyLotteryMock.mock.calls[1][2]);
    await vi.waitFor(() => {
      expect(screen.queryByRole('button', { name: /Retry safely/ })).not.toBeInTheDocument();
    });
  });
});

import { afterEach, describe, expect, it, vi } from 'vitest';
import { cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react';
import ProfitReport from '@/components/admin/ProfitReport';

const { rpcMock } = vi.hoisted(() => ({ rpcMock: vi.fn() }));
vi.mock('@/lib/supabase', () => ({ supabase: { rpc: rpcMock } }));

afterEach(() => {
  cleanup();
  vi.clearAllMocks();
});

const period = (p: string, net: number) => ({
  period: p, staked: 1000, paid_out: 600, gaming_profit: 400, bonuses: 50, adjustments: 0, partner_share: 0,
  net_profit: net, deposits: 2000, withdrawals: 500, net_cash: 1500,
});

const report = {
  from: '2026-11-22', to: '2026-12-05', group: 'week',
  periods: [period('2026-11-23', -120), period('2026-11-30', 350)],
  totals: {
    staked: 2000, paid_out: 1200, gaming_profit: 800, bonuses: 100, adjustments: 0, partner_share: 132,
    net_profit: 568, deposits: 4000, withdrawals: 1000, net_cash: 3000,
  },
  games: [{ game: 'football', staked: 500, paid_out: 700, gaming_profit: -200, players: 3 }],
  top_winners: [{ user_id: 'u1', name: 'Rajat', staked: 300, won: 900, player_net: 600, bets: 12, return_ratio: 3 }],
  top_losers: [],
};

describe('ProfitReport', () => {
  it('loads the last 8 weeks and shows totals, periods, games and players', async () => {
    rpcMock.mockResolvedValue({ data: report, error: null });
    render(<ProfitReport />);
    await screen.findAllByText('Net profit');
    expect(rpcMock).toHaveBeenCalledWith('admin_profit_report', expect.objectContaining({ p_group: 'week' }));
    expect(screen.getAllByText('₹568').length).toBeGreaterThan(0);
    expect(screen.getByText('22 Nov – 28 Nov')).toBeInTheDocument();
    expect(screen.getByText('Football')).toBeInTheDocument();
    expect(screen.getByText('Rajat')).toBeInTheDocument();
    expect(screen.getByText('None in this range.')).toBeInTheDocument();
    // One bar per week, each named for screen readers.
    expect(screen.getByRole('button', { name: '29 Nov – 5 Dec: net ₹350' })).toBeInTheDocument();
    expect(screen.getByRole('button', { name: '22 Nov – 28 Nov: net −₹120' })).toBeInTheDocument();
  });

  it('switches to monthly', async () => {
    rpcMock.mockResolvedValue({ data: report, error: null });
    render(<ProfitReport />);
    await screen.findAllByText('Net profit');
    fireEvent.click(screen.getByRole('radio', { name: 'Monthly' }));
    await waitFor(() => expect(rpcMock).toHaveBeenLastCalledWith('admin_profit_report', expect.objectContaining({ p_group: 'month' })));
  });

  it('shows the server error', async () => {
    rpcMock.mockResolvedValue({ data: null, error: { message: 'Only the owner can do this' } });
    render(<ProfitReport />);
    expect(await screen.findByRole('alert')).toBeInTheDocument();
  });
});

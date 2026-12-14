import { afterEach, describe, expect, it, vi } from 'vitest';
import { cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react';
import LotteryTab from '@/components/admin/LotteryTab';

const { rpcMock } = vi.hoisted(() => ({ rpcMock: vi.fn() }));

vi.mock('@/lib/supabase', () => ({ supabase: { rpc: rpcMock } }));
vi.mock('@/components/ui/toastContext', () => ({ useToast: () => ({ show: vi.fn() }) }));

afterEach(() => {
  cleanup();
  vi.clearAllMocks();
});

describe('LotteryTab', () => {
  it('shows rejected admin actions and clears the busy state', async () => {
    rpcMock.mockImplementation((name: string) => {
      if (name === 'admin_get_lottery') {
        return Promise.resolve({
          data: {
            settings: {
              enabled: false,
              ticket_price: 10,
              house_percent: 20,
              second_percent: 20,
              close_time: '20:00:00',
              max_tickets: 10,
              must_win_after: 5,
              carry: 0,
              rollover_streak: 0,
              updated_at: '2026-12-14T00:00:00Z',
            },
            current: null,
            history: [],
            totals: { draws: 0, sales: 0, house_take: 0, house_added: 0 },
          },
          error: null,
        });
      }
      return Promise.reject(new Error('Failed to fetch'));
    });

    render(<LotteryTab canManage />);
    const toggle = await screen.findByRole('button', { name: 'Turn on the lottery' });
    fireEvent.click(toggle);

    await waitFor(() => expect(screen.getByRole('alert')).toHaveTextContent(/offline/i));
    expect(toggle).toBeEnabled();
  });
});

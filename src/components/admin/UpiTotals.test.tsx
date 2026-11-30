import { afterEach, describe, expect, it, vi } from 'vitest';
import { cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react';
import { UpiTotals } from '@/components/admin/RequestsTab';

const { rpcMock } = vi.hoisted(() => ({ rpcMock: vi.fn() }));

vi.mock('@/lib/supabase', () => ({ supabase: { rpc: rpcMock } }));

afterEach(() => {
  cleanup();
  vi.clearAllMocks();
});

const filter = { status: '', from: '2026-11-01', to: '2026-11-30', search: '' };

describe('deposits by UPI ID', () => {
  it('shows the total for each UPI ID in the date range and filters on tap', async () => {
    rpcMock.mockResolvedValue({
      data: [
        { upi: 'shop@okaxis', approved_amount: 25000, approved_count: 12, pending_amount: 500, pending_count: 1, rejected_amount: 0, rejected_count: 0, last_deposit_at: '2026-11-29T10:00:00Z' },
        { upi: null, approved_amount: 3000, approved_count: 2, pending_amount: 0, pending_count: 0, rejected_amount: 0, rejected_count: 0, last_deposit_at: '2026-11-02T10:00:00Z' },
      ],
      error: null,
    });
    const onSelect = vi.fn();
    render(<UpiTotals filter={filter} refreshKey={1} onSelect={onSelect} />);

    // Closed at first: just a button, nothing loaded yet.
    expect(rpcMock).not.toHaveBeenCalled();
    fireEvent.click(screen.getByRole('button', { name: 'Deposits by UPI ID' }));

    expect(await screen.findByText('shop@okaxis')).toBeInTheDocument();
    expect(rpcMock).toHaveBeenCalledWith('admin_deposits_by_upi', { p_from: '2026-11-01', p_to: '2026-11-30' });
    expect(screen.getByText('₹25,000')).toBeInTheDocument();
    expect(screen.getByText('12 approved')).toBeInTheDocument();
    expect(screen.getByText(/Not recorded/)).toBeInTheDocument();

    fireEvent.click(screen.getByRole('button', { name: 'Show deposits paid to shop@okaxis' }));
    await waitFor(() => expect(onSelect).toHaveBeenCalledWith('shop@okaxis'));
  });
});

import { afterEach, describe, expect, it, vi } from 'vitest';
import { cleanup, fireEvent, render, screen, waitFor, within } from '@testing-library/react';
import DepositUpiList from '@/components/admin/DepositUpiList';

const { rpcMock } = vi.hoisted(() => ({ rpcMock: vi.fn() }));

vi.mock('@/lib/supabase', () => ({ supabase: { rpc: rpcMock } }));

afterEach(() => {
  cleanup();
  vi.clearAllMocks();
});

function mockList(rows: Array<{ upi_id: string; active: boolean }>) {
  rpcMock.mockImplementation((name: string, args?: { p_upis?: unknown }) => {
    if (name === 'admin_list_deposit_upis') return Promise.resolve({ data: rows, error: null });
    if (name === 'admin_save_deposit_upis') return Promise.resolve({ data: args?.p_upis, error: null });
    return Promise.resolve({ data: null, error: null });
  });
}

describe('DepositUpiList', () => {
  it('adds a UPI ID, turns one off, and saves the list in order after typing CHANGE UPI', async () => {
    mockList([{ upi_id: 'ab@ybl', active: true }]);
    render(<DepositUpiList />);
    await screen.findByText('ab@ybl');

    fireEvent.change(screen.getByLabelText('New UPI ID'), { target: { value: 'bc@okaxis' } });
    fireEvent.click(screen.getByRole('button', { name: /Add/ }));
    fireEvent.click(screen.getByRole('switch', { name: 'ab@ybl on' }));
    fireEvent.click(screen.getByRole('button', { name: 'Save UPI IDs' }));

    const dialog = screen.getByRole('alertdialog');
    const confirm = within(dialog).getByRole('button', { name: 'Save UPI IDs' });
    expect(confirm).toBeDisabled();
    fireEvent.change(within(dialog).getByRole('textbox'), { target: { value: 'CHANGE UPI' } });
    fireEvent.click(confirm);

    await waitFor(() => expect(rpcMock).toHaveBeenCalledWith('admin_save_deposit_upis', {
      p_upis: [{ upi_id: 'ab@ybl', active: false, daily_limit: null }, { upi_id: 'bc@okaxis', active: true, daily_limit: null }],
    }));
    expect(await screen.findByText('Deposit UPI IDs saved.')).toBeInTheDocument();
  });

  it('rejects a badly formed or duplicate UPI ID', async () => {
    mockList([{ upi_id: 'ab@ybl', active: true }]);
    render(<DepositUpiList />);
    await screen.findByText('ab@ybl');

    fireEvent.change(screen.getByLabelText('New UPI ID'), { target: { value: 'not-a-upi' } });
    fireEvent.click(screen.getByRole('button', { name: /Add/ }));
    expect(screen.getByRole('alert')).toHaveTextContent('username@provider');

    fireEvent.change(screen.getByLabelText('New UPI ID'), { target: { value: 'AB@ybl' } });
    fireEvent.click(screen.getByRole('button', { name: /Add/ }));
    expect(screen.getByRole('alert')).toHaveTextContent('already in the list');
  });

  it('will not save with every UPI ID turned off', async () => {
    mockList([{ upi_id: 'ab@ybl', active: true }]);
    render(<DepositUpiList />);
    await screen.findByText('ab@ybl');

    fireEvent.click(screen.getByRole('switch', { name: 'ab@ybl on' }));
    fireEvent.click(screen.getByRole('button', { name: 'Save UPI IDs' }));
    expect(screen.getByRole('alert')).toHaveTextContent('At least one UPI ID must be on');
    expect(rpcMock).not.toHaveBeenCalledWith('admin_save_deposit_upis', expect.anything());
  });

  it('shows today\'s total, flags an ID at its limit, and saves a new daily limit', async () => {
    rpcMock.mockImplementation((name: string, args?: { p_upis?: unknown }) => {
      if (name === 'admin_list_deposit_upis') {
        return Promise.resolve({ data: [
          { upi_id: 'ab@ybl', active: true, daily_limit: 1000, today_total: 1200, available: false },
          { upi_id: 'cd@okaxis', active: true, daily_limit: null, today_total: 300, available: true },
        ], error: null });
      }
      if (name === 'admin_save_deposit_upis') return Promise.resolve({ data: args?.p_upis, error: null });
      return Promise.resolve({ data: null, error: null });
    });
    render(<DepositUpiList />);
    await screen.findByText('ab@ybl');
    expect(screen.getByTestId('upi-today-0')).toHaveTextContent('Today: ₹1,200 of ₹1,000');
    expect(screen.getByTestId('upi-today-0')).toHaveTextContent('Limit reached');
    expect(screen.getByTestId('upi-today-1')).toHaveTextContent('Today: ₹300');
    expect(screen.getByTestId('upi-today-1')).not.toHaveTextContent('Limit reached');

    fireEvent.change(screen.getByLabelText('Daily limit for cd@okaxis'), { target: { value: '50,000' } });
    fireEvent.click(screen.getByRole('button', { name: 'Save UPI IDs' }));
    const dialog = screen.getByRole('alertdialog');
    expect(dialog).toHaveTextContent('cd@okaxis · On · limit ₹50,000/day');
    fireEvent.click(within(dialog).getByRole('button', { name: 'Save UPI IDs' }));
    await waitFor(() => expect(rpcMock).toHaveBeenCalledWith('admin_save_deposit_upis', {
      p_upis: [{ upi_id: 'ab@ybl', active: true, daily_limit: 1000 }, { upi_id: 'cd@okaxis', active: true, daily_limit: 50000 }],
    }));
  });

  it('warns when every active UPI ID has reached its limit', async () => {
    rpcMock.mockImplementation(() => Promise.resolve({ data: [
      { upi_id: 'ab@ybl', active: true, daily_limit: 1000, today_total: 1000, available: false },
      { upi_id: 'cd@okaxis', active: false, daily_limit: null, today_total: 0, available: false },
    ], error: null }));
    render(<DepositUpiList />);
    await screen.findByText('ab@ybl');
    expect(screen.getByRole('alert')).toHaveTextContent("players can't add money until midnight");
  });

  it('shows a long UPI ID in full, not cut short, and previews the one being typed', async () => {
    const long = 'aryankauthankar7-3.business.payments@okaxis';
    mockList([{ upi_id: long, active: true }]);
    render(<DepositUpiList />);
    const shown = await screen.findByText(long);
    expect(shown.className).toContain('break-all');
    expect(shown.className).not.toContain('truncate');

    fireEvent.change(screen.getByLabelText('New UPI ID'), { target: { value: '  another.long.upi.id@ybl ' } });
    expect(screen.getByTestId('new-upi-preview')).toHaveTextContent("You're adding: another.long.upi.id@ybl");
  });
});

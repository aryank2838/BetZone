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
      p_upis: [{ upi_id: 'ab@ybl', active: false }, { upi_id: 'bc@okaxis', active: true }],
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
});

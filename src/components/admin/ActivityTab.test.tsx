import { afterEach, describe, expect, it, vi } from 'vitest';
import { cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react';
import ActivityTab from '@/components/admin/ActivityTab';

const { rpcMock } = vi.hoisted(() => ({ rpcMock: vi.fn() }));
vi.mock('@/lib/supabase', () => ({ supabase: { rpc: rpcMock } }));

afterEach(() => {
  cleanup();
  vi.clearAllMocks();
});

const entry = (id: number, overrides: Record<string, unknown> = {}) => ({
  id, created_at: '2026-12-04T10:00:00Z', action: 'approve_add_funds', actor_id: 'staff1', actor_name: 'Elrio',
  actor_is_owner: false, subject_id: 'u1', subject_name: 'Vedhant', amount: 250, game: null, round_date: null,
  metadata: { payment_ref: '633841142361' }, ...overrides,
});

describe('ActivityTab', () => {
  it('lists actions with who did them, and filters by admin and category', async () => {
    rpcMock.mockResolvedValue({ data: {
      rows: [entry(2), entry(1, { action: 'post_open_result', actor_id: null, actor_name: null, subject_id: null, subject_name: null, amount: null, game: 'kalyan', metadata: { patti: '157', digit: '3' } })],
      total: 2,
      admins: [{ id: 'owner1', name: 'Aryan', is_owner: true, is_admin: true }, { id: 'staff1', name: 'Elrio', is_owner: false, is_admin: true }],
    }, error: null });
    render(<ActivityTab />);
    expect(await screen.findByText('Approved deposit of ₹250 · UTR 633841142361')).toBeInTheDocument();
    expect(screen.getByText('User: Vedhant')).toBeInTheDocument();
    expect(screen.getByText('Automatic')).toBeInTheDocument();

    fireEvent.change(screen.getByLabelText('Admin'), { target: { value: 'staff1' } });
    fireEvent.change(screen.getByLabelText('What'), { target: { value: 'money' } });
    await waitFor(() => expect(rpcMock).toHaveBeenLastCalledWith('admin_list_actions', expect.objectContaining({
      p_actor: 'staff1',
      p_actions: ['approve_add_funds', 'reject_add_funds', 'approve_withdrawal', 'reject_withdrawal'],
      p_offset: 0,
    })));
  });

  it('loads more when there are more rows than one page', async () => {
    rpcMock.mockResolvedValueOnce({ data: { rows: [entry(3)], total: 2, admins: [] }, error: null })
      .mockResolvedValueOnce({ data: { rows: [entry(2, { amount: 80 })], total: 2, admins: [] }, error: null });
    render(<ActivityTab />);
    fireEvent.click(await screen.findByRole('button', { name: 'Show more (1 left)' }));
    expect(await screen.findByText(/Approved deposit of ₹80/)).toBeInTheDocument();
    expect(rpcMock).toHaveBeenLastCalledWith('admin_list_actions', expect.objectContaining({ p_offset: 1 }));
  });
});

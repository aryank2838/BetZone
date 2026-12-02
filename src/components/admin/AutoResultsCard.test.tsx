import { afterEach, describe, expect, it, vi } from 'vitest';
import { cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react';
import AutoResultsCard, { phaseLine, type AutoResultsStatus } from '@/components/admin/AutoResultsCard';

const { rpcMock } = vi.hoisted(() => ({ rpcMock: vi.fn() }));

vi.mock('@/lib/supabase', () => ({ supabase: { rpc: rpcMock } }));

afterEach(() => {
  cleanup();
  vi.clearAllMocks();
});

const base: AutoResultsStatus = {
  enabled: true,
  supported: true,
  sites: [
    { site: 'dpbossss', market: 'KALYAN', last_ok_at: new Date().toISOString(), last_error: null, last_error_at: null },
    { site: 'sattamatkajodi', market: 'KALYAN', last_ok_at: null, last_error: 'HTTP 503', last_error_at: new Date().toISOString() },
  ],
  phases: [],
  open_paid: false,
  close_paid: false,
};

describe('phaseLine', () => {
  it('shows an automatic post with its value', () => {
    const status = { ...base, open_paid: true, phases: [{ phase: 'open' as const, state: 'posted' as const, detail: null, posted_value: '123-6', updated_at: '' }] };
    expect(phaseLine(status, 'open')).toMatchObject({ tone: 'success', label: 'Posted automatically · 123-6' });
  });

  it('shows a result posted by hand', () => {
    expect(phaseLine({ ...base, close_paid: true }, 'close')).toMatchObject({ tone: 'neutral', label: 'Posted by you' });
  });

  it('asks the admin to post when the sites disagree, naming the sites in full', () => {
    const status = { ...base, phases: [{ phase: 'open' as const, state: 'disagree' as const, detail: 'dpbossss 123-6, sattamatkajodi 124-7', posted_value: null, updated_at: '' }] };
    expect(phaseLine(status, 'open')).toEqual({
      tone: 'danger',
      label: 'Sites show different results · post it yourself',
      detail: 'dpbossss.com 123-6, sattamatkajodi.com 124-7',
    });
  });

  it('says Off when switched off and nothing happened yet', () => {
    expect(phaseLine({ ...base, enabled: false }, 'open').label).toBe('Off');
  });
});

describe('AutoResultsCard', () => {
  it('loads the status for the game and round, and shows each site', async () => {
    rpcMock.mockResolvedValue({ data: base, error: null });
    render(<AutoResultsCard game="kalyan" roundDate="2026-12-01" />);

    expect(await screen.findByRole('switch', { name: 'Automatic results' })).toHaveAttribute('aria-checked', 'true');
    expect(rpcMock).toHaveBeenCalledWith('admin_auto_results_status', { p_game: 'kalyan', p_round_date: '2026-12-01' });
    expect(screen.getByText(/dpbossss\.com \(KALYAN\): read just now/)).toBeInTheDocument();
    expect(screen.getByText(/not readable just now · HTTP 503/)).toBeInTheDocument();
  });

  it('shows nothing for a game the sites do not cover', async () => {
    rpcMock.mockResolvedValue({ data: { ...base, supported: false }, error: null });
    const { container } = render(<AutoResultsCard game="other" roundDate="2026-12-01" />);
    await waitFor(() => expect(rpcMock).toHaveBeenCalled());
    await waitFor(() => expect(container).toBeEmptyDOMElement());
  });

  it('turns off straight away but asks before turning on', async () => {
    rpcMock.mockImplementation(async (name: string) => (
      name === 'admin_auto_results_status' ? { data: { ...base, enabled: false }, error: null } : { data: null, error: null }
    ));
    render(<AutoResultsCard game="kalyan" roundDate="2026-12-01" canToggle />);

    fireEvent.click(await screen.findByRole('switch', { name: 'Automatic results' }));
    expect(rpcMock).not.toHaveBeenCalledWith('admin_set_app_setting', expect.anything());
    fireEvent.click(screen.getByRole('button', { name: 'Turn on' }));
    await waitFor(() => expect(rpcMock).toHaveBeenCalledWith('admin_set_app_setting', { p_key: 'auto_results', p_value: 'on' }));
  });

  it('shows the switch but does not let staff admins change it', async () => {
    rpcMock.mockImplementation(async (name: string) => (
      name === 'admin_auto_results_status' ? { data: { ...base, enabled: true }, error: null } : { data: null, error: null }
    ));
    render(<AutoResultsCard game="kalyan" roundDate="2026-12-01" />);

    const toggle = await screen.findByRole('switch', { name: 'Automatic results' });
    expect(toggle).toBeDisabled();
    fireEvent.click(toggle);
    expect(rpcMock).not.toHaveBeenCalledWith('admin_set_app_setting', expect.anything());
  });

  it('shows an error when the status cannot be loaded', async () => {
    rpcMock.mockResolvedValue({ data: null, error: { message: 'permission denied' } });
    render(<AutoResultsCard game="kalyan" roundDate="2026-12-01" />);
    expect(await screen.findByRole('alert')).toBeInTheDocument();
  });
});

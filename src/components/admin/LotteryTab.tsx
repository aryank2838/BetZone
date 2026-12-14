import { useCallback, useEffect, useState } from 'react';
import { Ban, Bell, BellOff, Coins, Crown, RefreshCw, Save } from 'lucide-react';
import { supabase } from '@/lib/supabase';
import { friendlyError, rawErrorMessage } from '@/lib/errors';
import type { LotteryDraw } from '@/lib/lottery';
import { Ball } from '@/components/lottery/LotteryBits';
import Alert from '@/components/ui/Alert';
import Button from '@/components/ui/Button';
import Badge from '@/components/ui/Badge';
import { Card, SectionTitle } from '@/components/ui/Card';
import { ListSkeleton } from '@/components/Skeleton';
import { useToast } from '@/components/ui/toastContext';

interface LotterySettings {
  enabled: boolean;
  /** "Tickets close in 1 hour" notification. Missing until the 20261211 migration is applied. */
  reminders?: boolean;
  ticket_price: number;
  house_percent: number;
  second_percent: number;
  close_time: string;
  max_tickets: number;
  must_win_after: number;
  carry: number;
  rollover_streak: number;
  updated_at: string;
}

type AdminDraw = LotteryDraw & {
  sales: number;
  carried_in: number;
  house_added: number;
  house_percent?: number;
  house_take?: number | null;
  house_take_so_far?: number;
  paid_out?: number;
};

interface AdminLottery {
  settings: LotterySettings;
  current: AdminDraw | null;
  history: AdminDraw[];
  totals: { draws: number; sales: number; house_take: number; house_added: number };
}

type Form = Pick<LotterySettings, 'ticket_price' | 'house_percent' | 'second_percent' | 'close_time' | 'max_tickets' | 'must_win_after'>;

const money = (value: number | null | undefined) => `₹${Number(value ?? 0).toLocaleString('en-IN')}`;
const when = (iso: string) => new Date(iso).toLocaleString('en-IN', {
  day: 'numeric', month: 'short', hour: 'numeric', minute: '2-digit', timeZone: 'Asia/Kolkata',
});

/** Owner screen for the Daily Lottery: on/off, settings, the live draw and past draws. Staff can view. */
export default function LotteryTab({ canManage }: { canManage: boolean }) {
  const toast = useToast();
  const [data, setData] = useState<AdminLottery | null>(null);
  const [form, setForm] = useState<Form | null>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<{ text: string; raw?: string } | null>(null);
  const [busy, setBusy] = useState<string | null>(null);
  const [addAmount, setAddAmount] = useState('');
  const [voidReason, setVoidReason] = useState('');

  const load = useCallback(async () => {
    setLoading(true);
    const { data: result, error: rpcError } = await supabase.rpc('admin_get_lottery');
    if (rpcError) {
      setError({ text: friendlyError(rpcError).message, raw: rawErrorMessage(rpcError) });
    } else {
      const next = result as AdminLottery;
      setData(next);
      setForm({
        ticket_price: next.settings.ticket_price,
        house_percent: next.settings.house_percent,
        second_percent: next.settings.second_percent,
        close_time: next.settings.close_time.slice(0, 5),
        max_tickets: next.settings.max_tickets,
        must_win_after: next.settings.must_win_after,
      });
      setError(null);
    }
    setLoading(false);
  }, []);
  useEffect(() => { void load(); }, [load]);

  const run = async (key: string, call: () => PromiseLike<{ error: unknown }>, done: string) => {
    setBusy(key);
    setError(null);
    try {
      const { error: rpcError } = await call();
      if (rpcError) {
        setError({ text: friendlyError(rpcError).message, raw: rawErrorMessage(rpcError) });
        return false;
      }
      toast.show(done, 'success');
      await load();
      return true;
    } catch (caught) {
      setError({ text: friendlyError(caught).message, raw: rawErrorMessage(caught) });
      return false;
    } finally {
      setBusy(null);
    }
  };

  if (loading && !data) return <ListSkeleton />;
  if (!data || !form) return error ? <Alert details={error.raw} onRetry={() => void load()}>{error.text}</Alert> : null;

  const { settings, current, history, totals } = data;
  const jackpotPercent = 100 - form.house_percent - form.second_percent;
  const field = (key: keyof Form, label: string, hint: string, props: Record<string, unknown> = {}) => (
    <label className="block text-sm">
      <span className="font-medium text-slate-200">{label}</span>
      <input
        className="mt-1 w-full rounded-control border border-slate-700 bg-slate-950 px-3 py-2 text-white disabled:opacity-60"
        value={String(form[key])}
        disabled={!canManage}
        onChange={(event) => setForm({ ...form, [key]: key === 'close_time' ? event.target.value : Number(event.target.value) })}
        {...props}
      />
      <span className="mt-1 block text-xs text-slate-500">{hint}</span>
    </label>
  );

  return (
    <div className="space-y-5">
      {error && <Alert details={error.raw}>{error.text}</Alert>}

      <Card className="space-y-4">
        <div className="flex items-start justify-between gap-3">
          <div>
            <h2 className="flex items-center gap-2 font-bold text-white"><Crown className="h-5 w-5 text-amber-400" /> Daily Lottery</h2>
            <p className="text-sm text-slate-400">
              Pick 3 from 1–30. Players share the pot, so a draw can never cost you more than the house money you add yourself.
            </p>
          </div>
          <Badge tone={settings.enabled ? 'success' : 'neutral'}>{settings.enabled ? 'On' : 'Off'}</Badge>
        </div>
        {canManage && (
          <Button
            variant={settings.enabled ? 'danger' : 'admin'}
            loading={busy === 'toggle'}
            onClick={() => void run('toggle', () => supabase.rpc('admin_set_lottery_settings', { p_settings: { enabled: !settings.enabled } }),
              settings.enabled
                ? 'Lottery turned off for future draws. The current draw stays open for tickets until its scheduled close.'
                : 'Lottery turned on. Tickets are on sale.')}
          >
            {settings.enabled ? 'Turn off (no new draws)' : 'Turn on the lottery'}
          </Button>
        )}
        {settings.reminders !== undefined && (
          <div className="flex flex-wrap items-center justify-between gap-3 rounded-control border border-slate-800 bg-slate-950/50 p-3">
            <div className="min-w-0 text-sm">
              <p className="flex items-center gap-2 font-medium text-slate-200">
                {settings.reminders ? <Bell className="h-4 w-4 text-emerald-300" /> : <BellOff className="h-4 w-4 text-slate-500" />}
                Closing reminder: {settings.reminders ? 'on' : 'off'}
              </p>
              <p className="text-xs text-slate-500">
                1 hour before sales close, players who bet in the last 30 days and have not bought a ticket yet get a notification with the jackpot.
                Players on a break or self-exclusion never get it.
              </p>
            </div>
            {canManage && (
              <Button
                variant="secondary"
                loading={busy === 'reminders'}
                onClick={() => void run('reminders', () => supabase.rpc('admin_set_lottery_settings', { p_settings: { reminders: !settings.reminders } }),
                  settings.reminders ? 'Closing reminder turned off.' : 'Closing reminder turned on.')}
              >
                {settings.reminders ? 'Turn off' : 'Turn on'}
              </Button>
            )}
          </div>
        )}
        <dl className="grid grid-cols-2 gap-3 text-sm sm:grid-cols-4">
          <div><dt className="text-xs text-slate-500">Draws so far</dt><dd className="font-semibold text-white">{totals.draws}</dd></div>
          <div><dt className="text-xs text-slate-500">Ticket sales</dt><dd className="font-semibold text-white">{money(totals.sales)}</dd></div>
          <div><dt className="text-xs text-slate-500">Your cut</dt><dd className="font-semibold text-emerald-300">{money(totals.house_take)}</dd></div>
          <div><dt className="text-xs text-slate-500">House money added</dt><dd className="font-semibold text-amber-300">{money(totals.house_added)}</dd></div>
        </dl>
        <p className="text-xs text-slate-500">
          Waiting for the next jackpot: {money(settings.carry)} · rollovers in a row: {settings.rollover_streak} (must-win after {settings.must_win_after})
        </p>
      </Card>

      {current ? (
        <Card className="space-y-4 border-amber-500/40">
          <SectionTitle action={<Button variant="ghost" icon={<RefreshCw className="h-4 w-4" />} onClick={() => void load()}>Refresh</Button>}>
            Live draw · {current.draw_date}
          </SectionTitle>
          <div className="flex flex-wrap gap-2">
            <Badge tone={current.state === 'open' ? 'success' : 'warning'}>{current.state === 'open' ? 'Selling' : 'Sales closed'}</Badge>
            {current.must_win && <Badge tone="danger">Must-win draw</Badge>}
          </div>
          <dl className="grid grid-cols-2 gap-3 text-sm sm:grid-cols-3">
            <div><dt className="text-xs text-slate-500">Sales close</dt><dd className="text-white">{when(current.closes_at)}</dd></div>
            <div><dt className="text-xs text-slate-500">Draw</dt><dd className="text-white">{when(current.draw_at)}</dd></div>
            <div><dt className="text-xs text-slate-500">Tickets · players</dt><dd className="text-white">{current.tickets_count} · {current.players}</dd></div>
            <div><dt className="text-xs text-slate-500">Sales</dt><dd className="text-white">{money(current.sales)}</dd></div>
            <div><dt className="text-xs text-slate-500">Your cut so far ({current.house_percent}%)</dt><dd className="font-semibold text-emerald-300">{money(current.house_take_so_far)}</dd></div>
            <div><dt className="text-xs text-slate-500">Jackpot now</dt><dd className="font-semibold text-amber-300">{money(current.jackpot)}</dd></div>
            <div><dt className="text-xs text-slate-500">Second prize</dt><dd className="text-white">{money(current.second_prize)}</dd></div>
            <div><dt className="text-xs text-slate-500">Rolled in</dt><dd className="text-white">{money(current.carried_in)}</dd></div>
            <div><dt className="text-xs text-slate-500">House money in it</dt><dd className="text-white">{money(current.house_added)}</dd></div>
          </dl>
          <p className="break-all font-mono text-[11px] text-slate-500">Sealed code: {current.seed_hash}</p>

          {canManage && current.state === 'open' && (
            <div className="space-y-2 rounded-control border border-slate-800 p-3">
              <p className="text-sm font-semibold text-white">Boost the jackpot with house money</p>
              <p className="text-xs text-slate-500">
                A bigger jackpot attracts players. This is the only money you can lose on the lottery: it is paid to the winners or rolls over like the rest.
              </p>
              <div className="flex gap-2">
                <input
                  inputMode="numeric"
                  placeholder="Amount, e.g. 1000"
                  value={addAmount}
                  onChange={(event) => setAddAmount(event.target.value.replace(/\D/g, ''))}
                  className="min-w-0 flex-1 rounded-control border border-slate-700 bg-slate-950 px-3 py-2 text-white"
                />
                <Button
                  variant="admin"
                  icon={<Coins className="h-4 w-4" />}
                  disabled={!addAmount}
                  loading={busy === 'add'}
                  onClick={() => void run('add', () => supabase.rpc('admin_lottery_add_jackpot', { p_amount: Number(addAmount) }),
                    `Added ${money(Number(addAmount))} to the jackpot`).then((ok) => { if (ok) setAddAmount(''); })}
                >
                  Add
                </Button>
              </div>
            </div>
          )}

          {canManage && (
            <div className="space-y-2 rounded-control border border-rose-900/60 p-3">
              <p className="text-sm font-semibold text-rose-200">Cancel this draw</p>
              <p className="text-xs text-slate-500">Every ticket is refunded to the balance it was paid from. The jackpot waits for the next draw.</p>
              <div className="flex gap-2">
                <input
                  placeholder="Reason (players see it was cancelled)"
                  value={voidReason}
                  onChange={(event) => setVoidReason(event.target.value)}
                  className="min-w-0 flex-1 rounded-control border border-slate-700 bg-slate-950 px-3 py-2 text-white"
                />
                <Button
                  variant="danger"
                  icon={<Ban className="h-4 w-4" />}
                  disabled={!voidReason.trim()}
                  loading={busy === 'void'}
                  onClick={() => {
                    if (!window.confirm(`Cancel the ${current.draw_date} draw and refund ${current.tickets_count} tickets?`)) return;
                    void run('void', () => supabase.rpc('admin_void_lottery_draw', { p_draw_id: current.id, p_reason: voidReason.trim() }),
                      'Draw cancelled and refunded').then((ok) => { if (ok) setVoidReason(''); });
                  }}
                >
                  Cancel draw
                </Button>
              </div>
            </div>
          )}
        </Card>
      ) : (
        <Card className="text-sm text-slate-400">{settings.enabled ? 'The next draw opens in a moment.' : 'No draw is running. Turn the lottery on to start selling tickets.'}</Card>
      )}

      <Card className="space-y-4">
        <SectionTitle>Settings</SectionTitle>
        <p className="text-xs text-slate-500">Changes apply from the next draw. The draw already selling keeps its price and split.</p>
        <div className="grid gap-4 sm:grid-cols-2">
          {field('ticket_price', 'Ticket price (₹)', '1 to 1000', { inputMode: 'numeric' })}
          {field('close_time', 'Sales close (IST, 24h)', 'Draw runs 5 minutes later, e.g. 20:00', { placeholder: '20:00' })}
          {field('house_percent', 'Your cut (%)', '10 to 30 percent of ticket sales', { inputMode: 'numeric' })}
          {field('second_percent', 'Second prize (%)', '10 to 40 percent of ticket sales', { inputMode: 'numeric' })}
          {field('max_tickets', 'Tickets per player per draw', '1 to 500', { inputMode: 'numeric' })}
          {field('must_win_after', 'Must-win after (rollovers)', '5 to 90 draws in a row without a jackpot winner', { inputMode: 'numeric' })}
        </div>
        <p className={`text-sm ${jackpotPercent < 30 ? 'text-rose-300' : 'text-slate-300'}`}>
          Split of each ₹100 in sales: you ₹{form.house_percent} · second prize ₹{form.second_percent} · jackpot ₹{jackpotPercent}
          {jackpotPercent < 30 && ' (jackpot needs at least 30)'}
        </p>
        {canManage && (
          <Button
            variant="admin"
            icon={<Save className="h-4 w-4" />}
            loading={busy === 'save'}
            onClick={() => void run('save', () => supabase.rpc('admin_set_lottery_settings', { p_settings: form }), 'Lottery settings saved')}
          >
            Save settings
          </Button>
        )}
      </Card>

      <Card>
        <SectionTitle>Past draws</SectionTitle>
        {history.length === 0 ? (
          <p className="text-sm text-slate-500">No draws yet.</p>
        ) : (
          <ul className="divide-y divide-slate-800">
            {history.map((draw) => (
              <li key={draw.id} className="space-y-2 py-3 text-sm">
                <div className="flex items-center justify-between gap-2">
                  <span className="font-semibold text-white">{draw.draw_date}</span>
                  {draw.state === 'void'
                    ? <Badge tone="danger">Cancelled</Badge>
                    : <span className="flex gap-1">{(draw.numbers ?? []).map((n) => <Ball key={n} n={n} size="sm" />)}</span>}
                </div>
                {draw.state === 'void' ? (
                  <p className="text-xs text-slate-500">Reason: {draw.void_reason}</p>
                ) : (
                  <p className="text-xs text-slate-400">
                    {draw.tickets_count} tickets · sales {money(draw.sales)} · your cut <span className="text-emerald-300">{money(draw.house_take)}</span>
                    {' '}· paid {money(draw.paid_out)}
                    {' '}· jackpot {draw.jackpot_winners ? `${draw.jackpot_winners} × ${money(draw.jackpot_each)}` : 'no winner'}
                    {' '}· second prize {draw.second_winners ? `${draw.second_winners} × ${money(draw.second_each)}` : 'none'}
                    {' '}· rolled over {money(draw.carried_out)}
                    {draw.house_added > 0 && <> · house money {money(draw.house_added)}</>}
                  </p>
                )}
              </li>
            ))}
          </ul>
        )}
      </Card>
    </div>
  );
}

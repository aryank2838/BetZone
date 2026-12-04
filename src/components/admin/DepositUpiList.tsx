import { useCallback, useEffect, useId, useState } from 'react';
import { ArrowDown, ArrowUp, CheckCircle2, Plus, Trash2 } from 'lucide-react';
import { supabase } from '@/lib/supabase';
import { friendlyErrorDetails } from '@/lib/errors';
import { ListSkeleton } from '@/components/Skeleton';
import ConfirmDialog from './ConfirmDialog';
import { depositUpisConfirmation, type DepositUpi } from './confirmations';

export const MAX_DEPOSIT_UPIS = 10;
const UPI_PATTERN = /^[A-Za-z0-9._-]{2,255}@[A-Za-z]{2,64}$/;

const inputClass = 'flex-1 min-w-0 px-3 py-2.5 rounded-lg bg-surface-raised border border-surface-strong text-ink-strong text-sm focus:border-emerald-400 focus:ring-0 focus:outline-none';
const iconButton = 'tap-target inline-flex items-center justify-center rounded-lg p-2 text-ink-muted hover:text-ink-strong hover:bg-surface-raised disabled:opacity-30 disabled:hover:bg-transparent';

const sameList = (a: DepositUpi[], b: DepositUpi[]) =>
  a.length === b.length && a.every((item, index) => item.upi_id === b[index].upi_id && item.active === b[index].active
    && (item.daily_limit ?? null) === (b[index].daily_limit ?? null));

/** One row of admin_list_deposit_upis(). */
interface DepositUpiRow extends DepositUpi {
  today_total?: number;
  available?: boolean;
}

const rupees = (value: number) => `₹${value.toLocaleString('en-IN')}`;

function toDrafts(rows: DepositUpiRow[] | null) {
  const list = (rows ?? []).map(({ upi_id, active, daily_limit }) => ({ upi_id, active, daily_limit: daily_limit ?? null }));
  const today: Record<string, { total: number; available: boolean }> = {};
  for (const row of rows ?? []) today[row.upi_id.toLowerCase()] = { total: row.today_total ?? 0, available: row.available ?? row.active };
  return { list, today };
}

/**
 * The owner's list of UPI IDs that deposits rotate through. Each player is
 * shown the next active ID after the one their last deposit went to.
 */
export default function DepositUpiList() {
  const addId = useId();
  const [saved, setSaved] = useState<DepositUpi[]>([]);
  const [draft, setDraft] = useState<DepositUpi[]>([]);
  const [newUpi, setNewUpi] = useState('');
  const [loading, setLoading] = useState(true);
  const [saving, setSaving] = useState(false);
  const [confirming, setConfirming] = useState(false);
  const [message, setMessage] = useState<{ kind: 'ok' | 'err'; text: string; raw?: string } | null>(null);
  const [today, setToday] = useState<Record<string, { total: number; available: boolean }>>({});

  const load = useCallback(async () => {
    setLoading(true);
    const { data, error } = await supabase.rpc('admin_list_deposit_upis');
    if (error) {
      const friendly = friendlyErrorDetails(error);
      setMessage({ kind: 'err', text: `Couldn't load the UPI IDs. ${friendly.message}`, raw: friendly.raw });
    } else {
      const { list, today: totals } = toDrafts(data as DepositUpiRow[] | null);
      setSaved(list);
      setDraft(list);
      setToday(totals);
    }
    setLoading(false);
  }, []);

  useEffect(() => { void load(); }, [load]);

  const dirty = !sameList(saved, draft);
  const activeCount = draft.filter((item) => item.active).length;

  const addUpi = () => {
    const value = newUpi.trim();
    if (!UPI_PATTERN.test(value)) {
      setMessage({ kind: 'err', text: 'UPI ID must use the format username@provider.' });
      return;
    }
    if (draft.some((item) => item.upi_id.toLowerCase() === value.toLowerCase())) {
      setMessage({ kind: 'err', text: 'That UPI ID is already in the list.' });
      return;
    }
    if (draft.length >= MAX_DEPOSIT_UPIS) {
      setMessage({ kind: 'err', text: `You can add at most ${MAX_DEPOSIT_UPIS} UPI IDs.` });
      return;
    }
    setMessage(null);
    setDraft([...draft, { upi_id: value, active: true, daily_limit: null }]);
    setNewUpi('');
  };

  const move = (index: number, by: -1 | 1) => {
    const next = [...draft];
    [next[index], next[index + by]] = [next[index + by], next[index]];
    setDraft(next);
  };

  const toggle = (index: number) =>
    setDraft(draft.map((item, i) => (i === index ? { ...item, active: !item.active } : item)));

  const remove = (index: number) => setDraft(draft.filter((_, i) => i !== index));

  /** Empty = no limit. Only whole rupees above 0 are kept. */
  const setLimit = (index: number, value: string) => {
    const digits = value.replace(/\D/g, '').slice(0, 9);
    const limit = digits === '' || Number(digits) === 0 ? null : Number(digits);
    setDraft(draft.map((item, i) => (i === index ? { ...item, daily_limit: limit } : item)));
  };

  // Only for saved IDs: an unsaved new ID has no deposits yet.
  const allCapped = saved.length > 0
    && saved.filter((item) => item.active).every((item) => today[item.upi_id.toLowerCase()]?.available === false);

  const askToSave = () => {
    if (draft.length === 0) {
      setMessage({ kind: 'err', text: 'Add at least one UPI ID.' });
      return;
    }
    if (activeCount === 0) {
      setMessage({ kind: 'err', text: 'At least one UPI ID must be on, or players cannot add money.' });
      return;
    }
    setMessage(null);
    setConfirming(true);
  };

  const save = async () => {
    setSaving(true);
    try {
      const { data, error } = await supabase.rpc('admin_save_deposit_upis', { p_upis: draft });
      if (error) throw error;
      const { list, today: totals } = toDrafts(data as DepositUpiRow[] | null);
      setSaved(list);
      setDraft(list);
      setToday(totals);
      setMessage({ kind: 'ok', text: 'Deposit UPI IDs saved.' });
    } catch (caught) {
      const friendly = friendlyErrorDetails(caught);
      setMessage({ kind: 'err', text: friendly.message, raw: friendly.raw });
    } finally {
      setSaving(false);
      setConfirming(false);
    }
  };

  if (loading) return <ListSkeleton rows={2} />;

  return (
    <div className="space-y-3" data-testid="deposit-upi-list">
      <div>
        <p className="text-xs text-ink-muted mb-1.5">Deposit UPI IDs (rotation)</p>
        <p className="text-xs text-ink-muted">
          Each player gets the next ID that's on, after the one their last deposit went to, then starts again from the top.
          New players start at a different point each. Turn an ID off to skip it.
          With a daily limit, an ID is skipped automatically once today's deposits to it (pending + approved) reach the limit, until midnight IST.
        </p>
      </div>

      {allCapped && (
        <p role="alert" className="rounded-lg border border-rose-900 bg-rose-950/40 px-3 py-2.5 text-sm text-rose-400">
          Every UPI ID that's on has reached its daily limit, so players can't add money until midnight IST. Raise a limit or add another UPI ID.
        </p>
      )}

      {draft.length === 0 ? (
        <p className="rounded-lg border border-rose-900 bg-rose-950/40 px-3 py-2.5 text-sm text-rose-400">
          No UPI IDs yet. Players can't add money until you add one and save.
        </p>
      ) : (
        <ol className="space-y-2">
          {draft.map((item, index) => (
            <li key={item.upi_id} className="space-y-2 rounded-lg border border-surface-border bg-surface-raised/50 px-3 py-2.5">
              {/* The full ID on its own line, wrapping if needed, so every character can be checked. */}
              <div className="flex items-start gap-2">
                <span className="w-5 shrink-0 pt-0.5 text-xs text-ink-muted">{index + 1}.</span>
                <span className={`min-w-0 flex-1 break-all font-mono text-sm leading-relaxed ${item.active ? 'text-ink-strong' : 'text-ink-muted line-through'}`}>
                  {item.upi_id}
                </span>
                <span className={`shrink-0 rounded px-1.5 py-0.5 text-[11px] font-semibold ${item.active ? 'bg-emerald-950/60 text-emerald-400' : 'bg-surface-strong text-ink-muted'}`}>
                  {item.active ? 'ON' : 'OFF'}
                </span>
              </div>
              {(() => {
                const now = today[item.upi_id.toLowerCase()];
                const capped = item.active && now?.available === false;
                return (
                  <p className="pl-7 text-xs text-ink-muted" data-testid={`upi-today-${index}`}>
                    Today: <span className="font-medium text-ink-soft">{rupees(now?.total ?? 0)}</span>
                    {item.daily_limit ? ` of ${rupees(item.daily_limit)}` : ''}
                    {capped && <span className="ml-2 rounded bg-amber-900/50 px-1.5 py-0.5 font-semibold text-amber-300">Limit reached · skipped until midnight</span>}
                  </p>
                );
              })()}
              <div className="flex flex-wrap items-center justify-between gap-2 pl-7">
                <label className="flex items-center gap-2 text-xs text-ink-muted">
                  Daily limit ₹
                  <input
                    type="text"
                    inputMode="numeric"
                    value={item.daily_limit ?? ''}
                    onChange={(event) => setLimit(index, event.target.value)}
                    placeholder="No limit"
                    aria-label={`Daily limit for ${item.upi_id}`}
                    disabled={saving}
                    className="w-28 rounded-lg border border-surface-strong bg-surface-raised px-2 py-1.5 text-sm text-ink-strong focus:border-emerald-400 focus:outline-none"
                  />
                </label>
                <div className="flex items-center justify-end gap-1">
                  <button
                    type="button"
                    role="switch"
                    aria-checked={item.active}
                    aria-label={`${item.upi_id} on`}
                    disabled={saving}
                    onClick={() => toggle(index)}
                    className={`relative h-6 w-10 shrink-0 rounded-full transition-colors disabled:opacity-40 ${item.active ? 'bg-emerald-600' : 'bg-surface-strong'}`}
                  >
                    <span className={`absolute top-0.5 h-5 w-5 rounded-full bg-white transition-all ${item.active ? 'left-[18px]' : 'left-0.5'}`} />
                  </button>
                  <button type="button" className={iconButton} aria-label={`Move ${item.upi_id} up`} disabled={saving || index === 0} onClick={() => move(index, -1)}>
                    <ArrowUp className="h-4 w-4" />
                  </button>
                  <button type="button" className={iconButton} aria-label={`Move ${item.upi_id} down`} disabled={saving || index === draft.length - 1} onClick={() => move(index, 1)}>
                    <ArrowDown className="h-4 w-4" />
                  </button>
                  <button type="button" className={`${iconButton} hover:text-rose-400`} aria-label={`Remove ${item.upi_id}`} disabled={saving} onClick={() => remove(index)}>
                    <Trash2 className="h-4 w-4" />
                  </button>
                </div>
              </div>
            </li>
          ))}
        </ol>
      )}

      {draft.length < MAX_DEPOSIT_UPIS && (
        <div className="flex gap-2">
          <label htmlFor={addId} className="sr-only">New UPI ID</label>
          <input
            id={addId}
            type="text"
            value={newUpi}
            onChange={(event) => setNewUpi(event.target.value)}
            onKeyDown={(event) => { if (event.key === 'Enter') { event.preventDefault(); addUpi(); } }}
            placeholder="e.g. yourname@okaxis"
            autoComplete="off"
            className={inputClass}
          />
          <button
            type="button"
            onClick={addUpi}
            disabled={saving || !newUpi.trim()}
            className="tap-target inline-flex items-center gap-1.5 whitespace-nowrap rounded-lg border border-surface-strong px-4 py-2.5 text-sm font-medium text-ink-strong hover:bg-surface-raised disabled:opacity-40"
          >
            <Plus className="h-4 w-4" /> Add
          </button>
        </div>
      )}
      {newUpi.trim() && (
        <p className="text-xs text-ink-muted" data-testid="new-upi-preview">
          You're adding: <span className="break-all font-mono text-sm text-ink-strong">{newUpi.trim()}</span>
        </p>
      )}

      {dirty && (
        <div className="flex flex-wrap items-center gap-2">
          <button
            type="button"
            onClick={askToSave}
            disabled={saving}
            className="tap-target rounded-lg bg-emerald-600 px-4 py-2.5 text-sm font-medium text-ink-strong hover:bg-emerald-500 disabled:opacity-40"
          >
            Save UPI IDs
          </button>
          <button
            type="button"
            onClick={() => { setDraft(saved); setMessage(null); }}
            disabled={saving}
            className="tap-target rounded-lg px-4 py-2.5 text-sm text-ink-muted hover:text-ink-strong disabled:opacity-40"
          >
            Undo changes
          </button>
          <span className="text-xs text-amber-400">Not saved yet</span>
        </div>
      )}

      {message && (
        <div role={message.kind === 'err' ? 'alert' : 'status'} className={`flex items-start gap-2 text-sm rounded-lg px-3 py-2.5 ${message.kind === 'ok' ? 'text-emerald-400 bg-emerald-950/40 border border-emerald-900' : 'text-rose-400 bg-rose-950/40 border border-rose-900'}`}>
          {message.kind === 'ok' && <CheckCircle2 className="w-4 h-4 mt-0.5 shrink-0" />}
          <div>
            <p>{message.text}</p>
            {message.raw && <p className="mt-1 text-xs text-rose-400/70">{message.raw}</p>}
          </div>
        </div>
      )}

      {confirming && (
        <ConfirmDialog
          content={depositUpisConfirmation(saved, draft)}
          busy={saving}
          onConfirm={() => { void save(); }}
          onCancel={() => setConfirming(false)}
        />
      )}
    </div>
  );
}

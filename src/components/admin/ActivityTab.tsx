import { useCallback, useEffect, useState } from 'react';
import { History, RefreshCw } from 'lucide-react';
import { supabase } from '@/lib/supabase';
import { friendlyErrorDetails } from '@/lib/errors';
import { formatDate } from '@/i18n/format';
import { ListSkeleton } from '@/components/Skeleton';
import {
  ACTIVITY_CATEGORIES, actorLabel, describeAction, isMoneyAction, type ActivityAdmin, type ActivityRow,
} from './activityLog';

const PAGE = 50;
const field = 'mt-1 w-full rounded-lg border border-surface-strong bg-surface-raised p-2.5 text-sm text-ink-strong';

interface ActivityResponse {
  rows: ActivityRow[];
  total: number;
  admins: ActivityAdmin[];
}

/** Owner-only: every admin action, newest first, with who did it. */
export default function ActivityTab() {
  const [actor, setActor] = useState('');
  const [category, setCategory] = useState('all');
  const [from, setFrom] = useState('');
  const [to, setTo] = useState('');
  const [rows, setRows] = useState<ActivityRow[]>([]);
  const [total, setTotal] = useState(0);
  const [admins, setAdmins] = useState<ActivityAdmin[]>([]);
  const [loading, setLoading] = useState(true);
  const [loadingMore, setLoadingMore] = useState(false);
  const [error, setError] = useState<{ message: string; raw?: string } | null>(null);

  const fetchPage = useCallback(async (offset: number) => {
    const actions = ACTIVITY_CATEGORIES.find((item) => item.id === category)?.actions ?? [];
    const { data, error: rpcError } = await supabase.rpc('admin_list_actions', {
      p_actor: actor || null,
      p_actions: actions.length ? actions : null,
      p_from: from || null,
      p_to: to || null,
      p_limit: PAGE,
      p_offset: offset,
    });
    if (rpcError) throw rpcError;
    return data as ActivityResponse;
  }, [actor, category, from, to]);

  const load = useCallback(async () => {
    setLoading(true);
    setError(null);
    try {
      const data = await fetchPage(0);
      setRows(data.rows ?? []);
      setTotal(data.total ?? 0);
      setAdmins(data.admins ?? []);
    } catch (caught) {
      setError(friendlyErrorDetails(caught));
      setRows([]);
      setTotal(0);
    } finally {
      setLoading(false);
    }
  }, [fetchPage]);

  useEffect(() => { void load(); }, [load]);

  const loadMore = async () => {
    setLoadingMore(true);
    try {
      const data = await fetchPage(rows.length);
      setRows((current) => [...current, ...(data.rows ?? [])]);
      setTotal(data.total ?? 0);
    } catch (caught) {
      setError(friendlyErrorDetails(caught));
    } finally {
      setLoadingMore(false);
    }
  };

  return (
    <section className="space-y-4 animate-fade-in">
      <header className="flex items-start justify-between gap-3">
        <div>
          <h3 className="flex items-center gap-2 text-lg font-semibold"><History className="h-5 w-5 text-amber-400" /> Staff activity</h3>
          <p className="text-xs text-ink-muted">Every approval, rejection, balance change, result and settings change, with who did it. Times are IST. Only you can see this.</p>
        </div>
        <button type="button" onClick={() => { void load(); }} disabled={loading} aria-label="Refresh activity"
          className="tap-target rounded-lg border border-surface-strong p-2 text-ink-muted hover:text-ink-strong disabled:opacity-40">
          <RefreshCw className={`h-4 w-4 ${loading ? 'animate-spin' : ''}`} />
        </button>
      </header>

      <div className="grid grid-cols-2 gap-3 sm:grid-cols-4">
        <label className="text-xs text-ink-muted">Admin
          <select value={actor} onChange={(event) => setActor(event.target.value)} className={field}>
            <option value="">All admins</option>
            {admins.map((admin) => (
              <option key={admin.id} value={admin.id}>
                {admin.name}{admin.is_owner ? ' (owner)' : admin.is_admin ? '' : ' (no longer admin)'}
              </option>
            ))}
          </select>
        </label>
        <label className="text-xs text-ink-muted">What
          <select value={category} onChange={(event) => setCategory(event.target.value)} className={field}>
            {ACTIVITY_CATEGORIES.map((item) => <option key={item.id} value={item.id}>{item.label}</option>)}
          </select>
        </label>
        <label className="text-xs text-ink-muted">From
          <input type="date" value={from} onChange={(event) => setFrom(event.target.value)} className={field} />
        </label>
        <label className="text-xs text-ink-muted">To
          <input type="date" value={to} onChange={(event) => setTo(event.target.value)} className={field} />
        </label>
      </div>

      {error && (
        <div role="alert" className="rounded-lg border border-rose-900 bg-rose-950/40 px-3 py-2.5 text-sm text-rose-400">
          <p>{error.message}</p>
          {error.raw && <p className="mt-1 text-xs text-rose-400/70">{error.raw}</p>}
        </div>
      )}

      {loading ? <ListSkeleton rows={5} /> : rows.length === 0 ? (
        <p className="rounded-lg border border-surface-border px-3 py-6 text-center text-sm text-ink-muted">Nothing found for these filters.</p>
      ) : (
        <>
          <p className="text-xs text-ink-muted">Showing {rows.length} of {total}</p>
          <ol className="space-y-2" data-testid="activity-list">
            {rows.map((row) => (
              <li key={row.id} className="rounded-lg border border-surface-border bg-surface/80 px-3 py-2.5">
                <div className="flex flex-wrap items-baseline justify-between gap-x-3 gap-y-0.5 text-xs">
                  <span className={`font-semibold ${row.actor_id ? 'text-ink-strong' : 'text-sky-300'}`}>{actorLabel(row)}</span>
                  <time dateTime={row.created_at} className="text-ink-muted">{formatDate(row.created_at, { dateStyle: 'medium', timeStyle: 'short' })}</time>
                </div>
                <p className={`mt-1 break-words text-sm ${isMoneyAction(row.action) ? 'border-l-2 border-amber-500 pl-2 text-ink-strong' : 'text-ink'}`}>
                  {describeAction(row)}
                </p>
                {row.subject_name && <p className="mt-0.5 text-xs text-ink-muted">User: {row.subject_name}</p>}
              </li>
            ))}
          </ol>
          {rows.length < total && (
            <button type="button" onClick={() => { void loadMore(); }} disabled={loadingMore}
              className="tap-target w-full rounded-lg border border-surface-strong py-2.5 text-sm text-ink-soft hover:bg-surface-raised disabled:opacity-40">
              {loadingMore ? 'Loading…' : `Show more (${total - rows.length} left)`}
            </button>
          )}
        </>
      )}
    </section>
  );
}

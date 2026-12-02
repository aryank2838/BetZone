import { useCallback, useEffect, useRef, useState } from 'react';
import { Bot, Loader2 } from 'lucide-react';
import { supabase } from '@/lib/supabase';
import { friendlyErrorDetails } from '@/lib/errors';
import { Card, SectionTitle } from '@/components/ui/Card';
import Badge, { type BadgeTone } from '@/components/ui/Badge';
import Alert from '@/components/ui/Alert';
import Button from '@/components/ui/Button';

type Phase = 'open' | 'close';
type AutoState = 'watching' | 'waiting_open' | 'no_baseline' | 'disagree' | 'posted' | 'error';

export interface AutoResultsStatus {
  enabled: boolean;
  supported: boolean;
  sites: Array<{ site: string; market: string; last_ok_at: string | null; last_error: string | null; last_error_at: string | null }>;
  phases: Array<{ phase: Phase; state: AutoState; detail: string | null; posted_value: string | null; updated_at: string }>;
  open_paid: boolean;
  close_paid: boolean;
}

const SITE_NAMES: Record<string, string> = { dpbossss: 'dpbossss.com', sattamatkajodi: 'sattamatkajodi.com' };
const siteName = (site: string) => SITE_NAMES[site] ?? site;

/** What to show for one phase: a badge and a short line. */
export function phaseLine(status: AutoResultsStatus, phase: Phase): { tone: BadgeTone; label: string; detail: string | null } {
  const row = status.phases.find((item) => item.phase === phase);
  const paid = phase === 'open' ? status.open_paid : status.close_paid;
  const detail = row?.detail ? row.detail.replace(/\b(dpbossss|sattamatkajodi)\b/g, (site) => siteName(site)) : null;
  if (row?.state === 'posted') return { tone: 'success', label: `Posted automatically · ${row.posted_value ?? ''}`.trim(), detail };
  if (paid) return { tone: 'neutral', label: 'Posted by you', detail: null };
  if (!row) return { tone: 'neutral', label: status.enabled ? 'Starts 45 min before the result time' : 'Off', detail: null };
  switch (row.state) {
    case 'watching': return { tone: 'info', label: 'Watching both sites', detail };
    case 'waiting_open': return { tone: 'neutral', label: 'Waiting for the open result', detail };
    case 'disagree': return { tone: 'danger', label: 'Sites show different results · post it yourself', detail };
    case 'no_baseline': return { tone: 'warning', label: 'Started too late to check · post it yourself', detail };
    case 'error': return { tone: 'danger', label: 'Could not post · post it yourself', detail };
    default: return { tone: 'neutral', label: row.state, detail };
  }
}

function timeAgo(iso: string | null, now: number): string {
  if (!iso) return 'never';
  const minutes = Math.max(0, Math.round((now - new Date(iso).getTime()) / 60000));
  if (minutes < 1) return 'just now';
  if (minutes < 60) return `${minutes} min ago`;
  const hours = Math.round(minutes / 60);
  return hours < 48 ? `${hours} h ago` : `${Math.round(hours / 24)} days ago`;
}

/**
 * Automatic results for the selected game and round on the Results tab:
 * the on/off switch, what happened to the open and close result, and when
 * each site was last read. Refreshes every minute.
 */
export default function AutoResultsCard({ game, roundDate, onPosted, canToggle = false }: {
  game: string;
  roundDate: string;
  /** Called when a result was posted automatically since the last refresh. */
  onPosted?: () => void;
  /** Only the owner may turn automatic results on or off. */
  canToggle?: boolean;
}) {
  const [status, setStatus] = useState<AutoResultsStatus | null>(null);
  const [error, setError] = useState<{ message: string; raw?: string } | null>(null);
  const [saving, setSaving] = useState(false);
  const [confirmOn, setConfirmOn] = useState(false);
  const request = useRef(0);
  const postedSeen = useRef<string>('');

  const load = useCallback(async () => {
    if (!roundDate) return;
    const current = ++request.current;
    const { data, error: rpcError } = await supabase.rpc('admin_auto_results_status', { p_game: game, p_round_date: roundDate });
    if (current !== request.current) return;
    if (rpcError) {
      const friendly = friendlyErrorDetails(rpcError);
      setError({ message: friendly.message, raw: friendly.raw });
      return;
    }
    setError(null);
    const next = data as AutoResultsStatus;
    setStatus(next);
    const posted = next.phases.filter((item) => item.state === 'posted').map((item) => item.phase).join(',');
    if (postedSeen.current && posted !== postedSeen.current) onPosted?.();
    postedSeen.current = posted || '-';
  }, [game, roundDate, onPosted]);

  useEffect(() => {
    postedSeen.current = '';
    setStatus(null);
    void load();
    const timer = window.setInterval(() => { void load(); }, 60000);
    return () => window.clearInterval(timer);
  }, [load]);

  const save = async (on: boolean) => {
    setSaving(true);
    const { error: rpcError } = await supabase.rpc('admin_set_app_setting', { p_key: 'auto_results', p_value: on ? 'on' : 'off' });
    setSaving(false);
    setConfirmOn(false);
    if (rpcError) {
      const friendly = friendlyErrorDetails(rpcError);
      setError({ message: friendly.message, raw: friendly.raw });
      return;
    }
    await load();
  };

  if (status && !status.supported) return null;
  const now = Date.now();

  return (
    <Card aria-labelledby="auto-results-title">
      <SectionTitle id="auto-results-title" icon={<Bot className="h-3.5 w-3.5 text-accent-400" aria-hidden="true" />}>
        Automatic results
      </SectionTitle>
      {!status && !error ? (
        <div className="flex justify-center py-3 text-ink-muted"><Loader2 className="h-4 w-4 animate-spin" aria-label="Loading" /></div>
      ) : status ? (
        <div className="space-y-3">
          <div className="flex items-center justify-between gap-3">
            <p className="text-xs text-ink-muted">
              Posts and pays a result only when both sites change to the same new result. Otherwise you get a notification and post it here yourself.
            </p>
            <button
              type="button"
              role="switch"
              aria-checked={status.enabled}
              aria-label="Automatic results"
              disabled={saving || !canToggle}
              title={canToggle ? undefined : 'Only the owner can change this'}
              onClick={() => (status.enabled ? void save(false) : setConfirmOn(true))}
              className={`relative h-7 w-12 shrink-0 rounded-full transition-colors disabled:opacity-40 ${status.enabled ? 'bg-emerald-600' : 'bg-surface-strong'}`}
            >
              <span className={`absolute top-1 h-5 w-5 rounded-full bg-white transition-all ${status.enabled ? 'left-6' : 'left-1'}`} />
            </button>
          </div>
          {confirmOn && (
            <div className="space-y-2 rounded-lg border border-amber-800 bg-amber-950/40 p-3">
              <p className="text-sm text-amber-200">Turn on automatic results? Results will be posted and paid out without you, for every game.</p>
              <div className="flex gap-2">
                <Button onClick={() => void save(true)} disabled={saving}>Turn on</Button>
                <Button variant="secondary" onClick={() => setConfirmOn(false)} disabled={saving}>Cancel</Button>
              </div>
            </div>
          )}
          <ul className="space-y-2">
            {(['open', 'close'] as const).map((phase) => {
              const line = phaseLine(status, phase);
              return (
                <li key={phase} className="space-y-1">
                  <div className="flex flex-wrap items-center gap-2">
                    <span className="w-12 text-sm font-medium capitalize text-ink-soft">{phase}</span>
                    <Badge tone={line.tone}>{line.label}</Badge>
                  </div>
                  {line.detail && <p className="pl-14 text-xs text-ink-muted">{line.detail}</p>}
                </li>
              );
            })}
          </ul>
          <ul className="space-y-0.5 border-t border-surface-border pt-2 text-xs text-ink-muted">
            {status.sites.map((site) => {
              const failing = site.last_error_at && (!site.last_ok_at || site.last_error_at > site.last_ok_at);
              return (
                <li key={site.site}>
                  {siteName(site.site)} ({site.market}): {failing
                    ? <span className="text-rose-300">not readable {timeAgo(site.last_error_at, now)} · {site.last_error}</span>
                    : `read ${timeAgo(site.last_ok_at, now)}`}
                </li>
              );
            })}
          </ul>
        </div>
      ) : null}
      {error && <Alert details={error.raw}>{error.message}</Alert>}
    </Card>
  );
}

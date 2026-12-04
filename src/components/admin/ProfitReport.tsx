import { useCallback, useEffect, useState, type ReactNode } from 'react';
import { Download, TrendingDown, TrendingUp } from 'lucide-react';
import { supabase } from '@/lib/supabase';
import { friendlyErrorDetails } from '@/lib/errors';
import { buildCsv } from '@/lib/csv';
import { ListSkeleton } from '@/components/Skeleton';
import { GAME_LABELS, type Game } from '@/types';
import {
  isCurrentPeriod, periodBounds, periodLabel, presetRange, type ProfitPeriod, type ProfitPlayer, type ProfitReport as Report, type ReportGroup,
} from './profitReportData';

const PRESETS: Record<ReportGroup, number[]> = { week: [4, 8, 12, 26], month: [3, 6, 12] };
const field = 'mt-1 w-full rounded-lg border border-surface-strong bg-surface-raised p-2.5 text-sm text-ink-strong';
const rupees = (value: number) => `${value < 0 ? '−' : ''}₹${Math.abs(Math.round(value)).toLocaleString('en-IN')}`;
const gameName = (game: string) => GAME_LABELS[game as Game] ?? game.charAt(0).toUpperCase() + game.slice(1);
const tone = (value: number) => (value > 0 ? 'text-emerald-400' : value < 0 ? 'text-rose-400' : 'text-ink-muted');

function Tile({ label, value, hint, colour = false }: { label: string; value: number; hint: string; colour?: boolean }) {
  return (
    <div className="rounded-control border border-surface-border bg-surface/80 p-3">
      <p className="text-xs text-ink-muted">{label}</p>
      <p className={`mt-1 text-xl font-bold tabular-nums ${colour ? tone(value) : 'text-ink-strong'}`}>{rupees(value)}</p>
      <p className="mt-0.5 text-[11px] leading-snug text-ink-muted">{hint}</p>
    </div>
  );
}

/** Net profit per period as bars above (profit) or below (loss) a zero line. */
function ProfitChart({ periods, group }: { periods: ProfitPeriod[]; group: ReportGroup }) {
  const [hover, setHover] = useState<number | null>(null);
  if (periods.length === 0) return null;
  const width = 640;
  const height = 200;
  const pad = { top: 16, bottom: 28, left: 8, right: 8 };
  const max = Math.max(1, ...periods.map((p) => Math.abs(p.net_profit)));
  const hasLoss = periods.some((p) => p.net_profit < 0);
  const hasProfit = periods.some((p) => p.net_profit > 0);
  const plotH = height - pad.top - pad.bottom;
  // Zero line in the middle only when there are both profits and losses.
  const zeroY = pad.top + (hasLoss && hasProfit ? plotH / 2 : hasLoss ? 0 : plotH);
  const scale = (hasLoss && hasProfit ? plotH / 2 : plotH) / max;
  const slot = (width - pad.left - pad.right) / periods.length;
  const barW = Math.max(4, Math.min(40, slot - 6));
  const active = hover != null ? periods[hover] : null;

  return (
    <figure className="rounded-control border border-surface-border bg-surface/80 p-3">
      <figcaption className="mb-2 flex flex-wrap items-baseline justify-between gap-2 text-xs text-ink-muted">
        <span className="font-medium text-ink-soft">Net profit by {group}</span>
        <span className="tabular-nums" aria-live="polite">
          {active ? `${periodLabel(active.period, group)}: ${rupees(active.net_profit)}` : 'Tap or hover a bar'}
        </span>
      </figcaption>
      <svg viewBox={`0 0 ${width} ${height}`} className="h-48 w-full" role="img"
        aria-label={`Net profit by ${group}. The table below has the same numbers.`}>
        <line x1={pad.left} x2={width - pad.right} y1={zeroY} y2={zeroY} stroke="currentColor" className="text-surface-strong" strokeWidth={1} />
        {periods.map((p, index) => {
          const h = Math.abs(p.net_profit) * scale;
          const x = pad.left + slot * index + (slot - barW) / 2;
          const y = p.net_profit >= 0 ? zeroY - h : zeroY;
          const showLabel = periods.length <= 8 || index % Math.ceil(periods.length / 8) === 0;
          return (
            <g key={p.period}
              onMouseEnter={() => setHover(index)} onMouseLeave={() => setHover(null)}
              onClick={() => setHover(index)} onFocus={() => setHover(index)} onBlur={() => setHover(null)}
              tabIndex={0} role="button" aria-label={`${periodLabel(p.period, group)}: net ${rupees(p.net_profit)}`}
              className="cursor-pointer outline-none">
              {/* Wider invisible hit area than the bar itself. */}
              <rect x={pad.left + slot * index} y={pad.top} width={slot} height={plotH} fill="transparent" />
              <rect x={x} y={y} width={barW} height={Math.max(h, p.net_profit === 0 ? 0 : 2)} rx={3}
                className={p.net_profit >= 0 ? 'fill-emerald-500' : 'fill-rose-500'}
                opacity={hover == null || hover === index ? 1 : 0.45} />
              {showLabel && (
                <text x={pad.left + slot * index + slot / 2} y={height - 8} textAnchor="middle" className="fill-current text-ink-muted" fontSize={11}>
                  {group === 'month' ? periodLabel(p.period, group).slice(0, 3) : periodLabel(p.period, group).split(' – ')[0]}
                </text>
              )}
            </g>
          );
        })}
      </svg>
      <div className="mt-1 flex gap-4 text-[11px] text-ink-muted">
        <span className="flex items-center gap-1.5"><span className="h-2.5 w-2.5 rounded-sm bg-emerald-500" /> Profit (above the line)</span>
        <span className="flex items-center gap-1.5"><span className="h-2.5 w-2.5 rounded-sm bg-rose-500" /> Loss (below the line)</span>
      </div>
    </figure>
  );
}

function PlayerList({ title, players, icon }: { title: string; players: ProfitPlayer[]; icon: ReactNode }) {
  return (
    <div className="rounded-control border border-surface-border bg-surface/80 p-3">
      <h5 className="mb-2 flex items-center gap-1.5 text-sm font-semibold">{icon}{title}</h5>
      {players.length === 0 ? <p className="text-xs text-ink-muted">None in this range.</p> : (
        <ol className="space-y-1.5 text-xs">
          {players.map((player, index) => (
            <li key={player.user_id} className="flex items-baseline justify-between gap-2">
              <span className="min-w-0 truncate"><span className="text-ink-muted">{index + 1}.</span> {player.name}</span>
              <span className="shrink-0 tabular-nums">
                <span className={tone(player.player_net)}>{player.player_net > 0 ? '+' : ''}{rupees(player.player_net)}</span>
                <span className="ml-2 text-ink-muted">{player.bets} bets · bet {rupees(player.staked)}</span>
              </span>
            </li>
          ))}
        </ol>
      )}
    </div>
  );
}

/** Owner-only weekly / monthly profit & loss. */
export default function ProfitReport() {
  const [group, setGroup] = useState<ReportGroup>('week');
  const [range, setRange] = useState(() => presetRange('week', 8));
  const [preset, setPreset] = useState<number | 'custom'>(8);
  const [report, setReport] = useState<Report | null>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<{ message: string; raw?: string } | null>(null);

  const load = useCallback(async () => {
    if (!range.from || !range.to) return;
    setLoading(true);
    setError(null);
    const { data, error: rpcError } = await supabase.rpc('admin_profit_report', { p_from: range.from, p_to: range.to, p_group: group });
    if (rpcError) {
      setError(friendlyErrorDetails(rpcError));
      setReport(null);
    } else {
      setReport(data as Report);
    }
    setLoading(false);
  }, [range.from, range.to, group]);

  useEffect(() => { void load(); }, [load]);

  const chooseGroup = (next: ReportGroup) => {
    const count = next === 'week' ? 8 : 6;
    setGroup(next);
    setPreset(count);
    setRange(presetRange(next, count));
  };

  const choosePreset = (value: string) => {
    if (value === 'custom') { setPreset('custom'); return; }
    const count = Number(value);
    setPreset(count);
    setRange(presetRange(group, count));
  };

  const downloadCsv = () => {
    if (!report) return;
    const rows: Array<Array<string | number>> = [
      [`Profit & loss by ${report.group}, ${report.from} to ${report.to} (IST)`],
      ['period', 'from', 'to', 'staked', 'paid out', 'gaming profit', 'bonuses', 'adjustments', 'partner share', 'net profit', 'deposits', 'withdrawals', 'net cash'],
      ...report.periods.map((p) => [
        periodLabel(p.period, report.group), periodBounds(p.period, report.group).from, periodBounds(p.period, report.group).to,
        p.staked, p.paid_out, p.gaming_profit, p.bonuses, p.adjustments, p.partner_share, p.net_profit, p.deposits, p.withdrawals, p.net_cash,
      ]),
      ['Total', report.from, report.to, report.totals.staked, report.totals.paid_out, report.totals.gaming_profit, report.totals.bonuses,
        report.totals.adjustments, report.totals.partner_share, report.totals.net_profit, report.totals.deposits, report.totals.withdrawals, report.totals.net_cash],
      [],
      ['game', 'staked', 'paid out', 'gaming profit', 'players'],
      ...report.games.map((g) => [gameName(g.game), g.staked, g.paid_out, g.gaming_profit, g.players]),
      [],
      ['top winners (player result)', 'user id', 'net', 'bets', 'staked', 'won'],
      ...report.top_winners.map((p) => [p.name, p.user_id, p.player_net, p.bets, p.staked, p.won]),
      [],
      ['top losers (player result)', 'user id', 'net', 'bets', 'staked', 'won'],
      ...report.top_losers.map((p) => [p.name, p.user_id, p.player_net, p.bets, p.staked, p.won]),
    ];
    const url = URL.createObjectURL(new Blob([buildCsv(rows)], { type: 'text/csv;charset=utf-8' }));
    const anchor = document.createElement('a');
    anchor.href = url;
    anchor.download = `profit-${report.group}-${report.from}-to-${report.to}.csv`;
    anchor.click();
    URL.revokeObjectURL(url);
  };

  const t = report?.totals;

  return (
    <section className="space-y-4 animate-fade-in" data-testid="profit-report">
      <header>
        <h3 className="text-lg font-semibold">Profit &amp; loss</h3>
        <p className="text-xs text-ink-muted">
          Weeks run Sunday to Saturday (IST), the same as partner weeks. Net profit = bets − winnings − bonuses − manual adjustments − partner shares.
          Deposits and withdrawals are money in and out, shown separately. Only you can see this.
        </p>
      </header>

      <div className="grid grid-cols-2 gap-3 sm:grid-cols-4">
        <div className="col-span-2 sm:col-span-1">
          <span className="text-xs text-ink-muted">Group by</span>
          <div className="mt-1 grid grid-cols-2 overflow-hidden rounded-lg border border-surface-strong" role="radiogroup" aria-label="Group by">
            {(['week', 'month'] as const).map((value) => (
              <button key={value} type="button" role="radio" aria-checked={group === value} onClick={() => chooseGroup(value)}
                className={`py-2.5 text-sm ${group === value ? 'bg-emerald-600 font-semibold text-ink-strong' : 'text-ink-soft hover:bg-surface-raised'}`}>
                {value === 'week' ? 'Weekly' : 'Monthly'}
              </button>
            ))}
          </div>
        </div>
        <label className="col-span-2 text-xs text-ink-muted sm:col-span-1">Period
          <select value={String(preset)} onChange={(event) => choosePreset(event.target.value)} className={field}>
            {PRESETS[group].map((count) => <option key={count} value={count}>Last {count} {group === 'week' ? 'weeks' : 'months'}</option>)}
            <option value="custom">Custom dates</option>
          </select>
        </label>
        <label className="text-xs text-ink-muted">From
          <input type="date" value={range.from} max={range.to} onChange={(event) => { setPreset('custom'); setRange({ ...range, from: event.target.value }); }} className={field} />
        </label>
        <label className="text-xs text-ink-muted">To
          <input type="date" value={range.to} min={range.from} onChange={(event) => { setPreset('custom'); setRange({ ...range, to: event.target.value }); }} className={field} />
        </label>
      </div>

      {error && (
        <div role="alert" className="rounded-lg border border-rose-900 bg-rose-950/40 px-3 py-2.5 text-sm text-rose-400">
          <p>{error.message}</p>
          {error.raw && <p className="mt-1 text-xs text-rose-400/70">{error.raw}</p>}
        </div>
      )}

      {loading ? <ListSkeleton rows={4} /> : report && t && (
        <>
          <div className="grid grid-cols-2 gap-3 lg:grid-cols-4">
            <Tile label="Net profit" value={t.net_profit} colour hint="After winnings, bonuses, adjustments and partner shares" />
            <Tile label="Gaming profit" value={t.gaming_profit} colour hint={`Bets ${rupees(t.staked)} − winnings ${rupees(t.paid_out)}`} />
            <Tile label="Costs" value={t.bonuses + t.adjustments + t.partner_share}
              hint={`Bonuses ${rupees(t.bonuses)} · partners ${rupees(t.partner_share)} · adjustments ${rupees(t.adjustments)}`} />
            <Tile label="Money in − out" value={t.net_cash} colour hint={`Deposits ${rupees(t.deposits)} − withdrawals ${rupees(t.withdrawals)}`} />
          </div>

          <ProfitChart periods={report.periods} group={report.group} />

          <div className="flex items-center justify-between gap-2">
            <h4 className="text-sm font-semibold">By {report.group}</h4>
            <button type="button" onClick={downloadCsv} className="flex items-center gap-2 rounded-lg border border-surface-strong px-3 min-h-tap py-2 text-sm text-slate-200">
              <Download className="h-4 w-4" /> Download CSV
            </button>
          </div>
          <div className="overflow-x-auto rounded-control border border-surface-border">
            <table className="w-full min-w-[900px] text-left text-xs tabular-nums">
              <thead className="bg-surface text-ink-muted"><tr>
                {['Period', 'Bets', 'Winnings', 'Gaming profit', 'Bonuses', 'Partners', 'Adjustments', 'Net profit', 'Deposits', 'Withdrawals', 'In − out'].map((label) => (
                  <th key={label} className="px-3 py-3 font-medium">{label}</th>
                ))}
              </tr></thead>
              <tbody>
                {[...report.periods].reverse().map((p) => (
                  <tr key={p.period} className="border-t border-surface-border">
                    <td className="whitespace-nowrap px-3 py-2.5 font-medium text-slate-200">
                      {periodLabel(p.period, report.group)}
                      {isCurrentPeriod(p.period, report.group) && <span className="ml-1.5 rounded bg-amber-900/50 px-1 text-[10px] text-amber-300">so far</span>}
                    </td>
                    <td className="px-3 py-2.5">{rupees(p.staked)}</td>
                    <td className="px-3 py-2.5">{rupees(p.paid_out)}</td>
                    <td className={`px-3 py-2.5 ${tone(p.gaming_profit)}`}>{rupees(p.gaming_profit)}</td>
                    <td className="px-3 py-2.5">{rupees(p.bonuses)}</td>
                    <td className="px-3 py-2.5">{rupees(p.partner_share)}</td>
                    <td className="px-3 py-2.5">{rupees(p.adjustments)}</td>
                    <td className={`px-3 py-2.5 font-semibold ${tone(p.net_profit)}`}>{rupees(p.net_profit)}</td>
                    <td className="px-3 py-2.5">{rupees(p.deposits)}</td>
                    <td className="px-3 py-2.5">{rupees(p.withdrawals)}</td>
                    <td className={`px-3 py-2.5 ${tone(p.net_cash)}`}>{rupees(p.net_cash)}</td>
                  </tr>
                ))}
                <tr className="border-t-2 border-surface-strong bg-surface font-semibold">
                  <td className="px-3 py-2.5">Total</td>
                  <td className="px-3 py-2.5">{rupees(t.staked)}</td>
                  <td className="px-3 py-2.5">{rupees(t.paid_out)}</td>
                  <td className={`px-3 py-2.5 ${tone(t.gaming_profit)}`}>{rupees(t.gaming_profit)}</td>
                  <td className="px-3 py-2.5">{rupees(t.bonuses)}</td>
                  <td className="px-3 py-2.5">{rupees(t.partner_share)}</td>
                  <td className="px-3 py-2.5">{rupees(t.adjustments)}</td>
                  <td className={`px-3 py-2.5 ${tone(t.net_profit)}`}>{rupees(t.net_profit)}</td>
                  <td className="px-3 py-2.5">{rupees(t.deposits)}</td>
                  <td className="px-3 py-2.5">{rupees(t.withdrawals)}</td>
                  <td className={`px-3 py-2.5 ${tone(t.net_cash)}`}>{rupees(t.net_cash)}</td>
                </tr>
              </tbody>
            </table>
          </div>

          <h4 className="text-sm font-semibold">By game</h4>
          <div className="overflow-x-auto rounded-control border border-surface-border">
            <table className="w-full min-w-[480px] text-left text-xs tabular-nums">
              <thead className="bg-surface text-ink-muted"><tr>
                {['Game', 'Bets', 'Winnings', 'Gaming profit', 'Players'].map((label) => <th key={label} className="px-3 py-3 font-medium">{label}</th>)}
              </tr></thead>
              <tbody>
                {report.games.length === 0 && <tr><td colSpan={5} className="px-3 py-4 text-center text-ink-muted">No bets in this range.</td></tr>}
                {report.games.map((g) => (
                  <tr key={g.game} className="border-t border-surface-border">
                    <td className="px-3 py-2.5 font-medium text-slate-200">{gameName(g.game)}</td>
                    <td className="px-3 py-2.5">{rupees(g.staked)}</td>
                    <td className="px-3 py-2.5">{rupees(g.paid_out)}</td>
                    <td className={`px-3 py-2.5 ${tone(g.gaming_profit)}`}>{rupees(g.gaming_profit)}</td>
                    <td className="px-3 py-2.5">{g.players}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>

          <div className="grid gap-3 md:grid-cols-2">
            <PlayerList title="Top winning players" players={report.top_winners} icon={<TrendingUp className="h-4 w-4 text-rose-400" />} />
            <PlayerList title="Top losing players" players={report.top_losers} icon={<TrendingDown className="h-4 w-4 text-emerald-400" />} />
          </div>
          <p className="text-[11px] text-ink-muted">
            Player lists show each player's own result (winnings − bets). A player who keeps winning a lot over many bets is worth a closer look.
          </p>
        </>
      )}
    </section>
  );
}

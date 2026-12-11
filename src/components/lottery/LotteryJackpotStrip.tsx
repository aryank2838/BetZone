import { useCallback, useEffect, useState } from 'react';
import { ChevronRight, Crown } from 'lucide-react';
import { getLottery } from '@/lib/lotteryApi';
import { useVisibleInterval } from '@/lib/useVisibleInterval';
import { formatCountdown } from '@/lib/countdown';
import type { LotteryResponse } from '@/lib/lottery';
import { interpolate, useT } from '@/i18n/useT';
import { useFormat } from '@/i18n/useFormat';

/**
 * One-line jackpot reminder for screens other than Home (Matka betting, My bets).
 * Shown only while tickets are on sale; tapping it opens the lottery.
 */
export default function LotteryJackpotStrip({ onOpen }: { onOpen: () => void }) {
  const { t } = useT();
  const { formatNumber } = useFormat();
  const [data, setData] = useState<LotteryResponse | null>(null);
  const [nowMs, setNowMs] = useState(() => Date.now());

  const load = useCallback(async () => {
    try {
      setData(await getLottery());
    } catch { /* Extra: a failed load keeps the last state. */ }
  }, []);
  useEffect(() => { void load(); }, [load]);
  useVisibleInterval(() => { void load(); }, 2 * 60_000);
  useVisibleInterval(() => setNowMs(Date.now()), 30_000);

  const current = data?.current ?? null;
  if (!current || current.state !== 'open' || nowMs >= Date.parse(current.closes_at)) return null;

  const sub = data && data.rollover_streak > 0
    ? interpolate(t('lottery.rolledOver'), { count: String(data.rollover_streak) })
    : interpolate(t('lottery.salesCloseIn'), { time: formatCountdown(current.closes_at, nowMs) });

  return (
    <button
      type="button"
      onClick={onOpen}
      className="flex w-full items-center gap-3 rounded-card border border-amber-500/40 bg-gradient-to-r from-amber-950/70 via-[#2a1408] to-fuchsia-950/60 px-4 py-3 text-left hover:border-amber-400/70"
    >
      <span className="grid h-9 w-9 shrink-0 place-items-center rounded-full bg-amber-400/20 text-amber-300" aria-hidden="true">
        <Crown className="h-4 w-4" />
      </span>
      <span className="min-w-0 flex-1">
        <span className="block text-sm font-semibold text-ink-strong">
          {t('lottery.title')} · <span className="font-extrabold tabular-nums text-amber-300">₹{formatNumber(current.jackpot)}</span>
        </span>
        <span className="block truncate text-xs text-amber-100/70">{sub}</span>
      </span>
      <ChevronRight className="h-4 w-4 shrink-0 text-amber-300" aria-hidden="true" />
    </button>
  );
}

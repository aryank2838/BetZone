import { useCallback, useEffect, useState } from 'react';
import { ChevronRight, Clock, Crown, Flame, Sparkles } from 'lucide-react';
import { getLottery } from '@/lib/lotteryApi';
import { useVisibleInterval } from '@/lib/useVisibleInterval';
import { formatCountdown } from '@/lib/countdown';
import type { LotteryResponse } from '@/lib/lottery';
import { Ball } from '@/components/lottery/LotteryBits';
import { useCountUp } from '@/lib/useCountUp';
import { interpolate, useT } from '@/i18n/useT';
import { useFormat } from '@/i18n/useFormat';

/** Home screen banner: tonight's jackpot growing live, with a countdown. Hidden when there is no draw. */
export default function LotteryHomeCard({ onOpen }: { onOpen: () => void }) {
  const { t, locale } = useT();
  const { formatNumber } = useFormat();
  const [data, setData] = useState<LotteryResponse | null>(null);
  const [nowMs, setNowMs] = useState(() => Date.now());

  const load = useCallback(async () => {
    try {
      setData(await getLottery());
    } catch { /* The banner is extra: a failed load just keeps the last state. */ }
  }, []);
  useEffect(() => { void load(); }, [load]);
  useVisibleInterval(() => { void load(); }, 60_000);
  useVisibleInterval(() => setNowMs(Date.now()), 1000);

  const current = data?.current ?? null;
  const jackpot = useCountUp(current?.jackpot ?? 0, 1400);
  if (!current) return null;

  const selling = current.state === 'open' && nowMs < Date.parse(current.closes_at);
  const drawTime = new Date(current.draw_at).toLocaleTimeString(locale, { hour: 'numeric', minute: '2-digit', timeZone: 'Asia/Kolkata' });
  const lastNumbers = data?.recent[0]?.state === 'drawn' ? data.recent[0].numbers : null;

  return (
    <button
      type="button"
      onClick={onOpen}
      className="lottery-sweep relative block w-full overflow-hidden rounded-card border border-amber-500/50 bg-gradient-to-br from-amber-900/90 via-[#2a1408] to-fuchsia-950 p-4 text-left shadow-lg shadow-amber-900/30 transition-transform active:scale-[0.99] animate-slide-up"
    >
      <span className="pointer-events-none absolute -right-8 -top-8 h-32 w-32 rounded-full bg-amber-400/15 blur-2xl" aria-hidden="true" />
      <span className="flex items-center justify-between gap-2">
        <span className="inline-flex items-center gap-1.5 text-xs font-bold uppercase tracking-[0.16em] text-amber-200">
          <Crown className="h-4 w-4" aria-hidden="true" /> {t('lottery.title')}
        </span>
        {current.must_win ? (
          <span className="inline-flex items-center gap-1 rounded-full bg-rose-500/25 px-2 py-0.5 text-[11px] font-bold uppercase text-rose-100">
            <Flame className="h-3 w-3" aria-hidden="true" /> {t('lottery.mustWinShort')}
          </span>
        ) : lastNumbers && (
          <span className="flex gap-1" aria-hidden="true">{lastNumbers.map((n) => <Ball key={n} n={n} size="sm" />)}</span>
        )}
      </span>
      <span className="mt-2 block text-xs text-amber-100/70">{t('lottery.jackpotNow')}</span>
      <span className="lottery-jackpot block text-4xl font-black tracking-tight text-amber-300 tabular-nums">₹{formatNumber(jackpot)}</span>
      {data && data.rollover_streak > 0 && !current.must_win && (
        <span className="mt-1 inline-flex items-center gap-1 rounded-full bg-amber-400/15 px-2.5 py-0.5 text-[11px] font-semibold text-amber-200">
          <Sparkles className="h-3 w-3" aria-hidden="true" /> {interpolate(t('lottery.rolledOver'), { count: String(data.rollover_streak) })}
        </span>
      )}
      <span className="mt-3 flex items-center justify-between gap-2">
        <span className="inline-flex items-center gap-1.5 text-xs text-amber-100/80">
          <Clock className="h-3.5 w-3.5" aria-hidden="true" />
          {selling
            ? interpolate(t('lottery.salesCloseIn'), { time: formatCountdown(current.closes_at, nowMs) })
            : interpolate(t('lottery.homeCardBody'), { price: `₹${formatNumber(current.ticket_price)}`, time: drawTime })}
        </span>
        <span className="inline-flex items-center gap-1 rounded-control bg-gradient-to-r from-amber-400 to-orange-500 px-3 py-1.5 text-sm font-bold text-slate-950 shadow-md shadow-amber-500/30">
          {t('lottery.playNow')} <ChevronRight className="h-4 w-4" aria-hidden="true" />
        </span>
      </span>
    </button>
  );
}

import { useCallback, useEffect, useRef, useState } from 'react';
import { Ball } from '@/components/lottery/LotteryBits';
import { useCountUp } from '@/lib/useCountUp';
import { CheckCircle2, Clock, Crown, Flame, Lock, Plus, ShieldCheck, Shuffle, Sparkles, Ticket, Trash2, Users, X } from 'lucide-react';
import { buyLotteryTickets, getLottery, getLotteryPurchase, isLotteryPreview } from '@/lib/lotteryApi';
import { useAuth } from '@/lib/auth';
import { friendlyError, rawErrorMessage } from '@/lib/errors';
import { useVisibleInterval } from '@/lib/useVisibleInterval';
import { formatCountdown } from '@/lib/countdown';
import {
  MAX_NUMBER, PICK_COUNT, countMatches, quickPick, shareNumbers, ticketKey, togglePick, verifyDraw,
  type LotteryDraw, type LotteryResponse,
} from '@/lib/lottery';
import PageHeader from '@/components/ui/PageHeader';
import WinnersTicker from '@/components/WinnersTicker';
import ShareButton from '@/components/ShareButton';
import { PushPrompt } from '@/components/PushNotifications';
import { useMyReferral } from '@/components/ReferralCard';
import { referralLink } from '@/lib/referral';
import { authRedirectUrl } from '@/lib/authRedirect';
import Alert from '@/components/ui/Alert';
import Button from '@/components/ui/Button';
import { Card, SectionTitle } from '@/components/ui/Card';
import { ListSkeleton } from '@/components/Skeleton';
import { useToast } from '@/components/ui/toastContext';
import { interpolate, useT } from '@/i18n/useT';
import { useFormat } from '@/i18n/useFormat';

const SEEN_KEY = 'betzone_lottery_seen_draw';
const PENDING_PURCHASE_KEY = 'betzone_lottery_pending_purchase';

interface PendingLotteryPurchase {
  userId: string;
  drawId: string;
  requestId: string;
  tickets: number[][];
}

function readPendingLotteryPurchase(): PendingLotteryPurchase | null {
  try {
    const raw = sessionStorage.getItem(PENDING_PURCHASE_KEY);
    if (!raw) return null;
    const value = JSON.parse(raw) as Partial<PendingLotteryPurchase>;
    if (
      typeof value.userId !== 'string'
      || typeof value.drawId !== 'string'
      || typeof value.requestId !== 'string'
      || !/^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(value.requestId)
      || !Array.isArray(value.tickets)
      || value.tickets.length < 1
      || !value.tickets.every((ticket) => Array.isArray(ticket)
        && ticket.length === PICK_COUNT
        && ticket.every((number) => Number.isInteger(number) && number >= 1 && number <= MAX_NUMBER))
    ) return null;
    return value as PendingLotteryPurchase;
  } catch {
    return null;
  }
}

export default function LotteryPage({ onBack, onAddFunds }: { onBack: () => void; onAddFunds: () => void }) {
  const { t, locale } = useT();
  const { formatNumber } = useFormat();
  const { user, profile, refreshProfile } = useAuth();
  const toast = useToast();
  const [data, setData] = useState<LotteryResponse | null>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<{ text: string; raw?: string } | null>(null);
  const [picks, setPicks] = useState<number[]>([]);
  const [cart, setCart] = useState<number[][]>([]);
  const [buying, setBuying] = useState(false);
  const [buyError, setBuyError] = useState<{ text: string; raw?: string; addFunds: boolean } | null>(null);
  const [pendingPurchase, setPendingPurchase] = useState<PendingLotteryPurchase | null>(readPendingLotteryPurchase);
  const pendingPurchaseRef = useRef(pendingPurchase);
  const pendingPurchaseCheckStarted = useRef(false);
  const [purchaseUncertain, setPurchaseUncertain] = useState(Boolean(pendingPurchase));
  const [nowMs, setNowMs] = useState(() => Date.now());
  const [revealId, setRevealId] = useState<string | null>(null);
  const skew = useRef(0);
  const referral = useMyReferral();

  const money = (value: number | null | undefined) => `₹${formatNumber(value ?? 0)}`;
  const clock = (iso: string) => new Date(iso).toLocaleTimeString(locale, { hour: 'numeric', minute: '2-digit', timeZone: 'Asia/Kolkata' });
  const day = (iso: string) => new Date(iso).toLocaleDateString(locale, { weekday: 'short', day: 'numeric', month: 'short', timeZone: 'Asia/Kolkata' });

  const load = useCallback(async () => {
    try {
      const next: LotteryResponse = await getLottery();
      skew.current = Date.parse(next.server_now) - Date.now();
      setData(next);
      setError(null);
      // A draw finished since this device last looked: reveal its balls one by one.
      const latest = next.recent[0];
      if (latest?.state === 'drawn') {
        let seen: string | null = null;
        try { seen = localStorage.getItem(SEEN_KEY); } catch { /* storage blocked */ }
        if (seen !== latest.id) {
          setRevealId(latest.id);
          try { localStorage.setItem(SEEN_KEY, latest.id); } catch { /* storage blocked */ }
          if (latest.my_tickets.some((ticket) => (ticket.payout ?? 0) > 0)) void refreshProfile();
        }
      }
    } catch (err) {
      setError({ text: friendlyError(err).message, raw: rawErrorMessage(err) });
    } finally {
      setLoading(false);
    }
  }, [refreshProfile]);

  useEffect(() => { void load(); }, [load]);
  useVisibleInterval(() => setNowMs(Date.now() + skew.current), 1000);

  const current = data?.current ?? null;
  const hasLotteryData = data !== null;
  const closesMs = current ? Date.parse(current.closes_at) : 0;
  const drawMs = current ? Date.parse(current.draw_at) : 0;
  const selling = Boolean(current && current.state === 'open' && nowMs < closesMs);
  // Refresh often around the draw so the result shows within seconds.
  const nearDraw = Boolean(current && nowMs > closesMs - 60_000 && nowMs < drawMs + 10 * 60_000);
  useVisibleInterval(() => { void load(); }, nearDraw ? 5_000 : 30_000);

  const jackpot = useCountUp(current?.jackpot ?? 0);
  const price = current?.ticket_price ?? 10;
  const mine = current?.my_tickets.length ?? 0;
  const left = Math.max(0, (data?.max_tickets ?? 0) - mine - cart.length);
  const balance = (profile?.points ?? 0) + (profile?.wallet ?? 0);
  const cartTotal = cart.length * price;
  const canAffordCart = balance >= cartTotal;
  const playBalanceAfter = Math.max(0, (profile?.points ?? 0) - cartTotal);
  const walletBalanceAfter = Math.max(0, (profile?.wallet ?? 0) - Math.max(0, cartTotal - (profile?.points ?? 0)));

  const savePendingPurchase = useCallback((purchase: PendingLotteryPurchase | null) => {
    pendingPurchaseRef.current = purchase;
    setPendingPurchase(purchase);
    try {
      if (purchase) sessionStorage.setItem(PENDING_PURCHASE_KEY, JSON.stringify(purchase));
      else sessionStorage.removeItem(PENDING_PURCHASE_KEY);
    } catch {
      // The request remains retry-safe for this page session if storage is unavailable.
    }
  }, []);

  const finishPurchase = useCallback(async (count: number) => {
    savePendingPurchase(null);
    setPurchaseUncertain(false);
    setBuyError(null);
    setCart([]);
    toast.show(interpolate(t('lottery.bought'), { count: String(count) }), 'success');
    await Promise.all([load(), refreshProfile()]);
  }, [load, refreshProfile, savePendingPurchase, t, toast]);

  const submitPurchase = async (purchase: PendingLotteryPurchase) => {
    setBuying(true);
    setBuyError(null);
    let confirmed = false;
    try {
      await buyLotteryTickets(purchase.drawId, purchase.tickets, purchase.requestId);
      confirmed = true;
    } catch (err) {
      const friendly = friendlyError(err);
      if (!(import.meta.env.DEV && isLotteryPreview())) {
        try {
          const status = await getLotteryPurchase(purchase.requestId);
          if (status.status === 'completed') {
            confirmed = true;
          } else if (friendly.key === 'errors.network' || friendly.key === 'errors.generic') {
            savePendingPurchase(purchase);
            setPurchaseUncertain(true);
            setBuyError({ text: t('lottery.purchaseUnconfirmed'), addFunds: false });
          } else {
            savePendingPurchase(null);
            setPurchaseUncertain(false);
            setBuyError({ text: friendly.message, addFunds: friendly.action === 'add_funds' });
          }
        } catch (statusError) {
          savePendingPurchase(purchase);
          setPurchaseUncertain(true);
          setBuyError({
            text: t('lottery.purchaseCheckFailed'),
            raw: rawErrorMessage(statusError),
            addFunds: false,
          });
        }
      } else {
        setBuyError({ text: friendly.message, addFunds: friendly.action === 'add_funds' });
      }
    } finally {
      setBuying(false);
    }
    if (confirmed) await finishPurchase(purchase.tickets.length);
  };

  useEffect(() => {
    const purchase = pendingPurchaseRef.current;
    if (!purchase || !hasLotteryData || pendingPurchaseCheckStarted.current) return;
    pendingPurchaseCheckStarted.current = true;
    if (!user || purchase.userId !== user.id) {
      savePendingPurchase(null);
      setPurchaseUncertain(false);
      return;
    }

    void (async () => {
      try {
        const status = await getLotteryPurchase(purchase.requestId);
        if (status.status === 'completed') {
          await finishPurchase(purchase.tickets.length);
          return;
        }
        if (current?.id === purchase.drawId && current.state === 'open') {
          setCart(purchase.tickets);
        }
        setPurchaseUncertain(true);
        setBuyError({ text: t('lottery.purchaseUnconfirmed'), addFunds: false });
      } catch (statusError) {
        if (current?.id === purchase.drawId && current.state === 'open') {
          setCart(purchase.tickets);
        }
        setPurchaseUncertain(true);
        setBuyError({
          text: t('lottery.purchaseCheckFailed'),
          raw: rawErrorMessage(statusError),
          addFunds: false,
        });
      }
    })();
  }, [current?.id, current?.state, finishPurchase, hasLotteryData, savePendingPurchase, t, user]);

  const addToCart = (numbers: number[]) => {
    if (left <= 0 || purchaseUncertain) return false;
    if (cart.some((ticket) => ticketKey(ticket) === ticketKey(numbers))) {
      toast.show(t('lottery.duplicate'), 'info');
      return false;
    }
    savePendingPurchase(null);
    setCart((list) => [...list, numbers]);
    return true;
  };
  const addPicked = () => { if (picks.length === PICK_COUNT && addToCart(picks)) setPicks([]); };
  const addQuick = (count: number) => {
    if (purchaseUncertain) return;
    const fresh: number[][] = [];
    const taken = new Set(cart.map(ticketKey));
    for (let tries = 0; fresh.length < Math.min(count, left) && tries < 200; tries += 1) {
      const ticket = quickPick();
      if (!taken.has(ticketKey(ticket))) { taken.add(ticketKey(ticket)); fresh.push(ticket); }
    }
    if (fresh.length > 0) savePendingPurchase(null);
    setCart((list) => [...list, ...fresh]);
  };

  const buy = async () => {
    if (!current || cart.length === 0 || !canAffordCart) return;
    const previous = pendingPurchaseRef.current;
    const sameRequest = previous
      && previous.userId === user?.id
      && previous.drawId === current.id
      && JSON.stringify(previous.tickets) === JSON.stringify(cart);
    const purchase = sameRequest ? previous : {
      userId: user?.id ?? '',
      drawId: current.id,
      requestId: crypto.randomUUID(),
      tickets: cart,
    };
    if (!(import.meta.env.DEV && isLotteryPreview())) savePendingPurchase(purchase);
    await submitPurchase(purchase);
  };

  const latest = data?.recent[0] ?? null;

  return (
    <>
      <PageHeader title={t('lottery.title')} subtitle={t('lottery.tagline')} onBack={onBack} />
      <main className="mx-auto max-w-2xl space-y-5 px-4 py-5 sm:px-5">
        {import.meta.env.DEV && isLotteryPreview() && <Alert tone="warning">Preview with fake data on this computer only. Nothing is saved or charged. Leave it with ?lottery-preview=0</Alert>}
        {error && <Alert details={error.raw} onRetry={() => void load()}>{error.text}</Alert>}
        {data && pendingPurchase && (!current || current.id !== pendingPurchase.drawId || !selling) && (
          <Alert
            details={buyError?.raw}
            onRetry={() => void submitPurchase(pendingPurchase)}
          >
            {buyError?.text ?? t('lottery.purchaseUnconfirmed')}
          </Alert>
        )}
        {buyError && cart.length === 0 && !pendingPurchase && (
          <Alert details={buyError.raw}>{buyError.text}</Alert>
        )}
        {loading && !data && <ListSkeleton />}

        {data && !current && (
          <Card className="text-center text-sm text-ink-muted">{data.enabled ? t('lottery.noDraw') : t('lottery.off')}</Card>
        )}

        {current && (
          <section className="lottery-sweep relative overflow-hidden rounded-card border border-amber-500/40 bg-gradient-to-br from-amber-950 via-[#2a1408] to-fuchsia-950 p-5 text-center shadow-xl shadow-amber-900/30 animate-slide-up">
            <div className="pointer-events-none absolute -right-10 -top-10 h-40 w-40 rounded-full bg-amber-400/10 blur-2xl" aria-hidden="true" />
            <div className="pointer-events-none absolute -bottom-12 -left-8 h-40 w-40 rounded-full bg-fuchsia-500/10 blur-2xl" aria-hidden="true" />
            {current.must_win && (
              <p className="mx-auto mb-3 inline-flex items-center gap-1.5 rounded-full bg-rose-500/20 px-3 py-1 text-xs font-bold uppercase tracking-wide text-rose-200">
                <Flame className="h-3.5 w-3.5" aria-hidden="true" /> {t('lottery.mustWin')}
              </p>
            )}
            <p className="flex items-center justify-center gap-1.5 text-xs font-semibold uppercase tracking-[0.18em] text-amber-200/80">
              <Crown className="h-4 w-4" aria-hidden="true" /> {t('lottery.jackpotNow')}
            </p>
            <p className="lottery-jackpot mt-1 text-5xl font-black tracking-tight text-amber-300 tabular-nums sm:text-6xl" aria-live="polite">
              {money(jackpot)}
            </p>
            <p className="mt-1 text-sm text-amber-100/80">
              {t('lottery.secondPrize')}: <span className="font-bold text-amber-100">{money(current.second_prize)}</span>
            </p>
            {data && data.rollover_streak > 0 && !current.must_win && (
              <p className="mt-2 inline-flex items-center gap-1 rounded-full bg-amber-400/15 px-3 py-1 text-xs font-semibold text-amber-200">
                <Sparkles className="h-3.5 w-3.5" aria-hidden="true" /> {interpolate(t('lottery.rolledOver'), { count: String(data.rollover_streak) })}
              </p>
            )}
            <div className="mt-4 flex items-center justify-center gap-2 text-sm font-semibold">
              {selling ? (
                <span className="inline-flex items-center gap-1.5 rounded-control bg-black/30 px-3 py-2 text-ink-strong">
                  <Clock className="h-4 w-4 text-amber-300" aria-hidden="true" />
                  {interpolate(t('lottery.salesCloseIn'), { time: formatCountdown(current.closes_at, nowMs) })}
                </span>
              ) : nowMs < drawMs ? (
                <span className="inline-flex items-center gap-1.5 rounded-control bg-black/30 px-3 py-2 text-ink-strong">
                  <Lock className="h-4 w-4 text-amber-300" aria-hidden="true" />
                  {interpolate(t('lottery.closedWaiting'), { time: clock(current.draw_at) })}
                </span>
              ) : (
                <span className="inline-flex items-center gap-1.5 rounded-control bg-black/30 px-3 py-2 text-amber-200 animate-pulse">
                  <Sparkles className="h-4 w-4" aria-hidden="true" /> {t('lottery.drawing')}
                </span>
              )}
            </div>
            <p className="mt-3 flex items-center justify-center gap-3 text-xs text-amber-100/70">
              <span className="inline-flex items-center gap-1"><Users className="h-3.5 w-3.5" aria-hidden="true" />{interpolate(t('lottery.players'), { count: formatNumber(current.players) })}</span>
              <span className="inline-flex items-center gap-1"><Ticket className="h-3.5 w-3.5" aria-hidden="true" />{interpolate(t('lottery.tickets'), { count: formatNumber(current.tickets_count) })}</span>
            </p>
            {current.must_win && <p className="mt-2 text-xs text-rose-100/80">{t('lottery.mustWinBody')}</p>}
          </section>
        )}

        {current && selling && <PushPrompt context="lottery" />}

        <WinnersTicker />

        {latest && <DrawResult draw={latest} reveal={revealId === latest.id} title={t('lottery.lastDraw')} day={day} money={money} />}

        {current && (
          <Card className="space-y-2 text-sm text-ink-soft">
            <SectionTitle>{t('lottery.howTitle')}</SectionTitle>
            <ol className="list-decimal space-y-1.5 pl-5">
              <li>{interpolate(t('lottery.how1'), { price: money(price) })}</li>
              <li>{interpolate(t('lottery.how2'), { time: clock(current.draw_at) })}</li>
              <li>{t('lottery.how3')}</li>
              <li>{t('lottery.how4')}</li>
            </ol>
            <p className="rounded-control border border-surface-border bg-surface-raised/40 p-3 text-xs text-ink-muted">
              {t('money.balanceExplainer')}
            </p>
            <div className="mt-3 rounded-control border border-surface-border bg-surface-raised/40 p-3">
              <p className="flex items-center gap-1.5 font-semibold text-ink-strong"><ShieldCheck className="h-4 w-4 text-brand-400" aria-hidden="true" />{t('lottery.fairTitle')}</p>
              <p className="mt-1 text-xs text-ink-muted">{t('lottery.fairBody')}</p>
              <p className="mt-2 text-[11px] text-ink-muted">{t('lottery.sealedCode')}:</p>
              <p className="break-all font-mono text-[11px] text-ink-soft">{current.seed_hash}</p>
            </div>
          </Card>
        )}

        {current && selling && (
          <Card className="space-y-4">
            <div className="flex items-start justify-between gap-3">
              <div>
                <h2 className="font-bold text-ink-strong">{t('lottery.pickTitle')}</h2>
                <p className="text-xs text-ink-muted">{t('lottery.pickHint')}</p>
              </div>
              <div className="flex shrink-0 gap-1.5" aria-live="polite">
                {Array.from({ length: PICK_COUNT }, (_, i) => (
                  picks[i] ? <Ball key={`${i}-${picks[i]}`} n={picks[i]} size="sm" picked pop />
                    : <span key={i} className="h-8 w-8 rounded-full border-2 border-dashed border-surface-strong" aria-hidden="true" />
                ))}
              </div>
            </div>
            <div className="grid grid-cols-6 gap-2 sm:gap-2.5" role="group" aria-label={t('lottery.pickTitle')}>
              {Array.from({ length: MAX_NUMBER }, (_, i) => i + 1).map((n) => {
                const on = picks.includes(n);
                const full = picks.length >= PICK_COUNT && !on;
                return (
                  <button
                    key={n}
                    type="button"
                    aria-pressed={on}
                    disabled={full}
                    onClick={() => setPicks((list) => togglePick(list, n))}
                    className={`mx-auto grid aspect-square w-full max-w-[52px] place-items-center rounded-full text-base font-extrabold tabular-nums transition-transform active:scale-90 ${on
                      ? 'lottery-ball-picked scale-105'
                      : 'border border-surface-strong bg-surface-raised text-ink-strong hover:border-amber-400/70 hover:bg-slate-700'} ${full ? 'opacity-40' : ''}`}
                  >
                    {n}
                  </button>
                );
              })}
            </div>
            <div className="grid grid-cols-3 gap-2">
              <Button variant="secondary" icon={<Shuffle className="h-4 w-4" />} onClick={() => setPicks(quickPick())}>{t('lottery.quickPick')}</Button>
              <Button variant="ghost" icon={<X className="h-4 w-4" />} disabled={picks.length === 0} onClick={() => setPicks([])}>{t('lottery.clear')}</Button>
              <Button icon={<Plus className="h-4 w-4" />} disabled={picks.length !== PICK_COUNT || left <= 0 || purchaseUncertain} onClick={addPicked}>{t('lottery.addTicket')}</Button>
            </div>
            <div className="flex flex-wrap gap-2">
              {[1, 5, 10].map((count) => (
                <button
                  key={count}
                  type="button"
                  disabled={left <= 0 || purchaseUncertain}
                  onClick={() => addQuick(count)}
                  className="min-h-[36px] rounded-full border border-amber-500/40 bg-amber-500/10 px-3.5 text-[13px] font-semibold text-amber-200 hover:bg-amber-500/20 disabled:opacity-40"
                >
                  {interpolate(t('lottery.addQuick'), { count: String(count) })}
                </button>
              ))}
            </div>

            {cart.length > 0 && (
              <div className="space-y-2 border-t border-surface-border pt-4">
                <SectionTitle>{t('lottery.cart')}</SectionTitle>
                <ul className="space-y-2">
                  {cart.map((ticket, index) => (
                    <li key={ticketKey(ticket)} className="flex items-center justify-between rounded-control border border-surface-border bg-surface-raised/60 px-3 py-2 animate-scale-in">
                      <span className="flex gap-1.5">{ticket.map((n) => <Ball key={n} n={n} size="sm" />)}</span>
                      <span className="flex items-center gap-2">
                        <span className="text-sm text-ink-muted">{money(price)}</span>
                        <button
                          type="button"
                          aria-label={t('lottery.clear')}
                          disabled={purchaseUncertain}
                          onClick={() => {
                            savePendingPurchase(null);
                            setCart((list) => list.filter((_, i) => i !== index));
                          }}
                          className="tap-target rounded-control text-ink-muted hover:text-rose-300 disabled:opacity-40"
                        >
                          <Trash2 className="h-4 w-4" />
                        </button>
                      </span>
                    </li>
                  ))}
                </ul>
                <dl aria-live="polite" className="space-y-1 rounded-control bg-surface-page/60 px-3 py-2 text-sm">
                  <div className="flex justify-between gap-3">
                    <dt className="text-ink-muted">{t('lottery.checkoutTickets')}</dt>
                    <dd className="text-right text-ink-strong">
                      {interpolate(t(cart.length === 1 ? 'lottery.checkoutOne' : 'lottery.checkoutMany'), {
                        count: String(cart.length),
                        price: money(price),
                      })}
                    </dd>
                  </div>
                  <div className="flex justify-between gap-3 font-semibold">
                    <dt className="text-ink-muted">{t('lottery.checkoutTotal')}</dt>
                    <dd className="text-ink-strong">{money(cartTotal)}</dd>
                  </div>
                  <div className="flex justify-between gap-3 border-t border-surface-border pt-1">
                    <dt className="text-ink-muted">
                      {purchaseUncertain
                        ? t('lottery.purchaseUnconfirmed')
                        : canAffordCart ? t('lottery.balanceAfterPurchase') : t('dashboard.totalBalance')}
                    </dt>
                    <dd className={canAffordCart || purchaseUncertain ? 'text-ink-strong' : 'text-rose-300'}>
                      {purchaseUncertain
                        ? t('lottery.purchaseRetrySafe')
                        : canAffordCart
                          ? `${t('lottery.playBalanceAfter')}: ${money(playBalanceAfter)} · ${t('lottery.withdrawableAfter')}: ${money(walletBalanceAfter)}`
                          : interpolate(t('lottery.checkoutShortfall'), { amount: money(cartTotal - balance) })}
                    </dd>
                  </div>
                </dl>
                {buyError && (
                  <Alert details={buyError.raw}>
                    {buyError.text}
                    {buyError.addFunds && <Button variant="secondary" className="mt-2" onClick={onAddFunds}>{t('dashboard.addFunds')}</Button>}
                  </Alert>
                )}
                <Button size="lg" fullWidth loading={buying} disabled={!canAffordCart && !purchaseUncertain} onClick={() => void buy()} className="bg-gradient-to-r from-amber-500 to-orange-500 text-slate-950 hover:from-amber-400 hover:to-orange-400">
                  {purchaseUncertain
                    ? interpolate(t('lottery.retryPurchase'), { amount: money(cartTotal) })
                    : interpolate(t(cart.length === 1 ? 'lottery.buyOne' : 'lottery.buy'), { count: String(cart.length), amount: money(cartTotal) })}
                </Button>
              </div>
            )}
            <p className="text-xs text-ink-muted">
              {left > 0 ? interpolate(t('lottery.remaining'), { count: String(left) }) : t('lottery.limitReached')}
            </p>
          </Card>
        )}

        {current && mine > 0 && (
          <Card>
            <SectionTitle
              icon={<Ticket className="h-3.5 w-3.5" />}
              action={(
                <ShareButton
                  label={t('lottery.shareNumbers')}
                  text={interpolate(t('lottery.shareText'), {
                    numbers: shareNumbers(current.my_tickets.map((ticket) => ticket.numbers)),
                    jackpot: money(current.jackpot),
                    link: referral ? referralLink(referral.code) : authRedirectUrl(),
                  })}
                  className="inline-flex min-h-[36px] shrink-0 items-center gap-1.5 rounded-full border border-emerald-500/40 bg-emerald-500/10 px-3.5 text-[13px] font-semibold normal-case tracking-normal text-emerald-200 hover:bg-emerald-500/20"
                />
              )}
            >
              {interpolate(t('lottery.myTickets'), { count: String(mine) })}
            </SectionTitle>
            <ul className="grid gap-2 sm:grid-cols-2">
              {current.my_tickets.map((ticket) => (
                <li key={ticket.id} className="flex gap-1.5 rounded-control border border-surface-border bg-surface-raised/50 px-3 py-2">
                  {ticket.numbers.map((n) => <Ball key={n} n={n} size="sm" />)}
                </li>
              ))}
            </ul>
          </Card>
        )}

        {data && data.recent.length > 1 && (
          <section>
            <SectionTitle>{t('lottery.pastDraws')}</SectionTitle>
            <div className="space-y-3">
              {data.recent.slice(1).map((draw) => <DrawResult key={draw.id} draw={draw} compact day={day} money={money} />)}
            </div>
          </section>
        )}
      </main>
    </>
  );
}

function DrawResult({ draw, reveal = false, compact = false, title, day, money }: {
  draw: LotteryDraw;
  reveal?: boolean;
  compact?: boolean;
  title?: string;
  day: (iso: string) => string;
  money: (value: number | null | undefined) => string;
}) {
  const { t } = useT();
  const [check, setCheck] = useState<'idle' | 'ok' | 'fail'>('idle');
  const won = draw.my_tickets.reduce((sum, ticket) => sum + (ticket.payout ?? 0), 0);
  const runCheck = async () => {
    try { setCheck((await verifyDraw(draw)) ? 'ok' : 'fail'); } catch { setCheck('fail'); }
  };

  return (
    <Card className={`space-y-3 ${!compact ? 'border-amber-500/30' : ''} ${won > 0 && draw.state === 'drawn' ? 'border-brand-500/60 bg-brand-950/30' : ''}`}>
      <div className="flex items-center justify-between gap-2">
        <p className="text-xs font-semibold uppercase tracking-wide text-ink-muted">{title ? `${title} · ` : ''}{day(draw.draw_at)}</p>
        {won > 0 && draw.state === 'drawn' && (
          <span className="inline-flex items-center gap-1 rounded-full bg-brand-500/20 px-2.5 py-1 text-xs font-bold text-brand-300">
            <Sparkles className="h-3.5 w-3.5" aria-hidden="true" /> {interpolate(t('lottery.youWon'), { amount: money(won) })}
          </span>
        )}
      </div>
      {draw.state === 'void' ? (
        <p className="text-sm text-ink-muted">{t('lottery.cancelled')}</p>
      ) : (
        <>
          <div className="flex gap-2.5">
            {(draw.numbers ?? []).map((n, i) => <Ball key={n} n={n} size={compact ? 'md' : 'lg'} pop={reveal} delayMs={i * 700} />)}
          </div>
          <div className="space-y-0.5 text-sm">
            {/* A must-win jackpot that went to the match-2 winners shows only in their line. */}
            {(draw.jackpot_winners || draw.jackpot > 0) && (
              <p className={draw.jackpot_winners ? 'font-semibold text-amber-300' : 'text-ink-soft'}>
                {draw.jackpot_winners
                  ? interpolate(t('lottery.jackpotWon'), { count: String(draw.jackpot_winners), amount: money(draw.jackpot_each) })
                  : interpolate(t('lottery.jackpotRolled'), { amount: money(draw.jackpot) })}
              </p>
            )}
            <p className="text-ink-muted">
              {draw.second_winners
                ? interpolate(t('lottery.secondWon'), { count: String(draw.second_winners), amount: money(draw.second_each) })
                : t('lottery.secondNone')}
            </p>
          </div>
          {draw.my_tickets.length > 0 && (
            <ul className="flex flex-wrap gap-2">
              {draw.my_tickets.map((ticket) => {
                const matched = ticket.matches ?? countMatches(ticket.numbers, draw.numbers);
                return (
                  <li key={ticket.id} className={`flex items-center gap-1.5 rounded-control border px-2 py-1.5 ${(ticket.payout ?? 0) > 0 ? 'border-brand-500/60 bg-brand-500/10' : 'border-surface-border bg-surface-raised/40'}`}>
                    {ticket.numbers.map((n) => <Ball key={n} n={n} size="sm" picked={draw.numbers?.includes(n)} dim={!draw.numbers?.includes(n)} />)}
                    <span className="pl-1 text-xs text-ink-muted">
                      {interpolate(t('lottery.match'), { count: String(matched) })}
                      {(ticket.payout ?? 0) > 0 && <span className="font-bold text-brand-300"> · {money(ticket.payout)}</span>}
                    </span>
                  </li>
                );
              })}
            </ul>
          )}
          {!compact && draw.seed && (
            <div className="text-xs">
              {check === 'idle' && (
                <button type="button" onClick={() => void runCheck()} className="inline-flex items-center gap-1 text-accent-300 underline">
                  <ShieldCheck className="h-3.5 w-3.5" aria-hidden="true" /> {t('lottery.verify')}
                </button>
              )}
              {check === 'ok' && <p className="inline-flex items-center gap-1 text-brand-300"><CheckCircle2 className="h-3.5 w-3.5" aria-hidden="true" /> {t('lottery.verified')}</p>}
              {check === 'fail' && <p className="text-rose-300">{t('lottery.verifyFailed')}</p>}
            </div>
          )}
        </>
      )}
    </Card>
  );
}

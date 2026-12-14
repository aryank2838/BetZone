import { supabase } from '@/lib/supabase';
import type { LotteryDraw, LotteryResponse } from '@/lib/lottery';

const PREVIEW_KEY = 'betzone_lottery_preview';

/**
 * Local preview with fake data: open the dev site with ?lottery-preview=1
 * (and ?lottery-preview=0 to leave it). Only in `npm run dev`; production builds
 * drop the preview code completely.
 */
export function isLotteryPreview(): boolean {
  if (!import.meta.env.DEV || typeof window === 'undefined') return false;
  try {
    const flag = new URLSearchParams(window.location.search).get('lottery-preview');
    if (flag === '1') sessionStorage.setItem(PREVIEW_KEY, '1');
    if (flag === '0') sessionStorage.removeItem(PREVIEW_KEY);
    return sessionStorage.getItem(PREVIEW_KEY) === '1';
  } catch {
    return false;
  }
}

export async function getLottery(): Promise<LotteryResponse> {
  if (import.meta.env.DEV && isLotteryPreview()) {
    return (await import('@/lib/lotteryPreview')).previewGetLottery();
  }
  const { data, error } = await supabase.rpc('get_lottery');
  if (error) throw error;
  return data as LotteryResponse;
}

export async function buyLotteryTickets(drawId: string, tickets: number[][], requestId: string): Promise<{ draw: LotteryDraw }> {
  if (import.meta.env.DEV && isLotteryPreview()) {
    return (await import('@/lib/lotteryPreview')).previewBuy(tickets);
  }
  const { data, error } = await supabase.rpc('buy_lottery_tickets', {
    p_draw_id: drawId,
    p_tickets: tickets,
    p_request_id: requestId,
  });
  if (error) throw error;
  return data as { draw: LotteryDraw };
}

export async function getLotteryPurchase(requestId: string): Promise<
  { status: 'completed'; result: { draw: LotteryDraw } } | { status: 'not_found' }
> {
  const { data, error } = await supabase.rpc('get_lottery_purchase', { p_request_id: requestId });
  if (error) throw error;
  return data as { status: 'completed'; result: { draw: LotteryDraw } } | { status: 'not_found' };
}

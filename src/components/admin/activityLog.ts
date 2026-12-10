/** Plain-language lines for the owner's staff activity log (admin_list_actions). */

export interface ActivityRow {
  id: number;
  created_at: string;
  action: string;
  actor_id: string | null;
  actor_name: string | null;
  actor_is_owner: boolean;
  subject_id: string | null;
  subject_name: string | null;
  amount: number | null;
  game: string | null;
  round_date: string | null;
  metadata: Record<string, unknown>;
}

export interface ActivityAdmin {
  id: string;
  name: string;
  is_owner: boolean;
  is_admin: boolean;
}

export const ACTIVITY_CATEGORIES: Array<{ id: string; label: string; actions: string[] }> = [
  { id: 'all', label: 'Everything', actions: [] },
  { id: 'money', label: 'Deposits & withdrawals', actions: ['approve_add_funds', 'reject_add_funds', 'approve_withdrawal', 'reject_withdrawal'] },
  { id: 'balances', label: 'Balance changes', actions: ['adjust_points', 'adjust_wallet'] },
  { id: 'results', label: 'Results', actions: ['post_open_result', 'post_close_result', 'set_holiday', 'end_holiday'] },
  { id: 'users', label: 'Users & admins', actions: ['ban', 'unban', 'grant_admin', 'revoke_admin', 'verify_email', 'add_blocked_domain'] },
  { id: 'settings', label: 'Settings & UPI IDs', actions: ['set_setting', 'set_deposit_upis'] },
  { id: 'partners', label: 'Partners', actions: ['save_partner', 'pause_partner', 'remove_partner', 'assign_player_partner', 'partner_week_paid', 'save_partner_levels'] },
  { id: 'sports', label: 'Sports', actions: ['set_sport_settings', 'settle_sport_event', 'void_sport_event'] },
  { id: 'lottery', label: 'Lottery', actions: ['set_lottery_settings', 'lottery_add_jackpot', 'void_lottery_draw'] },
  { id: 'support', label: 'Support', actions: ['close_support_ticket'] },
];

const SETTING_NAMES: Record<string, string> = {
  merchant_upi_id: 'UPI ID',
  merchant_name: 'merchant name',
  approval_time_note: 'approval note',
  support_whatsapp: 'support WhatsApp',
  support_email: 'support email',
  max_user_round_points: 'per-user round limit',
  max_number_liability: 'per-number payout limit',
  winners_ticker: 'winners ticker',
  auto_results: 'automatic results',
};

const money = (value: unknown) => `₹${Number(value ?? 0).toLocaleString('en-IN')}`;
const text = (value: unknown) => (typeof value === 'string' && value.trim() ? value.trim() : null);
const signed = (value: number) => (value > 0 ? `+${value.toLocaleString('en-IN')}` : value.toLocaleString('en-IN'));
const withReason = (line: string, reason: unknown) => (text(reason) ? `${line} · reason: ${text(reason)}` : line);

/** One readable line describing what was done (who did it is shown separately). */
export function describeAction(row: ActivityRow): string {
  const m = row.metadata ?? {};
  switch (row.action) {
    case 'approve_add_funds': {
      const bonus = Number(m.first_deposit_bonus ?? 0);
      return `Approved deposit of ${money(row.amount)}${text(m.payment_ref) ? ` · UTR ${text(m.payment_ref)}` : ''}${bonus > 0 ? ` · bonus ${money(bonus)}` : ''}`;
    }
    case 'reject_add_funds':
      return withReason(`Rejected deposit of ${money(row.amount)}${text(m.payment_ref) ? ` · UTR ${text(m.payment_ref)}` : ''}`, m.reason);
    case 'approve_withdrawal':
      return `Approved withdrawal of ${money(row.amount)}${text(m.upi_id) ? ` to ${text(m.upi_id)}` : ''}`;
    case 'reject_withdrawal':
      return withReason(`Rejected withdrawal of ${money(row.amount)}`, m.reason);
    case 'adjust_points':
    case 'adjust_wallet': {
      const which = row.action === 'adjust_points' ? 'play balance' : 'wallet';
      const after = m.new_balance != null ? ` (now ${Number(m.new_balance).toLocaleString('en-IN')})` : '';
      return withReason(`Changed ${which} by ${signed(Number(row.amount ?? 0))}${after}`, m.reason);
    }
    case 'ban': return 'Banned the user';
    case 'unban': return 'Unbanned the user';
    case 'grant_admin': return 'Made the user an admin';
    case 'revoke_admin': return 'Removed admin rights';
    case 'verify_email': return 'Marked the email as verified';
    case 'add_blocked_domain': return `Blocked sign-ups from ${text(m.domain) ?? 'an email domain'}`;
    case 'post_open_result':
    case 'post_close_result': {
      const phase = row.action === 'post_open_result' ? 'open' : 'close';
      const value = [text(m.patti), text(m.digit)].filter(Boolean).join('-');
      const payout = (m.payout ?? null) as { total_paid?: number; winners?: number } | null;
      const paid = payout && payout.total_paid != null
        ? ` · paid ${money(payout.total_paid)} to ${payout.winners ?? 0} winner${payout.winners === 1 ? '' : 's'}`
        : '';
      return `Posted ${row.game ?? ''} ${phase} result${row.round_date ? ` for ${row.round_date}` : ''}${value ? `: ${value}` : ''}${paid}`.replace(/\s+/g, ' ');
    }
    case 'set_holiday':
      return `Set a holiday for ${text(m.game) ?? 'a game'}${text(m.reopens_on) ? ` until ${text(m.reopens_on)}` : ''}`;
    case 'end_holiday':
      return `Ended the holiday for ${text(m.game) ?? 'a game'}`;
    case 'set_setting': {
      const key = text(m.key) ?? 'a setting';
      const value = text(m.value);
      return `Changed ${SETTING_NAMES[key] ?? key}${value ? ` to “${value}”` : ''}`;
    }
    case 'set_deposit_upis': {
      const after = Array.isArray(m.after) ? (m.after as Array<{ upi_id?: string; active?: boolean; daily_limit?: number | null }>) : [];
      const list = after.map((item) => `${item.upi_id}${item.active === false ? ' (off)' : ''}${item.daily_limit ? ` limit ${money(item.daily_limit)}` : ''}`);
      return list.length ? `Saved deposit UPI IDs: ${list.join(', ')}` : 'Saved deposit UPI IDs';
    }
    case 'save_partner':
      return `Saved partner${m.share_percent != null ? ` with a fixed ${m.share_percent}% share` : ' (share from levels)'}`;
    case 'pause_partner': return 'Paused a partner';
    case 'remove_partner': return 'Removed a partner';
    case 'assign_player_partner': return m.partner_id ? 'Assigned the player to a partner' : 'Removed the player from their partner';
    case 'partner_week_paid': return `Marked a partner week as paid${text(m.utr) ? ` · UTR ${text(m.utr)}` : ''}`;
    case 'save_partner_levels': return 'Changed the partner share levels';
    case 'set_sport_settings': return 'Changed sports settings';
    case 'settle_sport_event': return `Settled a sports match${text(m.winner) ? ` · winner: ${text(m.winner)}` : ''}`;
    case 'void_sport_event': return withReason('Cancelled a sports match and refunded bets', m.reason);
    case 'set_lottery_settings': return 'enabled' in m && Object.keys(m).length === 1
      ? (m.enabled ? 'Turned the lottery on' : 'Turned the lottery off')
      : 'Changed lottery settings';
    case 'lottery_add_jackpot': return `Added ${money(row.amount)} of house money to the lottery jackpot`;
    case 'void_lottery_draw': return withReason(`Cancelled a lottery draw and refunded ${Number(m.refunded ?? 0)} tickets`, m.reason);
    case 'close_support_ticket': return 'Closed a support ticket';
    default: return row.action.replace(/_/g, ' ');
  }
}

/** Who did it: the admin's name, or "Automatic" for the results job. */
export function actorLabel(row: ActivityRow): string {
  if (!row.actor_id) return 'Automatic';
  return `${row.actor_name ?? 'Unknown admin'}${row.actor_is_owner ? ' (owner)' : ''}`;
}

/** Money actions are shown with a coloured marker so they stand out. */
export function isMoneyAction(action: string): boolean {
  return ['approve_add_funds', 'reject_add_funds', 'approve_withdrawal', 'reject_withdrawal', 'adjust_points', 'adjust_wallet'].includes(action);
}

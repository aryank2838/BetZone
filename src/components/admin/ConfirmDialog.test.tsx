import { afterEach, describe, expect, it, vi } from 'vitest';
import { cleanup, fireEvent, render, screen } from '@testing-library/react';
import { useCallback, useRef, useState } from 'react';
import ConfirmDialog from '@/components/admin/ConfirmDialog';
import {
  APPROVE_WITHDRAWAL_WARNING, CHANGE_UPI_CONFIRM_TEXT, MAKE_ADMIN_CONFIRM_TEXT, confirmationContent, depositUpisConfirmation,
  type AdminConfirmation, type ConfirmationContent,
} from '@/components/admin/confirmations';
import { useDialogA11y } from '@/lib/useDialogA11y';
import type { AdminUser } from '@/components/admin/UsersTab';
import type { AddFundsRequest, WithdrawalRequest } from '@/components/admin/RequestsTab';

const user: AdminUser = {
  id: 'u1', display_name: 'Asha', email: 'asha@example.invalid', points: 20, wallet: 500,
  is_admin: false, is_banned: false, created_at: '2026-11-01T00:00:00Z',
};
const request: AddFundsRequest = {
  id: 'r1', user_id: 'u1', amount: 750, status: 'pending', payment_ref: 'UTR123456789',
  screenshot_path: 'u1/proof.png', created_at: '2026-11-11T05:00:00Z', processed_at: null, reject_reason: null, user_name: 'Asha',
};
const withdrawal: WithdrawalRequest = {
  id: 'w1', user_id: 'u1', amount: 1200, status: 'pending', upi_id: 'asha@okaxis',
  created_at: '2026-11-11T06:00:00Z', processed_at: null, reject_reason: null, user_name: 'Asha',
};

afterEach(() => {
  cleanup();
  vi.clearAllMocks();
});

describe('admin confirmation content', () => {
  it('shows user, amount, UTR and whether the screenshot was opened before crediting', () => {
    const notOpened = confirmationContent({ kind: 'approve_add_funds', request, screenshotOpened: false });
    expect(notOpened.rows).toEqual([
      ['User', 'Asha'], ['Amount', '750'], ['UTR / reference', 'UTR123456789'], ['Screenshot', 'Not opened yet'],
    ]);
    expect(notOpened.warning).toMatch(/not opened the payment screenshot/);
    const opened = confirmationContent({ kind: 'approve_add_funds', request, screenshotOpened: true });
    expect(opened.rows).toContainEqual(['Screenshot', 'Opened']);
  });

  it('shows user, amount and UPI ID with a paid-first warning before approving a withdrawal', () => {
    const content = confirmationContent({ kind: 'approve_withdrawal', request: withdrawal });
    expect(content.rows).toEqual([['User', 'Asha'], ['Amount', '1200'], ['UPI ID', 'asha@okaxis']]);
    expect(content.warning).toBe('Only approve after you have sent this payment. Approving marks it as paid.');
    expect(content.warning).toBe(APPROVE_WITHDRAWAL_WARNING);
    expect(content.requiredText).toBeUndefined();
  });

  it('requires typing ADMIN only when granting admin rights', () => {
    expect(confirmationContent({ kind: 'set_admin', user, isAdmin: true }).requiredText).toBe(MAKE_ADMIN_CONFIRM_TEXT);
    expect(confirmationContent({ kind: 'set_admin', user, isAdmin: false }).requiredText).toBeUndefined();
    expect(confirmationContent({ kind: 'toggle_ban', user }).confirmLabel).toBe('Ban user');
    expect(confirmationContent({ kind: 'toggle_ban', user: { ...user, is_banned: true } }).confirmLabel).toBe('Unban');
  });

  it('summarises a balance adjustment before it is sent', () => {
    const content = confirmationContent({ kind: 'adjust', user, target: 'wallet', delta: -200, reason: 'Duplicate credit' });
    expect(content.rows).toEqual([
      ['User', 'Asha (asha@example.invalid)'], ['Balance', 'Wallet'], ['Change', '-200'],
      ['Balance after', '500 → 300'], ['Reason', 'Duplicate credit'],
    ]);
    expect(content.danger).toBe(true);
  });

  it('lists the new UPI rotation, marks added and removed IDs, and requires CHANGE UPI when one is added', () => {
    const content = depositUpisConfirmation(
      [{ upi_id: 'old@okaxis', active: true }, { upi_id: 'keep@ybl', active: true }],
      [{ upi_id: 'keep@ybl', active: false }, { upi_id: 'new@okhdfc', active: true }],
    );
    expect(content.rows).toEqual([
      ['1.', 'keep@ybl · Off'],
      ['2.', 'new@okhdfc · On · NEW'],
      ['Removed', 'old@okaxis'],
    ]);
    expect(content.requiredText).toBe(CHANGE_UPI_CONFIRM_TEXT);
  });

  it('does not ask for typed text when UPI IDs are only reordered or turned off', () => {
    const content = depositUpisConfirmation(
      [{ upi_id: 'a@ybl', active: true }, { upi_id: 'b@ybl', active: true }],
      [{ upi_id: 'B@ybl', active: false }, { upi_id: 'a@ybl', active: true }],
    );
    expect(content.requiredText).toBeUndefined();
    expect(content.danger).toBe(false);
  });
});

function Harness({ confirmation, content, onConfirm }: { confirmation?: AdminConfirmation; content?: ConfirmationContent; onConfirm: () => void }) {
  const [open, setOpen] = useState(false);
  return (
    <>
      <button type="button" onClick={() => setOpen(true)}>Open confirm</button>
      {open && (
        <ConfirmDialog
          content={content ?? confirmationContent(confirmation!)}
          busy={false}
          onConfirm={onConfirm}
          onCancel={() => setOpen(false)}
        />
      )}
    </>
  );
}

describe('ConfirmDialog', () => {
  it('blocks the action until the required text is typed', () => {
    const onConfirm = vi.fn();
    const content = depositUpisConfirmation([{ upi_id: 'old@okaxis', active: true }], [{ upi_id: 'new@okhdfc', active: true }]);
    render(<Harness content={content} onConfirm={onConfirm} />);
    fireEvent.click(screen.getByRole('button', { name: 'Open confirm' }));
    const confirm = screen.getByRole('button', { name: 'Save UPI IDs' });
    expect(confirm).toBeDisabled();
    fireEvent.change(screen.getByRole('textbox'), { target: { value: 'change upi' } });
    expect(confirm).toBeDisabled();
    fireEvent.change(screen.getByRole('textbox'), { target: { value: 'CHANGE UPI' } });
    expect(confirm).toBeEnabled();
    fireEvent.click(confirm);
    expect(onConfirm).toHaveBeenCalledTimes(1);
  });

  it('approves a withdrawal only after the admin confirms in the dialog', () => {
    const onConfirm = vi.fn();
    render(<Harness confirmation={{ kind: 'approve_withdrawal', request: withdrawal }} onConfirm={onConfirm} />);
    fireEvent.click(screen.getByRole('button', { name: 'Open confirm' }));
    const dialog = screen.getByRole('alertdialog');
    expect(dialog).toHaveTextContent('asha@okaxis');
    expect(dialog).toHaveTextContent('1200');
    expect(dialog).toHaveTextContent(APPROVE_WITHDRAWAL_WARNING);
    expect(onConfirm).not.toHaveBeenCalled();
    fireEvent.click(screen.getByRole('button', { name: 'I have paid · Approve' }));
    expect(onConfirm).toHaveBeenCalledTimes(1);
  });

  it('closes on Escape without confirming and restores focus to the trigger', () => {
    const onConfirm = vi.fn();
    render(<Harness confirmation={{ kind: 'toggle_ban', user }} onConfirm={onConfirm} />);
    const trigger = screen.getByRole('button', { name: 'Open confirm' });
    trigger.focus();
    fireEvent.click(trigger);
    expect(screen.getByRole('alertdialog')).toHaveTextContent('Asha (asha@example.invalid)');
    expect(document.activeElement).not.toBe(trigger);
    fireEvent.keyDown(document, { key: 'Escape' });
    expect(screen.queryByRole('alertdialog')).not.toBeInTheDocument();
    expect(onConfirm).not.toHaveBeenCalled();
    expect(document.activeElement).toBe(trigger);
  });

  it('only closes the topmost dialog when nested in another dialog', () => {
    const outerClose = vi.fn();
    function Outer() {
      const ref = useRef<HTMLElement>(null);
      const close = useCallback(() => outerClose(), []);
      useDialogA11y(true, ref, close);
      return <section ref={ref} role="dialog" aria-label="Outer"><Harness confirmation={{ kind: 'toggle_ban', user }} onConfirm={vi.fn()} /></section>;
    }
    render(<Outer />);
    fireEvent.click(screen.getByRole('button', { name: 'Open confirm' }));
    fireEvent.keyDown(document, { key: 'Escape' });
    expect(screen.queryByRole('alertdialog')).not.toBeInTheDocument();
    expect(outerClose).not.toHaveBeenCalled();
    fireEvent.keyDown(document, { key: 'Escape' });
    expect(outerClose).toHaveBeenCalledTimes(1);
  });
});

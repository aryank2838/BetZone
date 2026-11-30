import { useState } from 'react';
import { Check, Copy } from 'lucide-react';
import { useToast } from '@/components/ui/toastContext';

/** Copies a value (UTR, UPI ID, amount) to the clipboard and confirms with a toast. */
export default function CopyButton({ value, label }: { value: string; label: string }) {
  const toast = useToast();
  const [copied, setCopied] = useState(false);
  const copy = async () => {
    try {
      await navigator.clipboard.writeText(value);
      setCopied(true);
      toast.show(`Copied ${label}`, 'success');
      window.setTimeout(() => setCopied(false), 1500);
    } catch {
      toast.show(`Couldn't copy ${label}. Select it and copy manually.`, 'error');
    }
  };
  return (
    <button
      type="button"
      onClick={() => { void copy(); }}
      aria-label={`Copy ${label}`}
      className="tap-target shrink-0 gap-1 rounded-control border border-surface-strong px-3 text-xs font-semibold text-ink-soft hover:bg-surface-raised"
    >
      {copied ? <Check className="h-4 w-4 text-brand-400" aria-hidden="true" /> : <Copy className="h-4 w-4" aria-hidden="true" />}
      {copied ? 'Copied' : 'Copy'}
    </button>
  );
}

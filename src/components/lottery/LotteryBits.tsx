/** One glossy lottery ball. */
export function Ball({ n, size = 'md', picked = false, dim = false, pop = false, delayMs = 0 }: {
  n: number;
  size?: 'sm' | 'md' | 'lg';
  picked?: boolean;
  dim?: boolean;
  pop?: boolean;
  delayMs?: number;
}) {
  const sizes = { sm: 'h-8 w-8 text-xs', md: 'h-10 w-10 text-sm', lg: 'h-14 w-14 text-xl' };
  return (
    <span
      className={`inline-grid shrink-0 place-items-center rounded-full font-extrabold tabular-nums ${sizes[size]} ${picked ? 'lottery-ball-picked' : 'lottery-ball'} ${dim ? 'opacity-35 grayscale' : ''} ${pop ? 'lottery-ball-pop' : ''}`}
      style={pop ? { animationDelay: `${delayMs}ms` } : undefined}
    >
      {n}
    </span>
  );
}

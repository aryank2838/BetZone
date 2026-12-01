// matka-results: reads Matka results from two public websites and hands them
// to the database (auto_results_tick), which posts a result only when both
// sites changed to the same valid value. Called every 2 minutes by pg_cron
// around result times, with the x-cron-secret header.
//
// Uses the same secret as sports-sync (SPORTS_CRON_SECRET, Vault:
// sports_cron_secret), so it needs no new secrets.
// SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY are provided by Supabase.
import { createClient } from 'npm:@supabase/supabase-js@2.57.4';
import { SITES, freshUrl } from './sites.ts';

declare const Deno: {
  env: { get(name: string): string | undefined };
  serve(handler: (req: Request) => Response | Promise<Response>): void;
};

interface PlanRow {
  game: string;
  markets: Record<string, string>;
}

function sameSecret(a: string, b: string) {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i += 1) diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return diff === 0;
}

const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } });

const errorText = (err: unknown) => (err instanceof Error ? err.message : String(err)).slice(0, 300);

async function fetchPage(url: string): Promise<string> {
  const response = await fetch(freshUrl(url, Date.now()), {
    headers: {
      'User-Agent': 'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0 Mobile Safari/537.36',
      'Accept': 'text/html',
      'Cache-Control': 'no-cache',
    },
    signal: AbortSignal.timeout(20000),
  });
  if (!response.ok) throw new Error(`HTTP ${response.status}`);
  return await response.text();
}

Deno.serve(async (req) => {
  const secret = Deno.env.get('SPORTS_CRON_SECRET') ?? '';
  const given = req.headers.get('x-cron-secret') ?? '';
  if (!secret || !sameSecret(given, secret)) return json({ error: 'Unauthorized' }, 401);

  const supabase = createClient(
    Deno.env.get('SUPABASE_URL') ?? '',
    Deno.env.get('SUPABASE_SERVICE_ROLE_KEY') ?? '',
    { auth: { persistSession: false } },
  );

  // Which games are waiting for a result now, and each game's name on each site.
  const { data: plan, error: planError } = await supabase.rpc('auto_results_plan');
  if (planError) return json({ error: planError.message }, 500);
  const rows = (plan ?? []) as PlanRow[];
  if (rows.length === 0) return json({ due: 0 });

  // Both sites are read at the same moment; one failing never stops the other.
  const pages = await Promise.allSettled(SITES.map((site) => fetchPage(site.url)));
  const sources: Record<string, { ok: boolean; error: string | null; markets: Record<string, string | null> }> = {};
  SITES.forEach((site, index) => {
    const page = pages[index];
    if (page.status === 'rejected') {
      sources[site.id] = { ok: false, error: errorText(page.reason), markets: {} };
      return;
    }
    const markets: Record<string, string | null> = {};
    for (const row of rows) {
      const name = row.markets?.[site.id];
      markets[row.game] = name ? site.read(page.value, name) : null;
    }
    sources[site.id] = { ok: true, error: null, markets };
  });

  const { data, error } = await supabase.rpc('auto_results_tick', { p_sources: sources });
  if (error) return json({ error: error.message, sources }, 500);
  return json({ due: rows.length, sources, result: data });
});

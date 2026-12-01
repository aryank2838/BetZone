// Reads Matka results from public result websites.
//
// Neither site dates its results, and until a market declares, each one keeps
// showing the previous result. So this file only reports what each page shows
// right now; the database (auto_results_tick) decides whether a value is new.

export type SiteId = 'dpbossss' | 'sattamatkajodi';

export interface Site {
  id: SiteId;
  url: string;
  /** The text shown for each market, or null when the market is not on the page. */
  read(html: string, market: string): string | null;
}

function escapeRegExp(text: string): string {
  return text.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
}

function clean(text: string): string {
  return text.replace(/&nbsp;/gi, ' ').replace(/\s+/g, ' ').trim();
}

/**
 * The single value matched for a market. When the page shows the same market
 * twice with different values, nothing is trusted (null).
 */
function onlyValue(html: string, pattern: RegExp): string | null {
  const values = new Set<string>();
  for (const match of html.matchAll(pattern)) values.add(clean(match[1]));
  return values.size === 1 ? [...values][0] : null;
}

export const SITES: Site[] = [
  {
    // <h4>KALYAN</h4>
    // <span>500-5</span>
    id: 'dpbossss',
    url: 'https://dpbossss.com/',
    read(html, market) {
      const name = escapeRegExp(market);
      return onlyValue(html, new RegExp(`<h4>\\s*${name}\\s*</h4>\\s*<span>([^<]*)</span>`, 'gi'));
    },
  },
  {
    // <span style="color:blue;">KALYAN</span><br>
    // <span style="color:black;">500-5</span><br>
    id: 'sattamatkajodi',
    url: 'https://sattamatkajodi.com/',
    read(html, market) {
      const name = escapeRegExp(market);
      return onlyValue(
        html,
        new RegExp(`<span style="color:[a-z]+;?">\\s*${name}\\s*</span>\\s*<br\\s*/?>\\s*<span style="color:black;?">([^<]*)</span>`, 'gi'),
      );
    },
  },
];

/** Adds a changing query so a cached copy of the page is never returned. */
export function freshUrl(url: string, now: number): string {
  return `${url}${url.includes('?') ? '&' : '?'}t=${now}`;
}

import { describe, expect, it } from 'vitest';
import { SITES, freshUrl } from './sites';

const dpboss = SITES.find((site) => site.id === 'dpbossss')!;
const jodi = SITES.find((site) => site.id === 'sattamatkajodi')!;

// Trimmed copies of the markup each site used on 30 Nov 2026.
const DPBOSS_PAGE = `
<span class="h8">MILAN DAY</span><span class="h9">111-11-111</span><button onclick="window.location.reload()">Refresh</button>
  <div >
    <h4>MILAN DAY</h4>
    <span>246-27-278</span>
    <p>03:05 PM &nbsp;&nbsp; 05:05 PM</p>
  </div>
  <div >
    <h4>MAIN BAZAR DAY</h4>
    <span>146-1</span>
  </div>
  <div class="bg-ylw">
    <h4>KALYAN</h4>
    <span>500-5</span>
    <p>03:45 PM &nbsp;&nbsp; 05:45 PM</p>
  </div>
  <div >
    <h4>MAIN BAZAR</h4>
    <span> 468-85-348 </span>
  </div>
  <div >
    <h4>MILAN NIGHT</h4>
    <span>Loading...</span>
  </div>`;

const JODI_PAGE = `
<div class="live-card"><span class="live-name">MILAN DAY</span><span class="live-number">111-11-111</span></div>
<div class="result-row">
<span style="color:green;">MILAN DAY</span><br>
<span style="color:black;">246-27-278</span><br>
<span class="result-time">(03:05 PM - 05:05 PM)</span></div>
<div class="result-gold">
<span style="color:blue;">KALYAN</span><br>
<span style="color:black;">500-5</span><br>
</div>
<div class="result-row">
<span style="color:red;">TIME BAZAR NIGHT</span><br>
<span style="color:black;">Holiday</span><br>
</div>
<div class="result-gold">
<span style="color:blue;">MAIN BAZAR</span><br>
<span style="color:black;">468-85-348</span><br>
</div>`;

describe('dpbossss.com', () => {
  it('reads each market from its card, not the live strip', () => {
    expect(dpboss.read(DPBOSS_PAGE, 'KALYAN')).toBe('500-5');
    expect(dpboss.read(DPBOSS_PAGE, 'MILAN DAY')).toBe('246-27-278');
    expect(dpboss.read(DPBOSS_PAGE, 'MAIN BAZAR')).toBe('468-85-348');
  });

  it('does not confuse MAIN BAZAR with MAIN BAZAR DAY', () => {
    expect(dpboss.read(DPBOSS_PAGE, 'MAIN BAZAR DAY')).toBe('146-1');
    expect(dpboss.read(DPBOSS_PAGE.replace('<h4>MAIN BAZAR</h4>', '<h4>OTHER</h4>'), 'MAIN BAZAR')).toBeNull();
  });

  it('passes placeholder text through for the database to reject', () => {
    expect(dpboss.read(DPBOSS_PAGE, 'MILAN NIGHT')).toBe('Loading...');
  });

  it('returns null for a missing market or two different values', () => {
    expect(dpboss.read(DPBOSS_PAGE, 'SRIDEVI')).toBeNull();
    const twice = `${DPBOSS_PAGE}<h4>KALYAN</h4><span>123-6</span>`;
    expect(dpboss.read(twice, 'KALYAN')).toBeNull();
    const same = `${DPBOSS_PAGE}<h4>KALYAN</h4><span>500-5</span>`;
    expect(dpboss.read(same, 'KALYAN')).toBe('500-5');
  });
});

describe('sattamatkajodi.com', () => {
  it('reads each market from its result row, not the live strip', () => {
    expect(jodi.read(JODI_PAGE, 'KALYAN')).toBe('500-5');
    expect(jodi.read(JODI_PAGE, 'MILAN DAY')).toBe('246-27-278');
    expect(jodi.read(JODI_PAGE, 'MAIN BAZAR')).toBe('468-85-348');
  });

  it('passes Holiday through and returns null for a missing market', () => {
    expect(jodi.read(JODI_PAGE, 'TIME BAZAR NIGHT')).toBe('Holiday');
    expect(jodi.read(JODI_PAGE, 'MILAN NIGHT')).toBeNull();
  });
});

describe('freshUrl', () => {
  it('adds a changing query', () => {
    expect(freshUrl('https://dpbossss.com/', 5)).toBe('https://dpbossss.com/?t=5');
    expect(freshUrl('https://x.test/?a=1', 5)).toBe('https://x.test/?a=1&t=5');
  });
});

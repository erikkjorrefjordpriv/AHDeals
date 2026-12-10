"""The market's pace, for AHDeals: how fast an auction goes at its price, per item and segment - AHDeals/Market.lua.

From the archived scans (turnover.py: an auction that could not have expired and is gone at the next scan), as a rate
per hour of an auction:
  - position: the rate at a price over the cheapest other auction of the item, against the rate of the cheapest one
    (pos = cheapest, up to 5 % over, 5-25 % over, more)
  - segment: role (turnover.ROLES) x kind x 10 levels, each pulled toward the one above it (role x kind, role, all)
    as much as it lacks data: rate = (gone + K x rate above) / (auction-hours at the cheapest price + K)
  - item: the same, pulled toward its segment
"Gone" is bought or taken back. The scale makes it our real chance: it is fitted on our own posts (log P with the
price against the cheapest other auction, then sold or came back) - the rates in Market.lua have it already.

  python market.py      measure, fit, write Market.lua and print the summary (report.py runs it)
"""
import math, os, statistics, time
from collections import defaultdict, deque
import ahdata, params, segments, selltest, turnover as T

POS = ('cheapest', 'up to 5 % over', '5-25 % over', 'more')
LIMITS = (1.0001, 1.05, 1.25)
K_SEG, K_ITEM = 200.0, 24.0  # how many auction-hours of its own a segment / an item needs to count as much as the prior
ITEM_MIN = 4.0  # auction-hours an item needs to get a rate of its own in Market.lua
# the guard: Market.lua is only written with enough to go on, else the one there stays (a new archive, a few scans,
# would replace a good model with a thin one). The scale needs our own posts; with fewer it stays 1.
MIN_SCANS, MIN_HOURS, MIN_POSTS = 10, 6.0, 30
OUT = os.path.join(os.path.dirname(ahdata.here), 'Market.lua')


def pos_index(ratio):
    if ratio is None or ratio <= LIMITS[0]: return 0
    return 1 if ratio <= LIMITS[1] else 2 if ratio <= LIMITS[2] else 3


def seg_keys(role, kind, req):
    b = segments.band(req) or '?'  # (the level bands all share - segments.py)
    kind = kind or '?'  # (an item the game has told us nothing of yet - 9.12.2026 one of our posts stopped it all)
    return [role + '|' + kind + '|' + b, role + '|' + kind, role, '*']


FAIR_DAYS, FAIR_MIN = 7, 5
lows = defaultdict(list)  # key -> its lowest price in each scan of the last FAIR_DAYS days (measure fills it)


SALE_P, CANCEL_P = 0.9, 0.1  # cheapest-first: how likely a gone auction was bought


def measure(db, items, cheapest_first=True):
    """{key: [hours at pos 0..3, gone at pos 0..3]}, hours of all scans. cheapest_first: copies of an item are alike,
    buyers take the cheapest - gone while no older cheaper one stayed and no new cheaper one came: bought (SALE_P);
    else taken back or reposted (CANCEL_P). Without it: gone less those with a new cheaper one."""
    gear = {k for k, m in items.items() if m[0] in T.GEAR}
    acc = defaultdict(lambda: [0.0] * 4 + [0] * 4)
    window, span = [], 0.0
    lows.clear()
    for t, path in T.scan_files(db):
        L = T.listings(path, gear)
        if time.time() - t <= FAIR_DAYS * 86400:
            for k, l in L.items(): lows[k].append(min(p for p, _ in l))
        window = (window + [(t, L)])[-3:]
        if len(window) < 3: continue
        (t0, A), (t1, B), (_, C) = window
        dt = t1 - t0
        if dt < 8 * 3600: span += dt / 3600
        for key, pr, n, g, lo, cheaper in T.gone_between(A, B, C, dt):
            i = pos_index(pr / lo)
            a = acc[key]
            a[i] += n * dt / 3600
            if cheapest_first:
                if g:
                    still = {p for p, _ in B.get(key, [])}
                    older_cheaper = any(p < pr and p in still for p, _ in A[key])
                    a[4 + i] += g * (CANCEL_P if older_cheaper or cheaper else SALE_P)
            else:
                a[4 + i] += g - (g if cheaper else 0)  # a cheaper one came: taken back and posted again, likely
    return acc, span


def build(db, cheapest_first=True):
    items = {k: (kd, sl, r, sfx) for k, kd, sl, r, sfx in db.execute(
        'select key, kind, slot, req, sfx from items where quality >= 2')}
    acc, span = measure(db, items, cheapest_first)
    # position: rate at each against the cheapest (auctions with a suffix - what we buy)
    tot = [0.0] * 8
    for key, a in acc.items():
        if items[key][3]:
            for i in range(8): tot[i] += a[i]
    base = tot[4] / max(1e-9, tot[0])
    pos = [round((tot[4 + i] / max(1e-9, tot[i])) / base, 3) if tot[i] > 0 else 1.0 for i in range(4)]
    # segments, from the top down
    node = defaultdict(lambda: [0.0, 0])  # adjusted hours (as at the cheapest price), gone
    adj = {}
    for key, a in acc.items():
        h = sum(a[i] * pos[i] for i in range(4)); gone = sum(a[4:])
        adj[key] = (h, gone)
        kind, slot, req, sfx = items[key]
        for s in seg_keys(T.role(sfx), kind, req):
            node[s][0] += h; node[s][1] += gone
    rate = {'*': node['*'][1] / max(1e-9, node['*'][0])}
    for depth in (1, 2, 3):
        for s, (h, gone) in node.items():
            parts = s.split('|')
            if s == '*' or len(parts) != depth: continue
            parent = '|'.join(parts[:-1]) if depth > 1 else '*'
            prior = rate.get(parent, rate['*'])
            rate[s] = (gone + K_SEG * prior) / (h + K_SEG)
    item_rate = {}
    for key, (h, gone) in adj.items():
        if h < ITEM_MIN: continue
        kind, slot, req, sfx = items[key]
        prior = next(rate[s] for s in seg_keys(T.role(sfx), kind, req) if s in rate)
        item_rate[key] = (gone + K_ITEM * prior) / (h + K_ITEM)
    return items, pos, rate, item_rate, span, sum(a[0] for a in adj.values())


def our_posts(db):
    """our posts with an outcome: (key, ratio, hours, sold)"""
    log = db.execute("select kind, t, key, name, b, ratio, mail from log where kind in ('P', 'S', 'X', 'E', 'C') "
                     "order by t, seq").fetchall()
    open_, out, now = defaultdict(deque), [], time.time()
    for kind, t, key, name, b, ratio, mail in log:
        if kind == 'P':
            if ratio is not None and key: open_[name].append((t, key, ratio, b or 8))
        elif open_[name]:
            pt, key, ratio, hours = open_[name].popleft()
            out.append((key, None if ratio < 0 else ratio, hours, kind in ('S', 'X')))
    return out


def predict(key, ratio, hours, items, pos, rate, item_rate, scale):
    m = items.get(key)
    if not m: return None
    r = item_rate.get(key) or next(rate[s] for s in seg_keys(T.role(m[3]), m[0], m[2]) if s in rate)
    return 1 - math.exp(-scale * r * pos[pos_index(ratio)] * hours)


def fit_scale(posts, items, pos, rate, item_rate):
    """the scale with the least log loss on our posts"""
    best = None
    for i in range(1, 301):
        s = i / 100
        loss = 0
        for key, ratio, hours, sold in posts:
            p = predict(key, ratio, hours, items, pos, rate, item_rate, s)
            if p is None: continue
            p = min(max(p, 1e-4), 1 - 1e-4)
            loss -= math.log(p if sold else 1 - p)
        if best is None or loss < best[1]: best = (s, loss)
    return best


def write(pos, rate, item_rate, scale, span):
    roles = {('of ' + s): r for r, l in T.ROLES.items() for s in l}
    lines = ['-- written by tools/market.py from the archived scans (%s, %.0f hours of scans): how fast auctions go' %
             (time.strftime('%Y-%m-%d %H:%M'), span),
             '-- rates per hour of an auction at the cheapest price, already scaled to our own sales; pos = the rate at a price',
             '-- up to 5 %, 5-25 %, more than 25 % over the cheapest other auction, against the cheapest',
             'AHDealsMarket = {',
             '  t = %d, scale = %.2f, pos = { %s },' % (time.time(), scale, ', '.join('%.3f' % p for p in pos))]
    # the algorithm's parameters (tools/params.py), with what a unit brings when its first post runs out (selltest.py)
    lines += params.lua({'SELL_FALL': selltest.fallback()})
    lines += ['  role = {']
    lines += ['    ["%s"] = "%s",' % (s.replace('"', '\\"'), r) for s, r in sorted(roles.items())]
    lines += ['  },', '  seg = {']
    lines += ['    ["%s"] = %.5f,' % (s, r * scale) for s, r in sorted(rate.items())]
    lines += ['  },', '  item = {']
    lines += ['    ["%s"] = %.5f,' % (k, r * scale) for k, r in sorted(item_rate.items())]
    # fair: the usual cheapest price (median of its lowest per scan) - few of our posts sold above it
    lines += ['  },', '  fair = {']
    lines += ['    ["%s"] = %d,' % (k, statistics.median(v)) for k, v in sorted(lows.items()) if len(v) >= FAIR_MIN]
    lines += ['  },', '}', '']
    with open(OUT + '.part', 'w', encoding='utf-8', newline='\n') as f:
        f.write('\n'.join(lines))
    os.replace(OUT + '.part', OUT)


def main():
    db = ahdata.connect()
    scans = db.execute('select count(*) from scans where reread = 0').fetchone()[0]
    posts = our_posts(db)
    # both ways of counting sales, the one that tells our own posts better wins
    fits = []
    for cf in (True, False):
        b = build(db, cf)
        scale, loss = fit_scale(posts, *b[:1], *b[1:4])
        fits.append((loss, cf, scale, b))
    db.close()
    loss, cf, scale, (items, pos, rate, item_rate, span, hours) = min(fits, key=lambda f: f[0])
    if scans < MIN_SCANS or span < MIN_HOURS:
        print('not enough to go on yet (%d scans, %.0f hours of them; %d scans and %.0f hours wanted) - Market.lua left as it is'
              % (scans, span, MIN_SCANS, MIN_HOURS))
        return
    if len(posts) < MIN_POSTS:
        print('only %d of our posts with an outcome (%d wanted) - scale 1' % (len(posts), MIN_POSTS))
        scale = 1.0
    print('sales counted %s (log loss on our posts: cheapest-first %.1f, gone less reposts %.1f)' % (
        'cheapest-first' if cf else 'as gone less reposts', fits[0][0], fits[1][0]))
    write(pos, rate, item_rate, scale, span)
    print('%.0f hours of scans, %.0f auction-hours; %d items with a rate of their own, %d segments' % (
        span, hours, len(item_rate), len(rate)))
    print('price against the cheapest other auction of the item (rate against the cheapest): ' +
          ', '.join('%s %.2f' % (POS[i], pos[i]) for i in range(4)))
    print('scale to our own sales: %.2f (fitted on %d of our posts)' % (scale, len(posts)))
    bins = defaultdict(lambda: [0, 0, 0.0])
    for key, ratio, h, sold in posts:
        p = predict(key, ratio, h, items, pos, rate, item_rate, scale)
        if p is None: continue
        b = bins[min(4, int(p * 5))]; b[0] += 1; b[1] += sold; b[2] += p
    print('our posts - chance said / sold:')
    for b in sorted(bins):
        n, s, ps = bins[b]
        print('  %3d-%3d %%: %3d posts, said %3.0f %%, sold %3.0f %%' % (b * 20, b * 20 + 20, n, 100 * ps / n, 100 * s / n))
    top = sorted(((r, s) for s, r in rate.items() if s.count('|') == 1), reverse=True)
    print('per 8 hours at the cheapest price, fastest role x kind: ' + ', '.join(
        '%s %.0f %%' % (s, 100 * (1 - math.exp(-8 * r * scale))) for r, s in top[:5]))
    print('slowest: ' + ', '.join('%s %.0f %%' % (s, 100 * (1 - math.exp(-8 * r * scale))) for r, s in top[-5:]))


if __name__ == '__main__':
    main()

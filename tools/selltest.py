"""The price trial (AHDeals.lua NS.TrialPick, from 5.12.2026): which first price brings the most, learned with each mail.

A first post (none of ours ran out since its last sale) where nothing cheaper sits close - none out ("none"), the
cheapest other 1.1 - 1.3 x its worth ("near"), 1.3 x and more ("far") - goes at one of SELL_ARMS x its worth (1: the
plain price). Per case and price: the first posts of the log's last SELL_WINDOW days (as logged - P's ctx, its 8th
field - or before that by the price against the value), the share sold, what a unit brings (sold: 95 % of the price;
else SELL_FALL x its worth) and how often the addon draws it now. The same numbers as the addon's "/ahdeals selltest".

SELL_FALL: what a unit brought, x its worth at its first post, when that post (at the plain price) ran out: 95 % of the
sale - the deposits lost, its first post's too - SELL_TEMPO x the sale per day from the first post (fallback(); market.py
writes it to Market.lua).

  python selltest.py
"""
import math, os, re, statistics
from collections import defaultdict, deque
import ahdata, params

ADDON = os.path.dirname(ahdata.here)
PRM = params.current()
ARMS = tuple(float(x) for x in re.search(r'SELL_ARMS = \{ ([^}]*) \}', open(
    os.path.join(ADDON, 'AHDeals.lua'), encoding='utf-8').read()).group(1).split(','))
TEMPO, FALL_DAYS, FALL_MIN = 0.1, 14, 30


def case_of(worth, cheapest):
    if not cheapest:
        return 'none'
    g = cheapest / worth
    return 'far' if g >= 1.3 else 'near' if g >= 1.1 else None


def cell(ctx, price):
    """NS.TrialCell: 'near:2' (the case, the index of the price in ARMS from 1) or None"""
    f = (ctx or '').split('|')
    m = re.match(r'^([a-z]+):([\d.]+)$', f[7] if len(f) > 7 else '')
    if m:
        case, r = m.group(1), float(m.group(2))
    else:
        v = float(f[2]) if len(f) > 2 and f[2] else None
        live = float(f[0]) if f and f[0] else None
        if not v or v <= 0 or not price or price <= 0 or (live and price > live):
            return None
        case, r = case_of(v, live), price / v
        if not case:
            return None
    for i, a in enumerate(ARMS, 1):
        if abs(r / a - 1) <= 0.04:
            return '%s:%d' % (case, i)
    return None


def stats(db, realm, now):
    """NS.TrialStats: {cell: [posts done, sold]} of the first posts of the last SELL_WINDOW days (in the log's order)"""
    cells, open_, since = {}, defaultdict(deque), defaultdict(int)
    frm = now - PRM['SELL_WINDOW'] * 86400
    for kind, t, name, qty, a, ctx in db.execute(
            "select kind, t, name, qty, a, ctx from log where realm = ? and kind in ('P', 'S', 'E') order by t, seq",
            (realm,)):
        if not name:
            continue
        if kind == 'P':
            c = cell(ctx, a) if since[name] == 0 and t >= frm and (qty or 1) == 1 and ctx else None
            open_[name].append(c)
        else:
            since[name] = 0 if kind == 'S' else since[name] + 1
            c = open_[name].popleft() if open_[name] else None
            if c:
                s = cells.setdefault(c, [0, 0])
                s[0] += 1
                s[1] += kind == 'S'
    return cells


def probs(cells, case, arms, fall):
    """NS.TrialProbs (the same draws): arms = [{'i', 'r'}] -> each with q, sd, n, s, e, p"""
    N = PRM['SELL_PRIOR_N']
    b = cells.get('%s:1' % case, [0, 0])
    q1 = (b[1] + PRM['SELL_QBASE'] * N) / (b[0] + N)
    L1 = math.log(q1 / (1 - q1))
    for a in arms:
        n, s = cells.get('%s:%d' % (case, a['i']), [0, 0])
        qp = PRM['SELL_QBASE'] if a['i'] == 1 else 1 / (1 + math.exp(-(L1 - PRM['SELL_SLOPE'] * math.log(ARMS[a['i'] - 1]))))
        A, B = s + qp * N, n - s + (1 - qp) * N
        a.update(n=n, s=s, q=A / (A + B), sd=math.sqrt(A * B / ((A + B) ** 2 * (A + B + 1))), p=0.0)
        a['e'] = a['q'] * 0.95 * a['r'] + (1 - a['q']) * fall
    seed, D = 12345, 400

    def u():
        nonlocal seed
        seed = (seed * 1103515245 + 12345) % 2147483648
        return (seed + 0.5) / 2147483648
    for _ in range(D):
        best = be = None
        for a in arms:
            z = math.sqrt(-2 * math.log(u())) * math.cos(6.2831853 * u())
            q = max(0.0, min(1.0, a['q'] + a['sd'] * z))
            e = q * 0.95 * a['r'] + (1 - q) * fall
            if be is None or e > be:
                best, be = a, e
        best['p'] += 1 / D
    ex = PRM['SELL_EXPLORE']
    for a in arms:
        a['p'] = ex + (1 - ex * len(arms)) * a['p']
    return arms


def fallback(db=None, now=None):
    """SELL_FALL: what a unit brought (x its worth) when its first post, at the plain price, ran out - None: too few"""
    import time
    db = db or ahdata.connect()
    now = now or time.time()
    vals = []
    for (realm,) in db.execute('select distinct realm from log'):
        chain, open_, since, firsts = defaultdict(list), defaultdict(deque), defaultdict(int), []
        for kind, t, name, qty, a, c, ctx in db.execute(
                "select kind, t, name, qty, a, c, ctx from log where realm = ? and kind in ('P', 'S', 'E') "
                "order by t, seq", (realm,)):
            if not name:
                continue
            if kind == 'P':
                f = (ctx or '').split('|')
                v = float(f[2]) if len(f) > 2 and f[2] else None
                p = dict(t=t, price=a or 0, dep=c or 0, v=v, out=None)
                if since[name] == 0 and (qty or 1) == 1 and v and 0.95 <= p['price'] / v < 1.05 \
                        and t >= now - FALL_DAYS * 86400:
                    firsts.append((name, p))
                chain[name].append(p); open_[name].append(p)
            else:
                since[name] = 0 if kind == 'S' else since[name] + 1
                if open_[name]:
                    p = open_[name].popleft()
                    p['out'], p['at'], p['paid'] = kind, t, (a or 0) / max(1, qty or 1)
        for name, p0 in firsts:
            if p0['out'] != 'E':
                continue
            lost, p, n = 0, p0, 0
            while p and p['out'] == 'E' and n < 6:
                lost += p['dep']; n += 1
                p = next((q for q in chain[name] if q['t'] >= p['at'] and not q.get('taken') and q is not p0), None)
                if p:
                    p['taken'] = True
            if p and p['out'] == 'S':
                days = (p['at'] - p0['t']) / 86400
                vals.append((0.95 * p['paid'] - lost - TEMPO * p['paid'] * days) / p0['v'])
    return round(statistics.mean(vals), 3) if len(vals) >= FALL_MIN else None


def main():
    import time
    db = ahdata.connect()
    now = time.time()
    fall = fallback(db, now)
    print('A unit whose first post ran out brought %s x its worth in the end (in use: %.2f - Market.lua after /reload)' % (
        '%.2f' % fall if fall is not None else 'too few to tell', PRM['SELL_FALL']))
    fall = PRM['SELL_FALL']
    names = {'none': 'none out', 'near': 'cheapest other 1.1-1.3 x', 'far': 'cheapest other 1.3 x and more'}
    for (realm,) in db.execute("select distinct realm from log where kind = 'P'"):
        cells = stats(db, realm, now)
        if not cells:
            continue
        print('%s, first posts of the last %d days:' % (realm, PRM['SELL_WINDOW']))
        for case in ('none', 'near', 'far'):
            arms = [{'i': i, 'r': m} for i, m in enumerate(ARMS, 1) if case != 'near' or m <= 1.25]
            print('  %s:' % names[case])
            for a in probs(cells, case, arms, fall):
                print('    %.2f x: %3d sold of %3d (posterior %2d%%), brings %.2f x the worth - drawn %2d%%' % (
                    ARMS[a['i'] - 1], a['s'], a['n'], round(100 * a['q']), a['e'], round(100 * a['p'])))


if __name__ == '__main__':
    main()

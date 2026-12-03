"""Our own buys (ahdata.py: flips) run through AHDeals' alternatives rule on the scan before each buy.

The rule as in AHDeals.lua equivalents(): other gear of the same kind and slot, 5 levels under to 2 over, as good or
better, with 3 auctions and more out, at their own normal price; with EQ_K of them under the sell price the deal sells at
the EQ_K-th at most - left out when the profit is then too small. Demand.lua's class model is read from the addon.

  python backtest.py            the rule as it is (EQ_K from AHDeals.lua) and a few other EQ_K
  python backtest.py -v         every buy the rule would stop
"""
import math, os, re, statistics, sys
from collections import defaultdict
import ahdata, params

ADDON = os.path.dirname(ahdata.here)
src = open(os.path.join(ADDON, 'AHDeals.lua'), encoding='utf-8').read()
dem = open(os.path.join(ADDON, 'Demand.lua'), encoding='utf-8').read()
PRM = params.current()  # the algorithm's parameters (AHDeals.lua PRM + tools/params.py)
EQ_K, LIKE, SUB_DOWN, SUB_UP = int(PRM['EQ_K']), PRM['LIKE'], int(PRM['SUB_DOWN']), int(PRM['SUB_LEVELS'])
PROFILE, PROFILE_BETTER, BETTER, OUTLIER = PRM['PROFILE'], PRM['PROFILE_BETTER'], PRM['BETTER'], PRM['OUTLIER']
FLOOD, CUT = int(PRM['MIN_NORMAL']), 0.05
ARMORISH = {'cloth', 'leather', 'mail', 'plate', 'cloak', 'jewelry', 'shield'}

# --- Demand.lua
CLASSES = {k: int(v) for k, v in re.findall(r'(\w+) = (\d+)', re.search(r'D\.CLASSES = \{(.*?)\}', dem).group(1))}
ARMOR = {c: {k: (int(a), int(b)) for k, a, b in re.findall(r'(\w+) = \{ (\d+), (\d+) \}', body)}
         for c, body in re.findall(r'^  (\w+) = \{ (.*?) \},$', re.search(r'D\.ARMOR = \{(.*?)\n\}', dem, re.S).group(1), re.M)}
SHIELD = {k: float(v) for k, v in re.findall(r'(\w+) = ([\d.]+)', re.search(r'D\.SHIELD = \{(.*?)\}', dem).group(1))}
OFFHAND = {k: float(v) for k, v in re.findall(r'(\w+) = ([\d.]+)', re.search(r'D\.OFFHAND = \{(.*?)\}', dem).group(1))}
WEIGHTS, cur = {}, None
for ln in dem[dem.index('D.WEIGHTS = {'):dem.index('local ANCHORS')].split('\n'):
    m = re.match(r'^  (\w+) = \{', ln)
    if m: cur = m.group(1); WEIGHTS[cur] = {}
    m = re.search(r'\[(\d+)\] = \{(.*?)\}', ln)
    if m and cur: WEIGHTS[cur][int(m.group(1))] = {k: float(v) for k, v in re.findall(r'(\w+) = ([\d.]+)', m.group(2))}
ANCH = [int(x) for x in re.search(r'local ANCHORS = \{ (.*?) \}', dem).group(1).split(',')]


def weights_at(cls, level):
    w, level = WEIGHTS[cls], max(1, min(60, int(level)))
    lo, hi = 1, 60
    for a in ANCH:
        if a <= level: lo = a
        if a >= level and hi == 60: hi = a
    hi = max(hi, lo)
    t = 0 if hi == lo else (level - lo) / (hi - lo)
    out = {k: v * (1 - t) for k, v in w[lo].items()}
    for k, v in w[hi].items(): out[k] = out.get(k, 0) + v * t
    return out


def value(cls, pts, level):
    w = weights_at(cls, level)
    return sum(x * w.get(k, 0.05 if k == 'res' else 0) for k, x in pts.items())


def wears(cls, kind, slot, level):
    if kind in ('cloth', 'leather', 'mail', 'plate'):
        r = ARMOR.get(cls, {}).get(kind)
        return 1 if r and r[0] <= level <= r[1] else 0
    if kind == 'shield': return SHIELD.get(cls, 0)
    if kind == 'jewelry' and slot == 'off-hand': return OFFHAND.get(cls, 0)
    return 1


def like(x, y):
    xy = sum(v * y.get(k, 0) for k, v in x.items())
    xx, yy = sum(v * v for v in x.values()), sum(v * v for v in y.values())
    return xy / math.sqrt(xx * yy) if xx > 0 and yy > 0 else 0


def points(s):
    return {a: float(b) for a, b in (p.split('=') for p in s.split(','))} if s and s != '-' else None


# --- the data
db = ahdata.connect()
ITEMS = {k: dict(kind=kd, slot=sl, req=r, q=q, stats=points(st)) for k, kd, sl, r, q, st in
         db.execute('select key, kind, slot, req, quality, stats from items')}
SCANS = [t for t, in db.execute('select t from scans where reread = 0 order by t')]
NORMAL = defaultdict(list)  # key -> lowest price of each scan it was in (its own normal price: the median)
for k, lo in db.execute('select key, lo from price where n > 0'): NORMAL[k].append(lo)
_cache = {}


def scan(t):
    if t not in _cache:
        _cache.clear()
        idx = defaultdict(list)
        for k, u in ahdata.auctions(t).items():
            it = ITEMS.get(k)
            if it and it['kind'] in ARMORISH and it['req'] and (it['q'] or 0) >= 2:
                idx[(it['kind'], it['slot'], it['req'])].append((k, u))
        _cache[t] = idx
    return _cache[t]


def alternatives(key, t, P):
    """[(price as ours, key, price, share)] under P, None when the item cannot be compared"""
    g = ITEMS.get(key)
    if not g or g['kind'] not in ARMORISH or not g['stats'] or not g['req']: return None
    L, mine = g['req'], g['stats']
    wts, base = {}, 0
    for c, sh in CLASSES.items():
        w = sh * wears(c, g['kind'], g['slot'], L)
        if w > 0:
            v = value(c, mine, L); wts[c] = w * v; base += w * v * v
    if base <= 0: return None
    units = []
    for l in range(L - SUB_DOWN, L + SUB_UP + 1):
        for k, u in scan(t).get((g['kind'], g['slot'], l), []):
            a = ITEMS[k]
            if k == key or (a['q'] or 2) < (g['q'] or 2) or len(u) < FLOOD or not a['stats']: continue
            lk = like(mine, a['stats'])
            if lk < PROFILE_BETTER: continue
            share = sum(w * value(c, a['stats'], L) for c, w in wts.items()) / base
            if lk < PROFILE and share < BETTER: continue
            if share < LIKE: continue
            share = min(share, 1.5)
            normal = OUTLIER * statistics.median(NORMAL[k]) if NORMAL[k] else 0
            units += [(p / share, k, p, share) for p in u if p >= normal and p / share < P]
    return sorted(units)


def cases():
    """the buys after the first scan: (outcome, name, key, cost, price it went or was posted for, scan before)"""
    posted = defaultdict(list)
    for name, a in db.execute("select name, a from log where kind = 'P' order by t"): posted[name].append(a)
    out = []
    for key, name, bought, cost, paid, outcome in db.execute(
            'select key, name, bought, cost, paid, outcome from flips where outcome != "open"'):
        before = [t for t in SCANS if t <= bought + 60]
        if not before or bought - before[-1] > 3 * 3600: continue
        P = paid if outcome == 'sold' else (posted[name][0] if posted[name] else None)
        if P: out.append((outcome, name, key, cost, P, before[-1]))
    return out


def judge(k, min_profit, min_roi, verbose=False):
    res = defaultdict(lambda: [0, 0, 0.0])
    for outcome, name, key, cost, P, t in CASES:
        u = alternatives(key, t, P)
        if u is None: continue
        r = res[outcome]; r[0] += 1
        if len(u) >= k:
            cap = u[k - 1][0]; profit = cap * (1 - CUT) - cost
            if profit < min_profit or profit < min_roi * cost:
                r[1] += 1; r[2] += (P * (1 - CUT) - cost) if outcome == 'sold' else cost
                if verbose:
                    print('  %-6s %s: bought %.0fs, %s %.0fs, allowed %.0fs | %s' % (outcome, name, cost / 100,
                          'sold' if outcome == 'sold' else 'posted', P / 100, cap / 100,
                          '; '.join('%s %.0fs' % (x[1], x[2] / 100) for x in u[:3])))
    return res


if __name__ == '__main__':
    CASES = cases()
    mp, mr = db.execute("select 2000, 1.0").fetchone()
    print('%d buys with a scan before them (EQ_K in the addon: %d, Min profit %.0fs, ROI %d %%)' % (len(CASES), EQ_K, mp / 100, mr * 100))
    for k in sorted({EQ_K, 4, 6, 8, 10, 15}):
        r = judge(k, mp, mr, verbose=('-v' in sys.argv and k == EQ_K))
        s, u = r['sold'], r['unsold']
        print('EQ_K %2d: sold ones stopped %2d/%d (their profit %4.0fs) | unsold ones caught %2d/%d (spent %4.0fs)%s' % (
            k, s[1], s[0], s[2] / 100, u[1], u[0], u[2] / 100, '  <- now' if k == EQ_K else ''))

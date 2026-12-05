"""The segments of gear: one definition for the addon (AHDeals.lua levelBand, NS.LevelBand) and every tool (5.12.2026:
before, five - 10 levels in market.py and Turnover.lua, 1-19/20-29/30-39/40-49/50-60 in the addon's suffix model,
none in the sell model and the price list's calibration).

The level bands are by the required level, where the price of gear moves (5.12.2026, the market's single items in
the API snapshots, plain gear, log value = item kind x slot x quality + level: lvl 40 = 100 -> 50: 182, 53: 254,
56: 359, 57: 518, 58: 968, 59: 1339, 60: 1851; 37-49 all 83-133): a band where the price is within 1.6 x.
Keep BANDS the same as AHDeals.lua's LEVEL_BANDS.

The ladder of a pooled number (narrowest first, each pulled towards the one above it as much as it lacks data):
kind|slot|band, kind|band, band, *
"""
BANDS = ((1, 7), (8, 13), (14, 20), (21, 27), (28, 36), (37, 49), (50, 53), (54, 56), (57, 57), (58, 59), (60, 60))


def band(req):
    """the level band of a required level ("50-53"), None without one"""
    if not req or req <= 0:
        return None
    for lo, hi in BANDS:
        if req <= hi:
            return '%d-%d' % (lo, hi)
    return '%d-%d' % BANDS[-1]


def ladder(kind, slot, req):
    """the keys of an item, the narrowest first (those it has), '*' last"""
    b = band(req)
    out = []
    if kind and slot and b:
        out.append('%s|%s|%s' % (kind, slot, b))
    if kind and b:
        out.append('%s|%s' % (kind, b))
    if b:
        out.append(b)
    out.append('*')
    return out


def item_meta(db=None):
    """{item id: (kind, slot, required level)} from the addon's database (ahdata: items)"""
    import ahdata
    db = db or ahdata.connect()
    meta = {}
    for key, kind, slot, req in db.execute('select key, kind, slot, req from items'):
        i = int(key.split(':')[0])
        if i not in meta or (req and not meta[i][2]):
            meta[i] = (kind or None, slot or None, req or None)
    return meta


def ladder_fit(obs, K=300):
    """{key: (value, n)} of obs = [(ladder, x)]: the median of x in each key, pulled towards its parent's value (the
    next key of its ladder) by K observations' worth; '*' the median of all"""
    import statistics
    by, parent = {}, {}
    for lad, x in obs:
        for i, k in enumerate(lad):
            by.setdefault(k, []).append(x)
            if i + 1 < len(lad):
                parent[k] = lad[i + 1]
    out = {}

    def solve(k):
        if k not in out:
            xs = by[k]
            m, n, p = statistics.median(xs), len(xs), parent.get(k)
            out[k] = (m if p is None else (n * m + K * solve(p)) / (n + K), n)
        return out[k][0]
    for k in by:
        solve(k)
    return out

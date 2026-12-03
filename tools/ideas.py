"""Quick tests of ideas from the two independent reviews (1.12.2026), on the archive and our log.

  python ideas.py      all tests, a short summary each

fair value of an item here = the median of its lowest price over the scans it was in (5 and more) - listed prices,
so a little high (length bias); a "deal" = a listing at 0.6 x that or less.
"""
import datetime, re, statistics, time
from collections import defaultdict, deque, Counter
import ahdata, turnover as T

DEAL = 0.6


def load(db):
    items = {k: (kd, sl, r, sfx) for k, kd, sl, r, sfx in db.execute(
        'select key, kind, slot, req, sfx from items where quality >= 2')}
    gear = {k for k, m in items.items() if m[0] in T.GEAR}
    scans = [(t, T.listings(p, gear)) for t, p in T.scan_files(db)]
    scans = [(t, L) for t, L in scans if L]
    lows = defaultdict(list)
    for t, L in scans:
        for k, l in L.items(): lows[k].append(min(p for p, _ in l))
    fair = {k: statistics.median(v) for k, v in lows.items() if len(v) >= 5}
    return items, scans, fair


def deal_life(scans, fair):
    """how long deals stay, and when new ones come"""
    stay, gone_at = Counter(), []
    new_by_hour = Counter()
    for (t0, A), (t1, B) in zip(scans, scans[1:]):
        if t1 - t0 > 3600: continue
        for k, l in B.items():
            f = fair.get(k)
            if not f: continue
            before = Counter(p for p, _ in A.get(k, []))
            for p, _ in l:
                if p <= DEAL * f:
                    if before[p] > 0: before[p] -= 1
                    else: new_by_hour[datetime.datetime.fromtimestamp(t1).hour] += 1
        for k, l in A.items():
            f = fair.get(k)
            if not f: continue
            after = Counter(p for p, _ in B.get(k, []))
            for p, b in l:
                if p <= DEAL * f and b >= 3:  # 2 h and more left: gone = bought or taken back
                    if after[p] > 0: after[p] -= 1; stay['stayed'] += 1
                    else: stay['gone'] += 1; gone_at.append((t1 - t0) / 60)
    n = stay['stayed'] + stay['gone']
    print('1. deals (<= %.1f x fair) with 2 h+ left: %d seen, gone by the next scan (~%.0f min later): %.0f %%' % (
        DEAL, n, statistics.median(gone_at) if gone_at else 0, 100 * stay['gone'] / max(1, n)))
    print('   new deals by hour of the day: ' + ', '.join('%02d:%d' % (h, c) for h, c in sorted(new_by_hour.items())))


def time_to_sale(db):
    """our posts: from post to sale (X: seen sold; S: the mail comes an hour after the sale)"""
    log = db.execute("select kind, t, name, mail, ratio from log where kind in ('P','S','X','E','C') order by t, seq").fetchall()
    open_, hrs = defaultdict(deque), []
    seen_x = set()
    for kind, t, name, mail, ratio in log:
        if kind == 'P': open_[name].append((t, ratio))
        elif open_[name]:
            if kind == 'S' and name in seen_x: seen_x.discard(name); continue
            pt, ratio = open_[name].popleft()
            if kind in ('S', 'X'):
                sold = t if kind == 'X' else (mail - 30 * 86400 - 3600 if mail else None)
                if sold: hrs.append(((sold - pt) / 3600, ratio))
                if kind == 'X': seen_x.add(name)
    h = sorted(x for x, _ in hrs if x >= -0.5)
    if not h: print('2. time to sale: no data'); return
    q = lambda f: 100 * sum(1 for x in h if x <= f) / len(h)
    print('2. our sales: %d; sold within 15 min of posting %.0f %%, 1 h %.0f %%, 4 h %.0f %%, median %.1f h' % (
        len(h), q(0.25), q(1), q(4), statistics.median(h)))


def round_prices(scans, fair):
    """human-looking prices (whole gold, 10 s, silver) against odd copper ones"""
    cls = lambda p: 'whole gold' if p >= 10000 and p % 10000 == 0 else 'whole 10 s' if p % 1000 == 0 else \
        'whole silver' if p % 100 == 0 else 'odd copper'
    c = defaultdict(lambda: [0, 0, []])
    t, L = scans[-1]
    for k, l in L.items():
        f = fair.get(k)
        if not f: continue
        for p, _ in l:
            x = c[cls(p)]; x[0] += 1; x[1] += p <= DEAL * f; x[2].append(p / f)
    print('3. listings by price shape (last scan): share that is a deal / median price against fair')
    for k in ('whole gold', 'whole 10 s', 'whole silver', 'odd copper'):
        n, d, r = c[k]
        if n: print('   %-12s %6d listings, deals %4.1f %%, median %.2f x fair' % (k, n, 100 * d / n, statistics.median(r)))


def suffix_tiers(db, scans):
    ids = defaultdict(set)
    for key, sfx in db.execute("select key, sfx from items where sfx is not null"):
        base, _, sid = key.partition('::')
        ids[(base, sfx)].add(sid)
    multi = sum(1 for v in ids.values() if len(v) > 1)
    names = defaultdict(set)
    for (base, sfx), v in ids.items(): names[sfx] |= v
    t, L = scans[-1]
    by_base = defaultdict(list)
    for k, l in L.items():
        if '::' in k: by_base[k.split(':')[0]].append(min(p for p, _ in l))
    same = pairs = 0
    for v in by_base.values():
        for i in range(len(v)):
            for j in range(i + 1, len(v)):
                pairs += 1; same += abs(v[i] - v[j]) <= 0.01 * max(v[i], v[j])
    flat = [p for v in by_base.values() for p in v]
    import random
    random.seed(1); chance = 0
    for _ in range(20000):
        a, b = random.sample(flat, 2); chance += abs(a - b) <= 0.01 * max(a, b)
    print('4. a suffix name with several IDs on one base item: %d cases; suffix names with more than one ID: %d of %d' % (
        multi, sum(1 for v in names.values() if len(v) > 1), len(names)))
    print('   different suffixes of one base item at the same price (within 1 %%): %.1f %% of %d pairs (by chance %.1f %%)' % (
        100 * same / max(1, pairs), pairs, 100 * chance / 20000))


def level40(db, items):
    import market
    acc, _ = market.measure(db, items)
    r = defaultdict(lambda: [0.0, 0])
    for k, a in acc.items():
        kind, slot, req, sfx = items[k]
        if not req or kind not in ('plate', 'mail', 'leather', 'cloth'): continue
        grp = '33-39' if 33 <= req <= 39 else '40-45' if 40 <= req <= 45 else None
        if grp: x = r[(kind, grp)]; x[0] += a[0]; x[1] += a[4]
    print('5. gone per hour of the cheapest copy, required level 33-39 -> 40-45:')
    for kind in ('plate', 'mail', 'leather', 'cloth'):
        a, b = r[(kind, '33-39')], r[(kind, '40-45')]
        if a[0] and b[0]:
            print('   %-8s %5.1f %%/h -> %5.1f %%/h (x%.2f)' % (kind, 100 * a[1] / a[0], 100 * b[1] / b[0], (b[1] / b[0]) / (a[1] / a[0])))


def deposit_basis(db):
    rows = db.execute("select a, b, c from log where kind = 'P' and a > 0 and c > 0").fetchall()
    for h in (8, 24):
        r = sorted(c / a for a, b, c in rows if b == h)
        if r: print('6. deposit / listing price, %2d h posts: 10 %% %.3f, median %.3f, 90 %% %.3f (n %d) - narrow = from the price, wide = from the vendor price' % (
            h, r[len(r) // 10], r[len(r) // 2], r[9 * len(r) // 10], len(r)))


def resellers(scans):
    """the cheapest copy gone (a sale, by the cheapest-first rule), then the item back dearer within 3 scans"""
    sold = back = 0
    for i in range(len(scans) - 1):
        (t0, A), (t1, B) = scans[i], scans[i + 1]
        if t1 - t0 > 3600: continue
        for k, la in A.items():
            pa = sorted(p for p, _ in la)
            pb = sorted(p for p, _ in B.get(k, []))
            if not pa or (pb and pb[0] <= pa[0]): continue
            if pb and len(pb) < len(pa) - 1: continue  # more than one gone: not clear
            sold += 1
            later = [p for _, L in scans[i + 2:i + 5] for p, _ in L.get(k, []) if p not in pa]
            if any(p > pa[0] * 1.1 for p in later): back += 1
    print('7. cheapest copy gone (looks bought): %d; the item back dearer (+10 %%) within 3 scans: %.0f %% (resellers or new sellers)' % (
        sold, 100 * back / max(1, sold)))


def bid_chances(db, fair):
    """auctions worth a bid (from 2.12.2026): minimum bid <= 0.55 x fair, no bid yet, 30 min to 8 h left"""
    rows = db.execute('select t, key, buyout, minbid, bid, band from bids').fetchall()
    if not rows:
        print('8. bids: no data yet (the scans keep them from 2.12.2026)'); return
    # one auction is seen in several scans: counted once (the same item, buyout and minimum bid; 1.12.2026: 3x before)
    seen = {}
    for t, key, buyout, minbid, bid, band in rows:
        f = fair.get(key)
        if f and bid == 0 and band in (2, 3) and minbid <= 0.55 * f:
            seen.setdefault((key, buyout, minbid), 0.95 * f - minbid)
    n, scans, gains = len(seen), len({r[0] for r in rows}), sorted(seen.values())
    print('8. bids worth placing: %d auctions in %d scans (%.1f a scan), %.0fg to gain if all won at the minimum bid'
          ' (median %.1fg, largest %.1fg)' % (n, scans, n / max(1, scans), sum(gains) / 10000,
                                            gains[n // 2] / 10000 if n else 0, gains[-1] / 10000 if n else 0))


def price_wars(scans):
    """staircases: the cheapest copy gone and a new one lower, 3 scans and more in a row - then where the price goes"""
    seq = defaultdict(list)  # key -> [(t, cheapest, set of prices)]
    for t, L in scans:
        for k, l in L.items(): seq[k].append((t, min(p for p, _ in l), {p for p, _ in l}))
    wars, rebounds = 0, []
    for k, v in seq.items():
        run = 0
        for i in range(1, len(v)):
            (t0, c0, s0), (t1, c1, s1) = v[i - 1], v[i]
            if t1 - t0 > 3600: run = 0; continue
            if c1 < c0 and c0 not in s1: run += 1
            else:
                if run >= 3:
                    wars += 1
                    later = [c for t, c, _ in v[i:] if t - t0 >= 2 * 3600]
                    if later: rebounds.append(later[0] / c0)
                run = 0
    up = sum(1 for r in rebounds if r >= 1.2)
    print('9. price wars (cheapest undercut 3+ scans in a row): %d; price 2 h+ after the floor known for %d: up 20 %%+ in %d, median %.2f x the floor' % (
        wars, len(rebounds), up, statistics.median(rebounds) if rebounds else 0))


def twinks(scans, items):
    """level 10-19 with agility/strength/stamina suffixes priced over 2x their category: do they go?"""
    t, L = scans[-1]
    cat = defaultdict(list)
    for k, l in L.items():
        kind, slot, req, sfx = items[k]
        if req and 10 <= req <= 19 and sfx: cat[(kind, slot)].append((min(p for p, _ in l), k))
    want = ('Agility', 'Strength', 'Stamina', 'the Monkey', 'the Tiger', 'the Bandit', 'the Beast', 'the Bear', 'the Gorilla')
    dear = {k for c in cat.values() for p, k in c if items[k][3] in want and p > 2 * statistics.median(x for x, _ in c)}
    rate = defaultdict(lambda: [0, 0])
    for (t0, A), (t1, B) in zip(scans, scans[1:]):
        if t1 - t0 > 3600: continue
        for k in A:
            req = items[k][2]
            if not (req and 10 <= req <= 19 and items[k][3]): continue
            lo = min(p for p, _ in A[k]); still = {p for p, _ in B.get(k, [])}
            x = rate['dear' if k in dear else 'other']; x[0] += 1; x[1] += lo not in still
    d, o = rate['dear'], rate['other']
    print('10. level 10-19 physical suffixes over 2x their category: %d items; cheapest copy gone by the next scan %.0f %% (others %.0f %%)' % (
        len(dear), 100 * d[1] / max(1, d[0]), 100 * o[1] / max(1, o[0])))


def main():
    db = ahdata.connect()
    items, scans, fair = load(db)
    print('%d scans, %d items with a fair value\n' % (len(scans), len(fair)))
    deal_life(scans, fair); time_to_sale(db); round_prices(scans, fair); suffix_tiers(db, scans)
    level40(db, items); deposit_basis(db); resellers(scans); bid_chances(db, fair)
    price_wars(scans); twinks(scans, items)


if __name__ == '__main__':
    main()

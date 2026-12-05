"""How fast gear goes on the whole auction house, from the archived scans (no seller names, no auction IDs).

An auction that had more than 8 hours left (time band 4) and is gone at the next scan less than 8 hours later did not
expire: it was bought, or taken back (cancelled - often to post it again). The same for band 3 (2 h) and band 2 (30 min)
with a shorter gap. Counted per price of an item: gone = auctions at that price before - after, less those back at that
price in the scan after that (the scan missed them, or they were posted again at the same price: 10-27 %, 1.12.2026).
Scans less than 10 minutes after the one before are left out: the same scan read again (the 1-minute reads of
1.12.2026, before the fix).

  python turnover.py          rates by role, kind, level, price position, and the spread of prices within a category
"""
import gzip, os, re, statistics
from collections import defaultdict
import ahdata, segments

BAND_SECONDS = {4: 8 * 3600, 3: 2 * 3600, 2: 1800}  # at least this long left
ROLES = {
    'tank': ['the Bear', 'the Champion', 'the Defender', 'the Knight', 'Defense', 'Blocking', 'the Soldier'],
    'heal': ['the Channeler', 'the Physician', 'the Prophet', 'Healing', 'the Hierophant', 'the Owl', 'the Elder'],
    'caster': ['the Sorcerer', 'the Eagle', 'Magic', 'Arcane Wrath', 'Fiery Wrath', 'Frozen Wrath', "Nature's Wrath",
               'Shadow Wrath', 'Holy Wrath', 'Intellect', 'Wizardry', 'the Invoker'],
    'physical': ['Power', 'the Monkey', 'the Tiger', 'the Bandit', 'the Beast', 'Agility', 'Strength', 'the Falcon',
                 'the Wolf', 'the Gorilla', 'the Boar'],
    'general': ['Stamina', 'Spirit', 'the Whale'],
}
ROLE_OF = {s: r for r, l in ROLES.items() for s in l}
GEAR = set(ahdata.GEAR) | {'1h', '2h', 'ranged'}
UNIT = re.compile(r'(\d+)x(\d+)~(\d)')


def role(sfx):
    if not sfx: return 'no suffix'
    if sfx.endswith('Protection'): return 'resist'
    return ROLE_OF.get(sfx, 'other')


def band10(req): return segments.band(req) or '?'  # (the level bands all share - segments.py)


def listings(path, keys=None):
    """{key: [(unit price, time band)]}"""
    out = {}
    with gzip.open(path, 'rt', encoding='utf-8') as f:
        for ln in f:
            if '\t' not in ln: continue
            key, rest = ln.rstrip('\n').split('\t', 1)
            if keys is not None and key not in keys: continue
            p = rest.split('|')
            if len(p) < 4: continue
            l = []
            for m in UNIT.finditer(p[3]):
                l += [(int(m.group(1)), int(m.group(3)))] * int(m.group(2))
            if l: out[key] = l
    return out


def scan_files(db):
    """the scans 10 minutes and more apart"""
    return [(t, os.path.join(ahdata.dest, f)) for t, f in db.execute('select t, file from scans where reread = 0 order by t')]


def gone_between(A, B, C, dt):
    """yield (key, price, auctions, gone, cheapest of A, new cheaper in B) for the prices whose auctions cannot expire in dt"""
    for key, la in A.items():
        cb, cc, ca = defaultdict(int), defaultdict(int), defaultdict(list)
        for pr, _ in B.get(key, []): cb[pr] += 1
        for pr, _ in C.get(key, []): cc[pr] += 1
        for pr, b in la: ca[pr].append(b)
        lo = min(ca)
        new_lo = min((pr for pr in cb if pr not in ca), default=None)
        for pr, bands in ca.items():
            if not all(BAND_SECONDS.get(b, 0) > dt for b in bands): continue
            n = len(bands)
            g = max(0, n - cb.get(pr, 0))
            g = max(0, g - max(0, cc.get(pr, 0) - cb.get(pr, 0)))
            yield key, pr, n, g, lo, (new_lo is not None and new_lo < pr)


def main():
    db = ahdata.connect()
    items = {k: (kd, sl, r, sfx) for k, kd, sl, r, sfx in db.execute(
        'select key, kind, slot, req, sfx from items where quality >= 2')}
    gear = {k for k, m in items.items() if m[0] in GEAR}
    by = defaultdict(lambda: defaultdict(lambda: [0, 0, 0, 0.0]))  # seen, gone, gone with a new cheaper one, hours
    window = []
    for t, path in scan_files(db):
        window = (window + [(t, listings(path, gear))])[-3:]
        if len(window) < 3: continue
        (t0, A), (t1, B), (_, C) = window
        dt = t1 - t0
        for key, pr, n, g, lo, cheaper in gone_between(A, B, C, dt):
            kind, slot, req, sfx = items[key]
            pos = 'cheapest' if pr == lo else ('<=5% over' if pr <= lo * 1.05 else '5-25% over' if pr <= lo * 1.25 else '>25% over')
            for dim, val in (('role', role(sfx)), ('kind', kind), ('level', band10(req)), ('position (same item)', pos),
                             ('role x kind', '%s %s' % (role(sfx), kind))):
                c = by[dim][val]
                c[0] += n; c[1] += g; c[2] += g if cheaper else 0; c[3] += n * dt / 3600
    print('gone per hour of an auction that could not have expired (bought or taken back); "repost" = a cheaper one of'
          ' the same item came at the same time')
    for dim in ('role', 'kind', 'level', 'position (same item)'):
        print('\n%s' % dim)
        for val, (n, g, rp, hrs) in sorted(by[dim].items(), key=lambda x: -x[1][1] / max(1, x[1][3])):
            if n >= 200:
                print('  %-22s %6d seen, %5d gone: %5.2f %%/h (without reposts %5.2f %%/h)' % (
                    val, n, g, 100 * g / hrs, 100 * (g - rp) / hrs))
    rows = sorted(((v, c) for v, c in by['role x kind'].items() if c[0] >= 2000), key=lambda x: -(x[1][1] - x[1][2]) / x[1][3])
    print('\nrole x kind, fastest and slowest (2000+ seen)')
    for v, (n, g, rp, hrs) in rows[:6] + rows[-4:]:
        print('  %-22s %5.2f %%/h' % (v, 100 * (g - rp) / hrs))
    spread = defaultdict(list)
    for key, la in window[-1][1].items():
        kind, slot, req, sfx = items[key]
        if req: spread[(role(sfx), kind, slot, band10(req))].append(min(pr for pr, _ in la))
    cv = []
    for cat, l in spread.items():
        if len(l) >= 5:
            m = statistics.median(l); r = sorted(p / m for p in l)
            cv.append((r[len(r) // 4], r[3 * len(r) // 4]))
    print('\nwithin a category (role, kind, slot, 10 levels; %d with 5+ items): the middle half of the items lies between'
          ' %.2f and %.2f x the category median' % (len(cv), statistics.median(c[0] for c in cv), statistics.median(c[1] for c in cv)))


if __name__ == '__main__':
    main()

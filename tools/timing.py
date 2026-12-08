"""Where the searches (and the purchases, the posts) spend their time (Search.lua timed(), from 5.12.2026; ahdata.py keeps each line in stimes).

A search (the Search button, Sweep): 1 send it (the game's throttle), 2 the auction house's answer (to its first rows),
3 the rows held against the price list, 4 the look-ups one at a time (waiting to send: throttle, buying, more rows; the
answer; those that never answer, 3 s each), 5 judging the answers (NS.SellPlan per auction). And between two searches of
a sweep. "/ahdeals timing" in the game says the same of the last 2 hours.

  python timing.py          per day, the last 7 days
  python timing.py -v       and the slowest searches
"""
import sys, time
from collections import defaultdict
import ahdata

FIELDS = ('t', 'suffix', 'sweep', 'rows', 'cands', 'looked', 'got', 'timeout', 'deals', 'total', 'send', 'answer',
          'cpu_rows', 'wait', 'net', 'net_to', 'cpu_judge', 'throttle', 'busy', 'more', 'failed')


def lines(db, since=0):
    out = []
    for (ln,) in db.execute('select line from stimes'):
        f = ln.split('|')
        if len(f) < len(FIELDS):
            continue
        r = dict(zip(FIELDS, f))
        for k in FIELDS:
            if k not in ('suffix', 'failed'):
                r[k] = float(r[k] or 0)
        r['cpu_rows'] /= 1000
        r['cpu_judge'] /= 1000
        if r['t'] >= since:
            out.append(r)
    return sorted(out, key=lambda r: r['t'])


def summary(rs, label):
    s = defaultdict(float)
    for r in rs:
        for k in FIELDS[3:-1]:
            s[k] += r[k]
    gaps, prev = [], None
    for r in rs:
        start = r['t'] - r['total']
        if r['sweep'] and prev and prev['sweep'] and 0 <= start - prev['t'] < 30:
            gaps.append(start - prev['t'])
        prev = r
    tot = max(s['total'], 0.1)
    rest = s['total'] - sum(s[k] for k in ('send', 'answer', 'cpu_rows', 'wait', 'net', 'net_to', 'cpu_judge'))
    pc = lambda x: 100 * x / tot
    print('%s: %d searches (%d in sweeps), %.0f s, %d deals, %d look-ups (%.1f s each)%s' % (
        label, len(rs), sum(1 for r in rs if r['sweep']), s['total'], s['deals'], s['looked'],
        (s['wait'] + s['net'] + s['net_to'] + s['cpu_judge']) / max(1, s['looked']),
        '; %.1f s between searches of a sweep' % (sum(gaps) / len(gaps)) if gaps else ''))
    print('  1 send %4.0f s %3.0f%% | 2 answer %4.0f s %3.0f%% | 3 rows %5.1f s %3.0f%%' % (
        s['send'], pc(s['send']), s['answer'], pc(s['answer']), s['cpu_rows'], pc(s['cpu_rows'])))
    print('  4 look-ups: wait %4.0f s %3.0f%% (throttle %.0f, buying %.0f, more rows %.0f) | answers %4.0f s %3.0f%% | '
          'timed out %d = %.0f s %3.0f%%' % (s['wait'], pc(s['wait']), s['throttle'], s['busy'], s['more'], s['net'],
                                             pc(s['net']), s['timeout'], s['net_to'], pc(s['net_to'])))
    print('  5 judging %5.1f s %3.0f%% | the rest %4.0f s %3.0f%%' % (s['cpu_judge'], pc(s['cpu_judge']), rest, pc(rest)))


def purchases(db, since):
    """the purchases tried (blog): how they went - by whether the throttle was free at the click, by the deal's age"""
    rs = []
    for (ln,) in db.execute('select line from blog'):
        f = ln.split('|')
        if len(f) >= 9 and f[0].isdigit() and int(f[0]) >= since:
            rs.append(dict(t=int(f[0]), key=f[1], id=f[2], price=int(f[3] or 0), out=f[4], ms=int(f[5] or 0),
                           age=int(f[6] or -1), thr=f[7] == '1', err=f[8], page=f[9] if len(f) > 9 else ''))
    # (from 8.12.2026) clicks the throttle turned away - nothing sent - and the page of the search list a deal came on
    busy = [r for r in rs if r['out'] == 'busy']
    rs = [r for r in rs if r['out'] != 'busy']
    if not rs:
        print('purchases: none logged yet (from 6.12.2026)')
        return
    ok = lambda g: sum(r['out'] in ('money', 'look-bought', 'money-late') for r in g)
    if busy:
        print('purchase clicks turned away (the throttle busy, nothing sent): %d' % len(busy))
    paged = [r for r in rs if r['page']]
    if paged:
        late = [r for r in paged if r['page'] not in ('', '1')]
        print('purchases with the page known: %d, from a later page of the search list %d (%d%%)' % (
            len(paged), len(late), round(100 * len(late) / len(paged))))
    ids = defaultdict(int)
    for r in rs:
        ids[r['id']] += 1
    print('purchases: %d tried, %d bought (%d%%); %d tries of an auction tried before' % (
        len(rs), ok(rs), round(100 * ok(rs) / len(rs)), sum(n - 1 for n in ids.values() if n > 1)))
    outs = defaultdict(int)
    for r in rs:
        outs[r['out']] += 1
    print('  how: ' + ', '.join('%s %d' % kv for kv in sorted(outs.items(), key=lambda kv: -kv[1])))
    ms = sorted(r['ms'] for r in rs if r['out'] == 'money')
    if ms:
        print('  bought - the money came after %d ms (median), %d ms (p90)' % (ms[len(ms) // 2], ms[int(0.9 * len(ms))]))
    for lab, g in (('throttle free at the click', [r for r in rs if r['thr']]), ('throttle busy', [r for r in rs if not r['thr']])):
        if g:
            print('  %s: %d tried, %d%% bought' % (lab, len(g), round(100 * ok(g) / len(g))))
    for lo, hi in ((0, 30), (30, 120), (120, 300), (300, 10 ** 9)):
        g = [r for r in rs if lo <= r['age'] < hi]
        if g:
            print('  deal %s s old: %d tried, %d%% bought' % ('%d-%d' % (lo, hi) if hi < 10 ** 9 else '%d+' % lo, len(g),
                                                           round(100 * ok(g) / len(g))))
    errs = defaultdict(int)
    for r in rs:
        if r['err']:
            errs[r['err']] += 1
    for e, n in sorted(errs.items(), key=lambda kv: -kv[1])[:5]:
        print('  error %dx: %s' % (n, e))


def posts(db, since):
    """the clicks on Post next (plog): how they went, and the time from a click to the next"""
    rs = []
    for (ln,) in db.execute('select line from plog'):
        f = ln.split('|')
        if len(f) >= 5 and f[0].isdigit() and int(f[0]) >= since:
            rs.append(dict(t=int(f[0]), key=f[1], out=f[2], ms=int(f[3] or 0), err=f[4]))
    if not rs:
        print('posts: none logged yet (from 6.12.2026)')
        return
    rs.sort(key=lambda r: r['t'])
    outs = defaultdict(int)
    for r in rs:
        outs[r['out']] += 1
    print('posts: %d clicks - %s' % (len(rs), ', '.join('%s %d' % kv for kv in sorted(outs.items(), key=lambda kv: -kv[1]))))
    ms = sorted(r['ms'] for r in rs if r['out'] == 'posted')
    if ms:
        print('  posted - the bags changed %d ms (median), %d ms (p90) after the click' % (ms[len(ms) // 2], ms[int(0.9 * len(ms))]))
    done = [r['t'] for r in rs if r['out'] == 'posted']
    gaps = sorted(b - a for a, b in zip(done, done[1:]) if b - a < 300)
    if gaps:
        print('  between two posts: %.0f s (median), %.0f s (p90); %.0f s in all, %.0f s of it in gaps over 5 s' % (
            gaps[len(gaps) // 2], gaps[int(0.9 * len(gaps))], sum(gaps), sum(g for g in gaps if g > 5)))
    errs = defaultdict(int)
    for r in rs:
        if r['err']:
            errs[r['err']] += 1
    for e, n in sorted(errs.items(), key=lambda kv: -kv[1])[:5]:
        print('  error %dx: %s' % (n, e))


def throttle(db, since):
    """the queries sent and the throttle (alog, Record.lua, from 8.12.2026): per sender how many, how many were sent
    into a busy throttle, and how long the throttle was busy after each (send -> FREE); the game's throttle events"""
    rs = []
    for (ln,) in db.execute('select line from alog'):
        f = ln.split('|')
        if len(f) >= 5 and f[0].isdigit() and f[1].isdigit() and int(f[0]) >= since:
            rs.append((int(f[0]), int(f[1]), f[2], f[3], f[4]))
    if not rs:
        print('throttle: nothing logged yet (from 8.12.2026)')
        return
    rs.sort()
    sends, events, errs = defaultdict(list), defaultdict(int), defaultdict(int)
    for i, (_, ms, what, who, ready) in enumerate(rs):
        if what == 'send':
            # busy for: to the next FREE (none within 10 s: not known)
            free = next((m for _, m, w, _, _ in rs[i + 1:i + 60] if w == 'FREE' and 0 <= m - ms < 10000), None)
            sends[who].append((ready, free - ms if free is not None else None))
        else:
            events[what] += 1
            if what == 'ERR':
                errs[who] += 1
    print('throttle: %d queries sent; events %s' % (sum(len(v) for v in sends.values()),
                                                   ', '.join('%s %d' % kv for kv in sorted(events.items()))))
    for who, g in sorted(sends.items(), key=lambda kv: -len(kv[1])):
        busy = sorted(b for _, b in g if b is not None)
        print('  %-34s %5d sent, %4d into a busy throttle, busy after it %s' % (
            who, len(g), sum(r == '0' for r, _ in g),
            '%d ms (median), %d ms (p90)' % (busy[len(busy) // 2], busy[int(0.9 * len(busy))]) if busy else '-'))
    if errs:
        print('  auction house errors by code: ' + ', '.join('%s %d' % kv for kv in sorted(errs.items())))
    # why the sweep waited (HOLD, Search.lua busy - 8.12.2026): seconds per reason, to the next HOLD line (60 s at most)
    holds = [(ms, who) for _, ms, what, who, _ in rs if what == 'HOLD']
    secs, n = defaultdict(float), defaultdict(int)
    for (ms, who), (ms2, _) in zip(holds, holds[1:]):
        if who:
            secs[who] += min(60000, max(0, ms2 - ms)) / 1000
            n[who] += 1
    if secs:
        print('  the sweep waited: ' + ', '.join('%s %.0f s (%d)' % (k, secs[k], n[k]) for k in sorted(secs, key=lambda k: -secs[k])))


def lookups(db, since):
    """the sweep's look-ups and their verdicts (LOOK lines in alog, Search.lua lookNote, from 8.12.2026): deal, none
    (turned down), empty, timeout - and same: a row turned down before and still the same, not looked up. Why the
    turned down ones were: the row's cheapest gone (the answer's cheapest dearer), its key valued lower than the row's
    (the pre-judging's value key), the next auction under the value, else the sell plan (chance, deposit, waiting)"""
    n, why = defaultdict(int), defaultdict(int)
    for (ln,) in db.execute("select line from alog where line like '%|LOOK|%'"):
        f = ln.split('|')
        if len(f) < 6 or not f[0].isdigit() or int(f[0]) < since:
            continue
        n[f[3]] += 1
        x = f[5].split(',')
        if f[3] != 'none' or len(x) < 10:
            continue
        price, v, p1, v1, nxt = float(x[1]), float(x[4]), float(x[7]), float(x[8]), float(x[9])
        if p1 > price * 1.001:
            why['the row\'s cheapest gone (answer dearer)'] += 1
        elif v1 < 0.95 * v:
            why['its key valued lower than the row (%s key)' % ('same' if len(x) > 10 and x[10] == x[3] else 'another')] += 1
        elif 0 < nxt < v1:
            why['the next auction under the value'] += 1
        else:
            why['the sell plan (chance, deposit, waiting)'] += 1
    if not n:
        print('look-ups: nothing logged yet (LOOK, from 8.12.2026)')
        return
    looked = sum(v for k, v in n.items() if k not in ('same', 'plan'))
    print('look-ups: %d sent; not sent: %d the row as turned down before, %d the sell plan at its best (once a row) - %s' % (
        looked, n['same'], n['plan'], ', '.join('%s %d' % kv for kv in sorted(n.items(), key=lambda kv: -kv[1]) if kv[0] not in ('same', 'plan'))))
    for k, c in sorted(why.items(), key=lambda kv: -kv[1]):
        print('  turned down: %-45s %d' % (k, c))


def main():
    db = ahdata.connect()
    purchases(db, time.time() - 7 * 86400)
    posts(db, time.time() - 7 * 86400)
    throttle(db, time.time() - 7 * 86400)
    lookups(db, time.time() - 7 * 86400)
    rs = lines(db, time.time() - 7 * 86400)
    if not rs:
        print('no searches timed yet (from 5.12.2026: /reload, then search)')
        return
    by = defaultdict(list)
    for r in rs:
        by[time.strftime('%Y-%m-%d', time.localtime(r['t']))].append(r)
    for day in sorted(by):
        summary(by[day], day)
    if '-v' in sys.argv:
        print('the slowest:')
        for r in sorted(rs, key=lambda r: -r['total'])[:10]:
            print('  %s %-22s %5.1f s: %d rows, %d looked up (%d timed out), %d deals%s' % (
                time.strftime('%d.%m %H:%M', time.localtime(r['t'])), r['suffix'], r['total'], r['rows'], r['looked'],
                r['timeout'], r['deals'], ' - ' + r['failed'] if r['failed'] else ''))


if __name__ == '__main__':
    main()

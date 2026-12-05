"""Where the searches spend their time (Search.lua timed(), from 5.12.2026; ahdata.py keeps each line in stimes).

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


def main():
    db = ahdata.connect()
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

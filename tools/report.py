"""The daily report: AHDealsArchive/reports/<YYYYmmdd>.md - our numbers, the state of the data, how fast the market
sells and how the rules do against our own buys. Made by archive.py at most every 2 hours (python report.py: now).
"""
import datetime, os, statistics, subprocess, sys, time
import ahdata, private

REPORTS = os.path.join(ahdata.dest, 'reports')
EVERY = 2 * 3600
DAY = 86400


def g(c): return '%.1fg' % ((c or 0) / 10000)


def ours(db, since, label):
    """our flips bought since 'since'"""
    rows = db.execute('select bought, cost, sold, net, outcome, plan_sell, plan_chance from flips where bought >= ?',
                      (since,)).fetchall()
    if not rows: return ['- %s: no buys' % label]
    now = time.time()
    sold = [r for r in rows if r[4] == 'sold']
    profit = sum(r[3] - r[1] for r in sold)
    cost_sold = sum(r[1] for r in sold)
    hrs = [(r[2] - r[0]) / 3600 for r in sold]
    old24 = [r for r in rows if now - r[0] >= DAY]
    in24 = sum(1 for r in old24 if r[2] and r[2] - r[0] <= DAY)
    open_ = [r for r in rows if r[4] == 'open']; unsold = [r for r in rows if r[4] == 'unsold']
    vend = [r for r in rows if r[4] == 'vendor']  # (14.12.2026: sold to a vendor, the Lua log's V)
    out = ['- %s: %d bought for %s · %d sold, profit %s (ROI %.0f %%) · median %.1f h to sold' % (
        label, len(rows), g(sum(r[1] for r in rows)), len(sold), g(profit), 100 * profit / max(1, cost_sold),
        statistics.median(hrs) if hrs else 0)]
    out.append('  - sold within 24 h: %s · still out: %d (%s tied up) · came back unsold: %d (%s)' % (
        '%d of %d (%.0f %%)' % (in24, len(old24), 100 * in24 / len(old24)) if old24 else '-', len(open_),
        g(sum(r[1] for r in open_)), len(unsold), g(sum(r[1] for r in unsold))))
    if vend:
        out.append('  - sold to a vendor: %d, cost %s, the vendor paid %s' % (
            len(vend), g(sum(r[1] for r in vend)), g(sum(r[3] or 0 for r in vend))))
    planned = [r for r in sold if r[5]]
    if planned:
        ratio = statistics.median(r[3] / 0.95 / r[5] for r in planned)
        out.append('  - deals with a plan: %d sold, paid / planned sell price: median %.2f' % (len(planned), ratio))
    return out


def deposits(db, since):
    paid = db.execute("select sum(c) from log where kind = 'P' and t >= ?", (since,)).fetchone()[0] or 0
    back = db.execute("select sum(b) from log where kind = 'S' and t >= ?", (since,)).fetchone()[0] or 0
    return paid, back


def data_state(db, since):
    sc = dict(db.execute('select reread, count(*) from scans where t >= ? group by reread', (since,)).fetchall())
    kinds = db.execute('select kind, count(*), sum(key is not null), sum(auction is not null), sum(plan is not null) '
                       'from log where t >= ? group by kind', (since,)).fetchall()
    gear = db.execute("select count(*), count(stats) from items where quality >= 2 and kind in (%s)" %
                      ','.join("'%s'" % k for k in ahdata.GEAR)).fetchone()
    own = db.execute('select count(*), count(distinct t) from own where t >= ?', (since,)).fetchone()
    out = ['- scans: %d (%d read twice, left out) · our own auctions in them: %d in %d scans' % (
        sc.get(0, 0) + sc.get(1, 0), sc.get(1, 0), own[0], own[1]),
        '- gear with stats: %d of %d' % (gear[1], gear[0])]
    for k, n, key, auc, plan in kinds:
        extra = []
        if k in ('S', 'X', 'P'): extra.append('%d with key' % key)
        if k in ('P', 'X'): extra.append('%d with auctionID' % auc)
        if k == 'B': extra.append('%d with plan' % plan)
        out.append('- log %s: %d (%s)' % (k, n, ', '.join(extra) or '-'))
    return out


def run(script, timeout=1800):
    """a tool's output; a tool that fails or takes too long is said so and the rest still run (5.12.2026: pricing.py
    over the old 10 minutes stopped the whole report, and with it Prices.lua, for a day)"""
    try:
        # (no console window: from the watcher - pythonw - a window of its own would take the focus from the game)
        r = subprocess.run([sys.executable, script], cwd=ahdata.here, capture_output=True, text=True, timeout=timeout,
                           creationflags=getattr(subprocess, 'CREATE_NO_WINDOW', 0))
    except subprocess.TimeoutExpired:
        return '%s: stopped after %d minutes' % (os.path.basename(script), timeout // 60)
    return (r.stdout or r.stderr or '').strip()


def make(day=None):
    db = ahdata.connect()
    day = day or datetime.date.today()
    since = time.mktime(day.timetuple())
    week = since - 6 * DAY
    paid, back = deposits(db, since)
    lines = ['# AHDeals %s' % day.isoformat(), '', 'made %s' % time.strftime('%H:%M'), '', '## Our numbers', '']
    lines += ours(db, since, 'today') + ours(db, week, 'last 7 days')
    lines += ['- deposits today: %s paid, %s back with sales' % (g(paid), g(back)), '', '## Data', '']
    lines += data_state(db, since)
    db.close()
    lines += ['', "## The market's pace for AHDeals (tools/market.py - Market.lua, used after /reload)", '', '```',
              run('market.py'), '```']
    extra = private.script('pricing.py')  # (the owner's private tools, if there: Prices.lua)
    if extra:
        lines += ['', "## The market's sales for the price list (private pricing.py - Prices.lua, used after /reload)", '',
                  '```', run(extra, 3600), '```']  # (7.12.2026: with sell model 2 it takes ~30 minutes)
    extra = private.script('flipsim.py')  # (the owner's: our flips as a truth table, the simulator, the health check)
    if extra:
        lines += ['', '## Our flips: health, what the numbers are today, the rules simulated (private flipsim.py - Learned.lua, '
                  'used after /reload)', '', '```', run(extra, 1800), '```']
    extra = private.script('release.py')  # (the owner's: the shared price list on GitHub, from the price list above)
    if extra:
        lines += ['', '## The shared price list (private release.py - the GitHub release)', '', '```', run(extra), '```']
    lines += ['', '## How fast the market sells (tools/turnover.py)', '', '```', run('turnover.py'), '```',
              '', '## The alternatives rule against our buys (tools/backtest.py)', '', '```', run('backtest.py'), '```',
              '', '## Ideas under test (tools/ideas.py)', '', '```', run('ideas.py'), '```',
              '', '## The price trial (tools/selltest.py)', '', '```', run('selltest.py'), '```',
              '', '## Where the searches spend their time (tools/timing.py)', '', '```', run('timing.py'), '```', '']
    os.makedirs(REPORTS, exist_ok=True)
    path = os.path.join(REPORTS, day.strftime('%Y%m%d') + '.md')
    with open(path + '.part', 'w', encoding='utf-8') as f:
        f.write('\n'.join(lines))
    os.replace(path + '.part', path)
    return path


def maybe():
    """from archive.py: the report of today, when it is missing or 2 hours old"""
    path = os.path.join(REPORTS, datetime.date.today().strftime('%Y%m%d') + '.md')
    if not os.path.exists(path) or time.time() - os.path.getmtime(path) >= EVERY:
        return make()


if __name__ == '__main__':
    print(make())

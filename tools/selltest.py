"""The sell test (AHDeals.lua NS.SellPlan, from 5.12.2026): does a higher first price bring more?

A first post (none of ours ran out since its last sale) with the cheapest other 1.1 x its worth and more is in the test:
arm A at the plain price (the worth, or lower for a faster sale), arm B at PRM.SELL_TEST_X x the worth (still under the
cheapest) - by key and day, half each. The log keeps the arm (P's ctx, its 8th field).

Each unit is followed from its first post through the posts after it ran out (the next post of the same name) to its
sale. What it brought, per unit and of its worth at the first post: 95 % of the sale - the deposits of the posts that ran
out - SELL_TEMPO (0.1) x the sale per day until it sold (as NS.BestPost weighs it).

  python selltest.py
"""
import random, statistics
from collections import defaultdict, deque
import ahdata

TEMPO, MIN_UNITS, MAX_POSTS = 0.1, 40, 6


def load(db):
    """the posts in time order per realm and name, each with its outcome: [post], {(realm, name): [post]}"""
    posts, by, open_ = [], defaultdict(list), defaultdict(deque)
    rows = db.execute("select realm, kind, t, coalesce(ev, t), name, qty, a, c, ctx from log "
                      "where kind in ('P', 'S', 'E') order by coalesce(ev, t), t, seq")
    for realm, kind, t, ev, name, qty, a, c, ctx in rows:
        k = (realm, name)
        if kind == 'P':
            f = (ctx or '').split('|')
            p = dict(t=t, price=a or 0, dep=c or 0, qty=qty or 1, v=float(f[2]) if len(f) > 2 and f[2] else None,
                     arm=f[7] if len(f) > 7 and f[7] in ('A', 'B') else None, out=None, at=None, paid=None)
            posts.append(p); by[k].append(p); open_[k].append(p)
        elif open_[k]:
            p = open_[k].popleft()
            p['out'], p['at'] = kind, max(t if kind == 'E' else ev, p['t'])
            if kind == 'S':
                p['paid'] = (a or 0) / max(1, qty or 1)
    return posts, by


def unit(p0, chain):
    """the unit of an arm's post: its sale, the posts, the deposits lost, the days (None: not done yet)"""
    lost, p, n = 0, p0, 1
    while True:
        if p['out'] == 'S':
            return dict(paid=p['paid'], posts=n, lost=lost, days=(p['at'] - p0['t']) / 86400)
        if p['out'] != 'E' or n >= MAX_POSTS:
            return None
        lost += p['dep']
        nxt = [q for q in chain if q['t'] >= p['at'] and q is not p and not q.get('taken')]
        if not nxt:
            return None
        p = nxt[0]; p['taken'] = True; n += 1


def main():
    db = ahdata.connect()
    posts, by = load(db)
    chains = {id(p): ch for ch in by.values() for p in ch}
    arms = {'A': [], 'B': []}
    per_post = {'A': [], 'B': []}
    for p in posts:
        if p['arm'] and p['qty'] == 1 and p['v']:
            per_post[p['arm']].append(p)
    for arm in ('A', 'B'):
        for p in per_post[arm]:
            u = unit(p, chains[id(p)])
            if u:
                u['e'] = (0.95 * u['paid'] - u['lost'] - TEMPO * u['paid'] * u['days']) / p['v']
                u['r'] = u['paid'] / p['v']
                u['first'] = p['price'] / p['v']
                arms[arm].append(u)
    print('The sell test: first posts with the cheapest other 1.1 x the worth and more; A as before, B higher')
    for arm in ('A', 'B'):
        ps, us = per_post[arm], arms[arm]
        if not ps:
            print('  %s: no posts yet' % arm); continue
        done = [p for p in ps if p['out']]
        sold = sum(p['out'] == 'S' for p in done)
        line = '  %s: %d first posts (%d out still), at %.2f x the worth, %d%% of those done sold' % (
            arm, len(ps), len(ps) - len(done), statistics.median(p['price'] / p['v'] for p in ps),
            round(100 * sold / max(1, len(done))))
        if us:
            line += ('; %d units sold in the end: for %.2f x the worth, %.1f posts, %.0f h - brought %.2f x the worth'
                     % (len(us), statistics.mean(u['r'] for u in us), statistics.mean(u['posts'] for u in us),
                        24 * statistics.median(u['days'] for u in us), statistics.mean(u['e'] for u in us)))
        print(line)
    a, b = [u['e'] for u in arms['A']], [u['e'] for u in arms['B']]
    if len(a) < MIN_UNITS or len(b) < MIN_UNITS:
        print('  verdict: not yet - %d and %d units sold, %d each wanted' % (len(a), len(b), MIN_UNITS))
        return
    rnd, diffs = random.Random(1), []
    for _ in range(2000):
        diffs.append(statistics.mean(rnd.choices(b, k=len(b))) - statistics.mean(rnd.choices(a, k=len(a))))
    diffs.sort()
    lo, hi, d = diffs[100], diffs[1900], statistics.mean(b) - statistics.mean(a)
    # (units still out are left out: B's run longer - its share of them says how much that hides)
    verdict = 'B brings more' if lo > 0 else 'A brings more' if hi < 0 else 'no clear difference yet'
    print('  verdict: %s - B - A %+.3f x the worth a unit (90 %%: %+.3f to %+.3f)' % (verdict, d, lo, hi))


if __name__ == '__main__':
    main()

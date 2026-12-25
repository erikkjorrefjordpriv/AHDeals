"""AHDeals' history as one SQLite database, for analysis outside the game: AHDealsArchive/ahdeals.sqlite

Filled by archive.py each time the game writes its saved variables (and by hand: python ahdata.py). Tables:

  scans     t (unix time of the scan), realm, file (the scan file under AHDealsArchive/scans, every auction), reread = 1:
            less than 10 minutes after the scan before - the same scan read again (1.12.2026, before the fix):
            no prices from it
  bids      auctions worth a bid in a scan (from 2.12.2026: bid only, minimum bid under 0.6 x buyout, or bid on):
            buyout (0 = none), minbid, bid (0 = none yet), band, mine (1 = we are the highest bidder); per unit
  own       our own auctions in a scan (t, key, price each, time band) - from 1.12.2026 the addon keeps them in the
            scan file (7th field) instead of leaving them out; they tell whether the scans miss auctions
  items     key ("itemID:" or "itemID::suffixID"), name, sfx ("the Bandit"), kind, slot, req (required level),
            quality, stats ("agi=9.00,str=9.00", Demand.lua D.Points - "-": none), link, vendor (what a vendor pays,
            copper - db.vendor by item ID, from 3.12.2026; null: not seen)
  prices    an item's auctions (id, see ids) from scan t on, until its next row - a row only when they changed (2/3 of
            them stay the same from scan to scan): n (units, 0 = none left), lo, p25, med, hi (copper per unit); the
            view price has the key in place of the id; prices_at(t) gives every item as it was at scan t
  log       our own: kind (P posted, S sold, E expired, C cancelled, B bought), t, key, name, qty, a, b, c, mail (when the
            mail runs out: the time it was read + its days left), chance, ratio, plan (B: what the deal promised, see
            below); seq tells apart entries that are otherwise the same; auction = the auctionID (P once made, X).
            t is when it was logged - for S/E/B/C when the mail was read, 1-10 h after; ev = when it happened: mail -
            30 days for those (S the sale: its mail comes an hour later, X sees it 0-59 min after; E run out, B bought,
            C taken back), else t (generated from mail and t, 3.12.2026). X = sold, seen in our own auctions an
            hour before its mail (S), one per auction (the earliest; a unique index): a = price each. P from
            3.12.2026: left = the seconds it had left when first seen among our own auctions (its real duration),
            ctx = "cheapest|usual|value|how|confidence|deposit 2h/8h/24h|chance|arm|
            why|others|under the worth|unsold in a row" (the last four from 25.12.2026) at the post (chance: the sell
            model's, from 3.12.2026; arm: the price trial's, case:price x the worth (near:1.2), from 5.12.2026 - tools/selltest.py)
  deals    what the rules made of each scan: t (scan), key, why (kept, alts, subs, stale, vendor, lowered-...; "?" at
            the end: the item's stats were not known), name, kindslot, req, buy (each), sell, allowed (the price the
            alternatives allow), n (alternatives), alts ("name=price;..."), from the game's db.leftDiag
  searches  every item search the game answered (Record.lua, from 3.12.2026: ours and the default AH window's), one
            row per auction per answer: t, realm, kind (I item, C commodity), item, key (variant key, "" when the game
            had no link yet), auction (the auctionID), price (buyout per unit), bid, minbid (whole auction; items only),
            qty, left (I: time band 0 short .. 3 very long; C: seconds), flags (m ours, a our account's), owners
            ("a/b", "+n" = that many more the game did not name)
  (Wanted.lua in the addon: the gear without stats here - the game fills them in after the next login)
  vals      the addon's price list (db.values / db.valueInfo) at each write of the saved variables, from 3.12.2026:
            key, t (the file's time), value (copper), info (valueOf's "how|index|..."; "?" first: to be worked out
            again) - a row only when they changed, value null: no longer in the list; values_at(t) gives the list as
            it was at t (the history the sell model is fit against)
  flips     made again each time from log: one row per unit bought - key, name, bought (time), cost, the plan's sell /
            path / chance / alternatives, then sold (time) and paid / net (after the cut), expired (times), outcome
            (sold, unsold = came back and not sold, open)
  stimes    the timing of each search (AHDeals db.searchTimes, Search.lua timed(), from 5.12.2026): one line each, as the
            addon wrote it - tools/timing.py
  blog      each purchase tried and how it went (AHDeals db.buyLog, NS.BuyLog, from 6.12.2026) - tools/timing.py
  plog      each click on Post next and how it went (AHDeals db.postLog, Sell.lua postLog, from 6.12.2026) -
            tools/timing.py
  alog      every query sent to the auction house and the throttle's events (AHDeals db.ahLog, Record.lua, from
            8.12.2026): "time|ms|what|who|ready" - what holds the throttle when a click finds it busy
  elog      what each unit bought was expected to bring, the moment it was known bought (AHDeals db.expLog, NS.ExpLog, from
            14.12.2026): "time|key|auctionID|unit price|units|value|value capped|usual cheapest|sell price|hours|
            chance a post|each brings|min profit|min ROI|sure|auctions of the key|left after ours|held/failed|k7|vendor|
            price from|where (B Buy list, F Sell page)"
  dlog      what the Sell page decided for a row, each time it changed (AHDeals db.sellLog, Sell.lua logDecision, from
            25.12.2026): "time|key|status|why|price|cheapest|worth|vendor|others|under the worth|unsold in a row|
            chance over them" (status hold: held back or to a vendor; why: over / cheapest / step / lift / nv-... / gaveup)
  slog      the shadow log of the buy rule (AHDeals db.shadowLog, Rule.lua, from 10.12.2026): what a rule that follows
            how the key sells would have said of each row and look-up, next to what today's rule said -
            "time|R or A|auctionID|key|price|value|sure|time left|k7|held/failed|cheaper/all|factor %|today|shadow"

plan (log.plan / flips): "when|scan|sell|path|units|cost|chance|alternatives|price they allow" (AHDeals db.plan)

Use:   python ahdata.py              update from the saved variables and the scan files
       python ahdata.py flips        a summary of the flips
       import ahdata; db = ahdata.connect(); ahdata.auctions(t) -> {key: [unit prices]} of one scan (from its file)
       ahdata.prices_at(t), ahdata.values_at(t): the market, the price list as they were at t
"""
import glob, gzip, os, re, sqlite3, statistics, sys, time
from collections import defaultdict, deque

here = os.path.dirname(os.path.abspath(__file__))
game = os.path.abspath(os.path.join(here, '..', '..', '..', '..'))
dest = os.path.join(game, 'AHDealsArchive')
DB = os.path.join(dest, 'ahdeals.sqlite')
DAY = 86400

SCHEMA = '''
create table if not exists scans (t integer primary key, realm text, file text, reread integer default 0);
create table if not exists own (t integer, key text, price integer, band integer);
create table if not exists bids (t integer, key text, buyout integer, minbid integer, bid integer, band integer,
  mine integer);
create table if not exists items (key text primary key, name text, sfx text, kind text, slot text, req integer,
  quality integer, stats text, link text);
create table if not exists ids (id integer primary key, key text unique);
create table if not exists prices (id integer, t integer, n integer, lo integer, p25 integer, med integer, hi integer,
  primary key (id, t)) without rowid;
create view if not exists price as select ids.key, prices.t, n, lo, p25, med, hi from prices join ids using (id);
create table if not exists log (realm text, kind text, t integer, key text, name text, qty integer, a integer,
  b integer, c integer, mail integer, chance real, ratio real, plan text, seq integer, auction integer,
  primary key (realm, kind, t, name, a, qty, seq));
create index if not exists log_key on log (key);
create table if not exists deals (t integer, key text, why text, name text, kindslot text, req integer, buy integer,
  sell integer, allowed integer, n integer, alts text, primary key (t, key));
create table if not exists searches (t integer, realm text, kind text, item integer, key text, auction integer,
  price integer, bid integer, minbid integer, qty integer, left integer, flags text, owners text,
  primary key (t, auction)) without rowid;
create index if not exists searches_item on searches (item, t);
create table if not exists flips (key text, name text, bought integer, cost real, plan_sell integer, plan_path text,
  plan_chance real, plan_alts integer, plan_allowed integer, sold integer, paid real, net real, expired integer,
  outcome text);
create table if not exists vals (key text, t integer, value integer, info text, primary key (key, t)) without rowid;
create table if not exists stimes (line text primary key) without rowid;
create table if not exists blog (line text primary key) without rowid;
create table if not exists plog (line text primary key) without rowid;
create table if not exists alog (line text primary key) without rowid;
create table if not exists slog (line text primary key) without rowid;
create table if not exists elog (line text primary key) without rowid;
create table if not exists dlog (line text primary key) without rowid;
'''
MAIL_DAYS = 30  # an auction house mail runs out 30 days after the event (a sale's mail comes an hour later, the same 30)


def connect():
    os.makedirs(dest, exist_ok=True)
    db = sqlite3.connect(DB, timeout=60)  # the archive may be writing
    db.executescript(SCHEMA)
    cols = [r[1] for r in db.execute('pragma table_info(log)')]
    if 'auction' not in cols:
        db.execute('alter table log add column auction integer')
    # P (3.12.2026): left = seconds it had left when first seen among our own auctions (the real duration);
    # ctx = what the price was set against: "cheapest|usual|value|how|confidence|deposit 2h/8h/24h" (copper, empty = not known)
    if 'left' not in cols:
        db.execute('alter table log add column left integer')
    if 'ctx' not in cols:
        db.execute('alter table log add column ctx text')
    # ev (3.12.2026): when it happened - t is when the mail was read (1-10 h later); a generated column, so that
    # inserts without it (an archive started before) still fit
    if 'ev' not in [r[1] for r in db.execute('pragma table_xinfo(log)')]:
        db.execute("alter table log add column ev integer generated always as (case when kind in ('S', 'E', 'B', 'C') "
                   "and mail > 0 then mail - %d else t end) virtual" % (MAIL_DAYS * DAY))
    # X (3.12.2026): one per auction - it was logged again each time the sale was seen (138 rows): the earliest stays
    if not db.execute("select 1 from sqlite_master where name = 'log_x'").fetchone():
        with db:
            db.execute("delete from log where kind = 'X' and auction is not null and exists (select 1 from log o where "
                       "o.kind = 'X' and o.realm is log.realm and o.auction = log.auction and "
                       "(o.t < log.t or (o.t = log.t and o.rowid < log.rowid)))")
            db.execute("create unique index log_x on log (realm, auction) where kind = 'X'")
    if 'vendor' not in [r[1] for r in db.execute('pragma table_info(items)')]:
        db.execute('alter table items add column vendor integer')  # 3.12.2026: what a vendor pays (db.vendor)
    return db


# --- the saved variables: a walk over the Lua tables, line by line -----------------------------------------------------
KEYED = re.compile(r'^\["((?:[^"\\]|\\.)*)"\] = (.*)$')
INDEXED = re.compile(r'^\[(\d+)\] = (.*)$')
TRAIL = re.compile(r',?\s*(--\s*\[\d+\])?$')


def value(v):
    v = TRAIL.sub('', v.strip())
    if v.startswith('"') and v.endswith('"'):
        return re.sub(r'\\(.)', lambda m: {'n': '\n', 't': '\t'}.get(m.group(1), m.group(1)), v[1:-1])
    if v in ('true', 'false'):
        return v == 'true'
    if v == 'nil':
        return None
    try:
        return float(v) if '.' in v or 'e' in v else int(v)
    except ValueError:
        return v


def walk(path, wanted):
    """(path of keys, key, value) for each value under the tables whose path starts with one of wanted"""
    stack = []
    opener = gzip.open if path.endswith('.gz') else open
    with opener(path, 'rt', encoding='utf-8', errors='replace') as f:
        for raw in f:
            t = raw.strip()
            if not t:
                continue
            if t.startswith('AHDealsDB = {'):
                stack = [['', 0]]
                continue
            if t.startswith('}'):
                if stack:
                    stack.pop()
                continue
            if not stack:
                continue
            m = KEYED.match(t) or INDEXED.match(t)
            if m:
                key, val = m.group(1), m.group(2)
                if INDEXED.match(t):
                    key = int(key)
            else:
                stack[-1][1] += 1
                key, val = stack[-1][1], t
            if TRAIL.sub('', val) == '{':
                stack.append([key, 0])
                continue
            keys = tuple(k for k, _ in stack[1:])
            if any(keys[:len(w)] == w for w in wanted):
                yield keys, key, value(val)


def read_sv(path):
    log, stats, deals, scan_t, searches = defaultdict(dict), {}, defaultdict(list), {}, []
    values, info, vendor = {}, {}, {}
    times, blog, plog, alog, slog, elog, dlog = [], [], [], [], [], [], []
    for keys, key, v in walk(path, [('log',), ('stats',), ('snapshot',), ('pending',), ('searches',), ('values',),
                                    ('valueInfo',), ('vendor',), ('searchTimes',), ('buyLog',),
                                    ('postLog',), ('ahLog',), ('shadowLog',), ('expLog',), ('sellLog',)]):
        if keys == ('searchTimes',) and isinstance(v, str):
            times.append(v)
        elif keys == ('ahLog',) and isinstance(v, str):
            alog.extend(x for x in v.split('~') if x)  # (Pack.lua joins the lines by ~ at logout, 8.12.2026)
        elif keys == ('shadowLog',) and isinstance(v, str):
            slog.extend(x for x in v.split('~') if x)
        elif keys == ('expLog',) and isinstance(v, str):
            elog.extend(x for x in v.split('~') if x)
        elif keys == ('sellLog',) and isinstance(v, str):
            dlog.extend(x for x in v.split('~') if x)
        elif keys == ('buyLog',) and isinstance(v, str):
            blog.append(v)
        elif keys == ('postLog',) and isinstance(v, str):
            plog.append(v)
        elif keys[0] == 'searches' and len(keys) == 2 and isinstance(v, str):
            searches.append((keys[1], v))
        elif keys[0] == 'values' and len(keys) == 2:
            if isinstance(v, (int, float)) and not isinstance(v, bool) and v > 0:  # false: not known
                values[key] = int(v)
        elif keys[0] == 'valueInfo' and len(keys) == 2:
            info[key] = v if isinstance(v, str) else None
        elif keys == ('vendor',):
            m = re.match(r'^(\d+)', str(key))
            if m and isinstance(v, (int, float)) and not isinstance(v, bool) and v > 0:
                vendor[int(m.group(1))] = int(v)
        elif keys[0] == 'log' and len(keys) == 3:
            log[(keys[1], keys[2])][key] = v
        elif keys == ('stats',):
            stats[key] = v
        elif keys == ('snapshot',) and key == 't':
            scan_t[('snapshot',)] = v
        elif keys[0] == 'pending' and len(keys) == 2 and key == 't':
            scan_t[keys] = v
        elif keys[-1:] == ('deals',):
            deals[keys[:-1]].append(v)
    by_t = {scan_t[k]: lines for k, lines in deals.items() if k in scan_t}
    vals = {k: (v, info.get(k)) for k, v in values.items()}
    return log, stats, by_t, searches, vals, vendor, times, blog, plog, alog, slog, elog, dlog


def search_rows(realm, line):
    """the rows of one line of AHDealsDB.searches (Record.lua)"""
    p = line.split('|', 4)
    if len(p) < 5 or not p[0].isdigit():
        return []
    t, kind, item = int(p[0]), p[1], int(p[2]) if p[2].isdigit() else None
    num = lambda x: int(x) if x.lstrip('-').isdigit() else None
    out = []
    for r in p[4].split(';'):
        f = r.split(',')
        if len(f) < 9 or not f[0].isdigit():
            continue
        qty = num(f[5]) or 1
        price = num(f[2])
        if kind == 'I' and price is not None:
            price //= qty
        out.append((t, realm, kind, item, f[1], int(f[0]), price, num(f[3]), num(f[4]), qty, num(f[6]), f[7], f[8]))
    return out


# --- the scan files ----------------------------------------------------------------------------------------------------
UNIT = re.compile(r'(\d+)x(\d+)')


AUCTION = re.compile(r'(\d+(?:\.\d+)?)x(\d+)(?:~(\d))?(?:@(\d+))?')


def scan_auctions(path, own=False):
    """every auction of a scan file: t, {key: [(price per unit, count, time left band or 0, seller or None)]} (the field
    of prices only, not the bids; own: our own auctions too, the 7th field, seller None - from 1.12.2026 they are only
    there, 3.12.2026)"""
    out, t, sellers = {}, None, []
    with gzip.open(path, 'rt', encoding='utf-8') as f:
        for ln in f:
            if ln.startswith('#sellers'):
                sellers = ln.rstrip('\n').split('\t', 1)[1].split(',')
                continue
            if ln.startswith('#'):
                m = re.search(r't=(\d+)', ln)
                t = int(m.group(1)) if m else t
                continue
            if '\t' not in ln:
                continue
            key, rest = ln.rstrip('\n').split('\t', 1)
            p = rest.split('|')
            fields = [p[3]] if len(p) > 3 and p[3] else []
            if own and len(p) > 6 and p[6]:
                fields.append(p[6])
            if not fields:
                continue
            l = []
            for m in (m for fl in fields for m in AUCTION.finditer(fl)):
                k = int(m.group(4)) if m.group(4) else 0
                l.append((float(m.group(1)), int(m.group(2)), int(m.group(3) or 0),
                          sellers[k - 1] if 0 < k <= len(sellers) else None))
            out[key] = l
    return t, out


def read_scan(path):
    """{key: (name, kind, slot, req, quality, link, [unit prices])}, t, realm"""
    out, t, realm = {}, None, None
    with gzip.open(path, 'rt', encoding='utf-8') as f:
        for ln in f:
            if ln.startswith('#sellers'):
                continue
            if ln.startswith('#'):
                m = re.search(r't=(\d+)', ln); t = int(m.group(1)) if m else None
                m = re.search(r'realm=(\S+)', ln); realm = m.group(1) if m else None
                continue
            if '\t' not in ln:
                continue
            key, rest = ln.rstrip('\n').split('\t', 1)
            p = rest.split('|')
            if len(p) == 3:  # the first scans (28.11.2026): name|sellers|prices
                p = [p[0], p[1], '', p[2]]
            if len(p) < 4:
                continue
            ks = p[2].split('/')
            units = []
            for m in UNIT.finditer(p[3]):
                units += [int(m.group(1))] * int(m.group(2))
            q = int(p[4]) if len(p) > 4 and p[4].isdigit() else None
            req = int(ks[2]) if len(ks) > 2 and ks[2].isdigit() else None
            own = [(int(m.group(1)), int(m.group(2) or 0)) for m in re.finditer(r'(\d+)x\d+~?(\d?)', p[6])] if len(p) > 6 else []
            bids = []
            for b in (p[7].split(',') if len(p) > 7 and p[7] else []):
                f = b.split(':')
                if len(f) >= 4:
                    bids.append((int(f[0]), int(f[1]), int(f[2]), int(f[3].rstrip('*') or 0), 1 if f[3].endswith('*') else 0))
            out[key] = (p[0], ks[0] or None, ks[1] if len(ks) > 1 else None, req, q, p[5] if len(p) > 5 else None, sorted(units), own, bids)
    return out, t, realm


def prices_at(t, db=None):
    """{key: (n, lo, p25, med, hi)} of every item listed at scan t"""
    db = db or connect()
    return {k: tuple(r) for k, *r in db.execute(
        'select key, n, lo, p25, med, hi from (select *, row_number() over (partition by id order by t desc) rn '
        'from prices where t <= ?) join ids using (id) where rn = 1 and n > 0', (t,))}


def auctions(t):
    """{key: [unit prices]} of the scan made at t"""
    db = connect()
    row = db.execute('select file from scans where t = ?', (t,)).fetchone()
    if not row:
        return {}
    return {k: v[6] for k, v in read_scan(os.path.join(dest, row[0]))[0].items()}


def suffix_of(key, name):
    if '::' not in key or key.endswith('::'):
        return None
    m = re.search(r' of (the )?([^,]+)$', name or '')
    return ('the ' if m.group(1) else '') + m.group(2) if m else None


def add_scans(db):
    known = {r[0] for r in db.execute('select file from scans')}
    new = 0
    for path in sorted(glob.glob(os.path.join(dest, 'scans', '*', '*.txt.gz'))):
        rel = os.path.relpath(path, dest)
        if rel in known:
            continue
        items, t, realm = read_scan(path)
        if not t:
            continue
        before = db.execute('select max(t) from scans where t < ? and reread = 0', (t,)).fetchone()[0]
        if before and t - before < 600:
            db.execute('insert or replace into scans values (?,?,?,1)', (t, realm, rel))
            new += 1
            continue
        rows = []
        ids = dict(db.execute('select key, id from ids'))
        last = {r[0]: tuple(r[1:]) for r in db.execute(
            'select id, n, lo, p25, med, hi from (select *, row_number() over (partition by id order by t desc) rn '
            'from prices where t < ?) where rn = 1', (t,))}
        here_now = set()
        for key, (name, kind, slot, req, q, link, u, own, bids) in items.items():
            db.executemany('insert into own values (?,?,?,?)', [(t, key, pr, b) for pr, b in own])
            db.executemany('insert into bids values (?,?,?,?,?,?,?)', [(t, key) + b for b in bids])
            if key not in ids:
                ids[key] = db.execute('insert into ids (key) values (?)', (key,)).lastrowid
            db.execute('insert into items (key, name, sfx, kind, slot, req, quality, link) values (?,?,?,?,?,?,?,?) '
                       'on conflict(key) do update set name = excluded.name, kind = coalesce(excluded.kind, kind), '
                       'slot = coalesce(excluded.slot, slot), req = coalesce(excluded.req, req), '
                       'quality = coalesce(excluded.quality, quality), link = coalesce(excluded.link, link)',
                       (key, name, suffix_of(key, name), kind, slot, req, q, link))
            if u:
                n = len(u)
                row = (n, u[0], u[n // 4], u[n // 2], u[-1])
                here_now.add(ids[key])
                if last.get(ids[key]) != row:
                    rows.append((ids[key], t) + row)
        for i, row in last.items():
            if row[0] and i not in here_now:
                rows.append((i, t, 0, None, None, None, None))
        db.executemany('insert or replace into prices values (?,?,?,?,?,?,?)', rows)
        db.execute('insert or replace into scans values (?,?,?,0)', (t, realm, rel))
        new += 1
    return new


def add_vals(db, t, vals):
    """the price list as written at t, into vals: a row per key whose value or info changed, (key, t, null, null) for
    a key it no longer has; a write no newer than the newest kept is left out. Returns the rows added"""
    newest = db.execute('select max(t) from vals').fetchone()[0]
    if not vals or (newest is not None and t <= newest):
        return 0
    last = {k: (v, i) for k, v, i in db.execute(
        'select key, value, info from (select *, row_number() over (partition by key order by t desc) rn from vals) '
        'where rn = 1')}
    rows = [(k, t, v, i) for k, (v, i) in vals.items() if last.get(k) != (v, i)]
    rows += [(k, t, None, None) for k, (v, _) in last.items() if v is not None and k not in vals]
    db.executemany('insert or replace into vals values (?,?,?,?)', rows)
    return len(rows)


def values_at(t, db=None):
    """{key: (value, info)}: the addon's price list (db.values / db.valueInfo) as last written at or before t"""
    db = db or connect()
    return {k: (v, i) for k, v, i in db.execute(
        'select key, value, info from (select *, row_number() over (partition by key order by t desc) rn '
        'from vals where t <= ?) where rn = 1 and value is not null', (t,))}


def add_sv(db, path):
    log, stats, deals, searches, vals, vendor, times, blog, plog, alog, slog, elog, dlog = read_sv(path)
    db.executemany('insert or ignore into stimes values (?)', [(x,) for x in times])
    db.executemany('insert or ignore into blog values (?)', [(x,) for x in blog])
    db.executemany('insert or ignore into plog values (?)', [(x,) for x in plog])
    db.executemany('insert or ignore into alog values (?)', [(x,) for x in alog])
    db.executemany('insert or ignore into slog values (?)', [(x,) for x in slog])
    db.executemany('insert or ignore into elog values (?)', [(x,) for x in elog])
    db.executemany('insert or ignore into dlog values (?)', [(x,) for x in dlog])
    db.executemany('insert or ignore into searches values (?,?,?,?,?,?,?,?,?,?,?,?,?)',
                   [r for realm, line in searches for r in search_rows(realm, line)])
    db.executemany('update items set stats = ? where key = ?', [(v, k) for k, v in stats.items()])
    add_vals(db, int(os.path.getmtime(path)), vals)
    if vendor:  # by item ID, onto each of its keys
        db.executemany('update items set vendor = ? where key = ?', [
            (vendor[int(k.split(':')[0])], k) for k, old in db.execute('select key, vendor from items')
            if k.split(':')[0].isdigit() and vendor.get(int(k.split(':')[0]), old) != old])
    seq = defaultdict(int)
    rows = []
    for (realm, i) in sorted(log, key=lambda x: (x[0], x[1])):
        e = log[(realm, i)]
        g = lambda n: e.get(n) if e.get(n) is not False else None
        sig = (realm, g(1), g(2), g(4), g(6), g(5))
        seq[sig] += 1
        rows.append((realm, g(1), g(2), g(3), g(4), g(5), g(6), g(7), g(8), g(9), g(10), g(11), g(12), seq[sig], g(13),
                     g(14), g(15)))
    db.executemany('insert or ignore into log values (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)', rows)
    # the posts of 29-30.11.2026 say 24 h but ran 8 h (each one that ran out did so 8 h after it went up)
    db.execute("update log set b = 8 where kind = 'P' and b = 24 and t < 1796079600")
    # an auctionID comes later than the entry (the post is logged first): fill it in
    db.executemany('update or ignore log set auction = ? where realm = ? and kind = ? and t = ? and name is ? and a is ? and qty is ? '
                   'and seq = ? and auction is null', [(r[14], r[0], r[1], r[2], r[4], r[6], r[5], r[13]) for r in rows if r[14]])
    db.executemany('update log set left = ? where realm = ? and kind = ? and t = ? and name is ? and a is ? and qty is ? '
                   'and seq = ? and left is null', [(r[15], r[0], r[1], r[2], r[4], r[6], r[5], r[13]) for r in rows if r[15]])
    db.executemany('update log set ctx = ? where realm = ? and kind = ? and t = ? and name is ? and a is ? and qty is ? '
                   'and seq = ? and ctx is null', [(r[16], r[0], r[1], r[2], r[4], r[6], r[5], r[13]) for r in rows if r[16]])
    for t, lines in deals.items():
        db.execute('delete from deals where t = ?', (t,))
        for ln in lines:
            f = str(ln).split('|')
            if len(f) < 10:
                continue
            key = f[-1]
            if not re.match(r'^\d+:', key):  # before 1.12.2026 the lines had no key
                continue
            num = lambda x: int(x) if x.lstrip('-').isdigit() else None
            db.execute('insert or replace into deals values (?,?,?,?,?,?,?,?,?,?,?)',
                       (t, key, f[0], f[1], f[2], num(f[3]), num(f[4]), num(f[5]), num(f[6]), num(f[7]), f[8]))
    return len(rows), len(deals)


def make_flips(db):
    """each unit bought, matched with the next sale of that item (by key, else by name), first in first out"""
    db.execute('delete from flips')
    # sorted by when it happened (ev: a mail's event, its run-out time - 30 days; X has its time)
    log = db.execute('select kind, t, key, name, qty, a, c, ev, plan from log order by ev, t, seq').fetchall()
    open_, seen_x = defaultdict(deque), defaultdict(deque)
    rows = []
    for kind, t, key, name, qty, a, c, at, plan in log:
        qty = qty or 1
        if kind == 'B':
            pl = (plan or '').split('|')
            pv = lambda i, f: f(pl[i]) if len(pl) > i and pl[i] not in ('', '?') else None
            for _ in range(int(qty)):
                r = dict(key=key, name=name, bought=at, cost=a / qty, plan_sell=pv(2, int), plan_path=pv(3, str),
                         plan_chance=pv(6, float), plan_alts=pv(7, int), plan_allowed=pv(8, int), sold=None, paid=None,
                         net=None, expired=0)
                rows.append(r)
                open_[name].append(r)
        elif kind in ('E', 'C'):
            for r in open_[name]:
                r['expired'] += 1 if kind == 'E' else 0
                break
        elif kind == 'V':  # sold to a vendor (14.12.2026): the flip ends there, at what the vendor paid
            for _ in range(int(qty)):
                if not open_[name]:
                    break
                r = open_[name].popleft()
                r['sold'], r['paid'], r['net'], r['vendor'] = at, a / qty, a / qty, True
        elif kind == 'X':  # the sale seen at the auction house: its time; the mail (S) brings the money
            for _ in range(int(qty)):
                if not open_[name]:
                    break
                r = open_[name].popleft()
                r['sold'], r['paid'], r['net'] = t, a, a * 0.95
                seen_x[name].append(r)
        elif kind == 'S':
            for _ in range(int(qty)):
                if seen_x[name]:  # already counted at X: the exact money only
                    r = seen_x[name].popleft()
                    r['paid'], r['net'] = a / qty, (a - (c or 0)) / qty
                    continue
                if not open_[name]:
                    break
                r = open_[name].popleft()
                r['sold'], r['paid'], r['net'] = at, a / qty, (a - (c or 0)) / qty
    for r in rows:
        r['outcome'] = 'vendor' if r.get('vendor') else 'sold' if r['sold'] else ('unsold' if r['expired'] else 'open')
        db.execute('insert into flips values (?,?,?,?,?,?,?,?,?,?,?,?,?,?)', tuple(r[k] for k in (
            'key', 'name', 'bought', 'cost', 'plan_sell', 'plan_path', 'plan_chance', 'plan_alts', 'plan_allowed', 'sold',
            'paid', 'net', 'expired', 'outcome')))
    return len(rows)


GEAR = ('cloth', 'leather', 'mail', 'plate', 'cloak', 'jewelry', 'shield')
WANTED = os.path.join(os.path.dirname(here), 'Wanted.lua')
WANTED_MAX = 15000


def write_wanted(db):
    """AHDeals/Wanted.lua: the gear without stats in the database (ours first) - the addon asks the game for them after
    login and keeps them in db.stats, which comes back here at the next write"""
    kinds = ','.join("'%s'" % k for k in GEAR)
    q = ("select key, name, kind, link, key in (select key from log) from items where stats is null and quality >= 2 "
         "and link like 'item:%%' and kind in (%s) order by 5 desc limit %d" % (kinds, WANTED_MAX))
    rows = db.execute(q).fetchall()

    def esc(x):
        return str(x).replace('\\', '\\\\').replace('"', '\\"').replace('|', '/')
    # what the database has (5.12.2026): the addon leaves it out of the saved file at logout - the scans (by when)
    # and the item searches (the newest per realm; the older lines were in the same files)
    scans = [t for (t,) in db.execute('select t from scans order by t desc limit 40')]
    searched = db.execute('select realm, max(t) from searches group by realm').fetchall()
    with open(WANTED + '.part', 'w', encoding='utf-8', newline='\n') as f:
        f.write('-- written by tools/ahdata.py: gear whose stats the database lacks (AHDeals asks the game for them after login)\n')
        f.write('-- and what the database has already (AHDeals leaves it out of the saved file)\n')
        f.write('AHDealsArchived = { scans = { %s }, searches = { %s } }\n' % (
            ''.join('[%d] = true, ' % t for t in scans),
            ''.join('["%s"] = %d, ' % (esc(r), t) for r, t in searched if r and t)))
        if not rows:
            f.write('AHDealsWanted = nil\n')
        else:
            f.write('AHDealsWanted = {\n')
            for key, name, kind, link, _ in rows:
                f.write('["%s"] = "%s|%s|%s",\n' % (key, esc(name), kind, link.replace('"', '')))
            f.write('}\n')
    os.replace(WANTED + '.part', WANTED)
    return len(rows)


def update(sv_files=None, quiet=False):
    sv_files = sv_files or glob.glob(os.path.join(game, 'WTF', 'Account', '*', 'SavedVariables', 'AHDeals.lua'))
    db = connect()
    t0 = time.time()
    if not db.execute('select 1 from log limit 1').fetchone():  # the first time: the log of earlier days too
        sv_files = sorted(glob.glob(os.path.join(dest, 'state', '*.lua.gz')) + glob.glob(os.path.join(dest, '*.lua.gz'))) + list(sv_files)
    with db:
        scans = add_scans(db)
        n_log = n_deals = 0
        for src in sv_files:
            a, b = add_sv(db, src)
            n_log, n_deals = n_log + a, n_deals + b
        flips = make_flips(db)
    wanted = write_wanted(db)
    db.close()  # (the archive runs for days: an open file could not be replaced)
    if not quiet:
        print('database %s: %d new scans, %d log entries read, deals of %d scans, %d flips, %d items wanted (%.1f s)' % (
            DB, scans, n_log, n_deals, flips, wanted, time.time() - t0))


if __name__ == '__main__':
    if sys.argv[1:2] == ['flips']:
        db = connect()
        for outcome, n, cost, net in db.execute('select outcome, count(*), sum(cost), sum(net) from flips group by outcome'):
            print('%-7s %4d bought for %8.0fs%s' % (outcome, n, cost / 100, '' if net is None else ', net %8.0fs' % (net / 100)))
    else:
        update()

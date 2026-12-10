"""Archives what AHDeals saves, outside the game, for working on the price model.

The game writes the saved variables only at /reload and logout, and reads all of them at every login, so the scans
cannot pile up there. The addon keeps each scan in the file until it has been on disk for 15 minutes (db.snapshot,
db.pending); this script copies them out:

  AHDealsArchive/scans/<realm>/<YYYYmmdd-HHMMSS>.txt.gz   one file per scan (the time of the scan), never twice
      line 1:  # t=<unix time> realm=<realm> fmt=<format>
      then:    <item key> TAB <name>|<sellers>|<kind>/<slot>/<required level>/<level in scan>|<prices>|<quality>|<link>
      prices:  <price per unit>x<count>~<time left 1-4>@<seller>, ...   (fmt 3 and 4: no quality/link or no ~time left;
               before fmt 6 no @seller: its number in the line "#sellers<TAB>name,name,..." after line 1)
  AHDealsArchive/state/AHDeals-<account>-<YYYYmmdd>.lua.gz   the whole file, the last of each day (history, sales, log)
  AHDealsArchive/ahdeals.sqlite                              all of it as tables for analysis (ahdata.py)

Windows keeps it running in the background (scheduled task "AHDeals archive", every 5 minutes it is started again if it
stopped):  pythonw archive.py --watch  looks at the file every 5 seconds and archives it right after the game wrote it
(and every 10 minutes runs the owner's private tools, if there - private.py; when they bring new snapshots of the house,
the report and the price list are made again, at most every 2 hours, so Prices.lua is fresh at the next login).
By hand, once:  python archive.py   It only reads the file again when it has changed.
"""
import glob, gzip, json, os, re, shutil, sys, time

here = os.path.dirname(os.path.abspath(__file__))
game = os.path.abspath(os.path.join(here, '..', '..', '..', '..'))  # tools -> AHDeals -> AddOns -> Interface -> game
dest = os.path.join(game, 'AHDealsArchive')
seen_file = os.path.join(dest, 'seen.json')

KEYED = re.compile(r'^\["((?:[^"\\]|\\.)*)"\] = (.*)$')
INDEXED = re.compile(r'^\[(\d+)\] = (.*)$')
TRAIL = re.compile(r',?\s*(--\s*\[\d+\])?$')


def unquote(v):
    v = TRAIL.sub('', v.strip())
    if v.startswith('"') and v.endswith('"'):
        return re.sub(r'\\(.)', lambda m: {'n': '\n', 't': '\t'}.get(m.group(1), m.group(1)), v[1:-1])
    if v in ('true', 'false'):
        return v == 'true'
    try:
        return float(v) if '.' in v or 'e' in v else int(v)
    except ValueError:
        return v


def read_scans(path):
    """The tables db.snapshot and db.pending[*] of the saved variables: a list of {t, realm, fmt, items}."""
    scans, stack, node = [], [], None  # stack of (key, counter); node = the scan being read, items under it
    with open(path, encoding='utf-8', errors='replace') as f:
        for raw in f:
            t = raw.strip()
            if not t or t.startswith('AHDealsDB = {'):
                if t.startswith('AHDealsDB'):
                    stack = [['db', 0]]
                continue
            if t.startswith('}'):
                if stack:
                    stack.pop()
                if node is not None and len(stack) < node['depth']:
                    scans.append(node)
                    node = None
                continue
            m = KEYED.match(t) or INDEXED.match(t)
            if m:
                key, val = m.group(1), m.group(2)
            else:  # an element of an array: "{" or a value with "-- [n]"
                stack[-1][1] += 1
                key, val = stack[-1][1], t
            path_keys = [k for k, _ in stack[1:]]
            if TRAIL.sub('', val) == '{':
                stack.append([key, 0])
                keys = [k for k, _ in stack[1:]]
                if node is None and (keys == ['snapshot'] or (len(keys) == 2 and keys[0] == 'pending')):
                    node = {'depth': len(stack), 'items': {}}
                continue
            if node is None:
                continue
            if len(path_keys) == node['depth'] - 1:
                node[key] = unquote(val)
            elif path_keys[-1:] == ['items']:
                node['items'][key] = unquote(val)
    return [s for s in scans if s.get('t') and s['items']]


def safe(name):
    return re.sub(r'[^A-Za-z0-9_-]+', '_', str(name)) or '_'


def main():
    files = glob.glob(os.path.join(game, 'WTF', 'Account', '*', 'SavedVariables', 'AHDeals.lua'))
    if not files:
        print('No saved variables of AHDeals found under ' + game)
        return
    os.makedirs(dest, exist_ok=True)
    try:
        with open(seen_file) as f:
            seen = json.load(f)
    except (OSError, ValueError):
        seen = {}
    for src in files:
        mtime = os.path.getmtime(src)
        if seen.get(src) == mtime or time.time() - mtime < 10:  # unchanged, or the game may still be writing it
            continue
        account = safe(os.path.basename(os.path.dirname(os.path.dirname(src))))
        new = 0
        for s in read_scans(src):
            stamp = time.strftime('%Y%m%d-%H%M%S', time.localtime(s['t']))
            folder = os.path.join(dest, 'scans', safe(s.get('realm', '?')))
            out = os.path.join(folder, stamp + '.txt.gz')
            if os.path.exists(out):
                continue
            os.makedirs(folder, exist_ok=True)
            with gzip.open(out + '.part', 'wt', encoding='utf-8') as g:
                g.write('# t=%d realm=%s fmt=%s\n' % (s['t'], s.get('realm', '?'), s.get('fmt', '?')))
                if s.get('sellers'):
                    g.write('#sellers\t%s\n' % s['sellers'])
                for key in sorted(s['items']):
                    g.write('%s\t%s\n' % (key, s['items'][key]))
            os.replace(out + '.part', out)
            new += 1
            print('scan archived:', out)
        day = time.strftime('%Y%m%d', time.localtime(mtime))
        state = os.path.join(dest, 'state', 'AHDeals-%s-%s.lua.gz' % (account, day))
        os.makedirs(os.path.dirname(state), exist_ok=True)
        with open(src, 'rb') as f, gzip.open(state + '.part', 'wb') as g:
            shutil.copyfileobj(f, g)
        os.replace(state + '.part', state)
        print('%s: %d new scan(s), state of the day %s' % (src, new, state))
        try:  # the database (ahdata.py) - a failure there must not stop the archive
            import ahdata
            ahdata.update([src])
            import report
            done = report.maybe()
            if done: print('report:', done)
        except Exception as e:
            print('database or report not updated:', e)
        seen[src] = mtime
        with open(seen_file, 'w') as f:
            json.dump(seen, f)


if __name__ == '__main__':
    if '--watch' in sys.argv:
        api_next = 0
        while True:
            # the owner's private tools (private.py), if there: a look every 10 minutes - before main(), whose saved
            # file may make the report (10.12.2026: on waking the report ran on the night-old snapshots first, then
            # held off 2 hours with the night's ones in)
            if time.time() >= api_next:
                api_next = time.time() + 600
                try:
                    import private
                    extra = private.module('bnet')
                    got = extra and extra.watch()
                    if got: print('private:', got)
                    # new snapshots of the house: the price list again (report.maybe - at most every 2 hours), not
                    # only when the game saves (6.12.2026: Prices.lua was 9.6 h old with an hour-old snapshot in)
                    if got and re.search(r'snapshot \d\d\.|\b[1-9]\d* new snapshots', got):
                        import report
                        done = report.maybe()
                        if done: print('report:', done)
                except Exception as e:
                    print('private tools failed:', e)
            try:
                main()
            except Exception as e:  # a file half written, a disk hiccup: the next look tries again
                print('error:', e)
            time.sleep(5)
    else:
        main()

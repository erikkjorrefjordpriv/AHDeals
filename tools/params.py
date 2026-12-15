"""The parameters of AHDeals' algorithm - the one place to change them.

The defaults are in AHDeals.lua (the table PRM, with what each does and why it has its value). Set a value in
OVERRIDES to change it: market.py writes the whole set to Market.lua (AHDealsMarket.params) and the addon uses it after
the next /reload; backtest.py uses the same values. Decide a change from a backtest, note it in the private PLAN.md's changelog.

  python params.py        the values in use, and which ones are overridden
"""
import os, re

ADDON = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

OVERRIDES = {
    # name: value
    # the alternatives rule off (1.12.2026): over 173 buys it stopped 17 that sold (10.7g profit) and caught 14 that did
    # not (4.9g spent, and those still have a value) - at every EQ_K tried it cost more than it saved. 9999 = never
    # that many cheaper alternatives, so it never stops a deal. Back to 10 to turn it on.
    'EQ_K': 9999,
}


def defaults():
    """the PRM table of AHDeals.lua: {name: number}"""
    src = open(os.path.join(ADDON, 'AHDeals.lua'), encoding='utf-8').read()
    body = src[src.index('local PRM = {'):]
    body = body[:body.index('\n}\n')]
    out = {}
    for name, expr in re.findall(r'\b([A-Z_]+) = ([\d.\s*]+?)(?=,|\n)', body):
        out[name] = eval(expr.strip(), {'__builtins__': {}})  # numbers and products like 2 * 3600 only
    return out


def current():
    d = defaults()
    unknown = set(OVERRIDES) - set(d)
    if unknown:
        raise KeyError('not parameters of AHDeals.lua: %s' % ', '.join(sorted(unknown)))
    d.update(OVERRIDES)
    return d


def lua(measured=None):
    """the 'params = { ... }' lines of Market.lua; measured: {name: value} measured from the data (None: the default)"""
    # only what differs from the defaults (15.12.2026: the whole set was written, so a default changed in AHDeals.lua
    # stayed at its old value until market.py ran again - SELL_LIFT 1.1 / STEP_MAX 1.1 showed as 1.2 / 1.25)
    current()  # (checks OVERRIDES)
    d = dict(OVERRIDES)
    d.update({k: v for k, v in (measured or {}).items() if v is not None and k not in OVERRIDES})
    return ['  params = {'] + ['    %s = %s,' % (k, repr(v)) for k, v in sorted(d.items())] + ['  },']


if __name__ == '__main__':
    d = defaults()
    for k, v in sorted(current().items()):
        print('%-15s %s%s' % (k, v, '' if v == d[k] else '   (default %s)' % d[k]))

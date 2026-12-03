"""Optional tools outside this repository, in <game>/AHDealsPrivate/tools: the owner's own (for one, Blizzard's auction
house data for the price list - data that may not be shared). Without that folder everything here works on the game's
own data alone: scans, item searches and the mail."""
import importlib, os, sys

here = os.path.dirname(os.path.abspath(__file__))
game = os.path.abspath(os.path.join(here, '..', '..', '..', '..'))  # tools -> AHDeals -> AddOns -> Interface -> game
folder = os.path.join(game, 'AHDealsPrivate', 'tools')


def script(name):
    """the path of a private script, or None"""
    path = os.path.join(folder, name)
    return path if os.path.isfile(path) else None


def module(name):
    """a private module, or None"""
    if not script(name + '.py'):
        return None
    if folder not in sys.path:
        sys.path.append(folder)
    return importlib.import_module(name)

# AHDeals

A World of Warcraft addon for the auction house (made for WoW Forever, Interface 16001: classic content with the modern
auction house). It finds green gear with a random suffix ("of the Bandit", "of the Beast" ...) listed far below what it
sells for, buys it with one click and helps you post it again.

## Install

Download **AHDeals.zip** from the release [Price list](../../releases/tag/prices) and unpack it into
`World of Warcraft/_forever_/Interface/AddOns` (you get the folder `AHDeals`), then restart the game. The zip is the
addon with the newest shared price list (`Base.lua`), made again as the prices change: download it again now and then
for fresh prices. (A copy of the repository works too, without the price list until you scan.)

## Use

- Open the auction house: the **AHDeals** button sits above its window. `/ahdeals` opens it too, `/ahdeals log` gives a
  summary in the chat.
- **Deals:** pick a suffix in the menu (a click searches it) or press **Sweep** to search the ticked ones in turn: it stops at the deals it finds and becomes **Buy** until they are bought. **Sweep all** searches every ticked suffix without stopping; the deals pile up in the list to buy when you like (one found before a later search takes two clicks: the first looks it up again). Click it again to stop. A click on a column title sorts the list by it (again: the other way, a third time: as found). By each suffix in the menu: the deals its searches found and how long ago the last was (hover for more).
  Each deal has a **Buy** button that buys exactly the auction shown, at the price shown. Under the search: **Min
  profit** (the least a deal must make), **Min ROI** and **Max price** (no unit dearer; empty: no limit) - Enter applies.
- `/ahdeals scan` reads the whole auction house, at most once per 15 minutes (the game's limit). The prices come from
  the price list; a scan adds your own data.
- **Sell:** your bags' gear, each with its price and duration set for you; **Post next** posts one a click. The lowest prices of all of them come in one query (up to 100 items each). It never waits: with cheaper copies out far under an item's worth it posts at its worth when few are (they sell first), at the cheapest when many are. A red row goes to a vendor: at a merchant, **Sell N given up** under its window sells those (12 a click; only what you bought with AHDeals), **Undo** buys them back.
- **Stats:** profit per day (or per hour today) or by item type, level range and suffix, what sold and was bought, the time from buying to selling, when things sell (by hour), the margin of the sales, how much sells by price and the best and worst items - for today, 7 or 14 days. Profit is counted when an item sells: what it brought after the cut, less what it cost, less the deposits.
- **History:** every purchase and sale of the last 14 days - bought, sold or all - with the time, what was paid, what it sold for after the cut, the profit and ROI (a purchase shows what its units sold for; hover a row for the whole story). Filter by name, price and day; click a column title to sort.
- **Status bar** (under every page): your active auctions with what they cost and bring if all sell, the ones sold with the gold on its way, and today's profit. Click it for the Stats page.
- **Macros:** `/click AHDeals_Deals`, `/click AHDeals_Sell`, `/click AHDeals_Stats`, `/click AHDeals_History` switch page; `/click AHDealsGo` and `/click AHDealsStop` sweep and stop; `/run AHDeals_PostNext()` posts the next item on the Sell page.
- **Mailbox:** opening it takes everything the auction house sent (bought, sold, expired, cancelled, outbid) - never
  a player's mail or cash on delivery. Hold Shift while opening it to take nothing.

The addon learns from what it sees: scans, item searches and your auction house mail (sold, expired, bought). All of it
is kept in `WTF/Account/<account>/SavedVariables/AHDeals.lua`.

## Files

- `AHDeals.lua` the price list, the Deals page, the scan; `Search.lua` suffix searches and buying; `Sell.lua` the Sell
  page; `Stats.lua` the Stats page and the status bar; `History.lua` the History page; `Record.lua` keeps every item search; `Mail.lua` empties the auction house mail; `Vendor.lua` sells what was given up at a merchant; `Demand.lua`, `Turnover.lua` who buys what, how fast it sells.
- `Market.lua`, `Prices.lua`, `Wanted.lua` are made by the tools below and are not in git. Without them the addon uses
  its built-in defaults.
- `Base.lua` the shared price list: one player's price list (a value per item, the sales behind it and their spread -
  nothing of their auctions, scans or mail) with the parameters fitted outside the game. Only in the release, never in
  git; used when there is no `Prices.lua`, as one source next to your own scans and sales.
- `tools/` (Python 3, optional): `archive.py --watch` copies the saved variables out of the game after every save into
  `_forever_/AHDealsArchive` and builds a database there (`ahdata.py`); `market.py`, `turnover.py`, `backtest.py`,
  `ideas.py` and `report.py` analyse it; `params.py` holds the model's parameters.

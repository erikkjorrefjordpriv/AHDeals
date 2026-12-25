local ADDON, NS = ...

-- The search (top of the Deals page). The Search button searches the auction house for a suffix ("of the Beast"). Its
-- result list (one row per item and suffix, with the cheapest price) is held against the price list (NS.Value: what
-- each key sells for by the model): a row whose cheapest price leaves Min profit and Min ROI is looked up - its
-- auctions, one query at a time - and only then judged, with all its auctions (judge): bought are the cheapest ones
-- that still leave the margin when sold at the price list's value, or just under the next auction left when that is
-- lower. A deal goes in the list under the others of its search, in the order found, and stays where it is (only the
-- Buy button changes it). A new search puts its deals on top; the deals of an earlier search of the same suffix go,
-- those of other suffixes stay under it (greyed) until bought or gone. The status line tells what the search does.
-- The key of a row: the suffix name (in the row's name, or db.sfxNameBy - the search's suffix number, 14303 for all
-- "of the Gorilla" rows, to the suffix name, learned from the rows and the look-ups) and the item give the key the
-- scan, the history or the price list had (NS.KeyFor: one number per item and name, while a name has up to four).
-- Without a key, what the suffix is worth on the item decides whether it is looked up; without a suffix name it is
-- looked up - and when a look-up teaches the suffix of a number, the rows of it still waiting are judged again.
-- (3.12.2026: "of the Elder", names not loaded yet: 16 of 223 rows known, 116 looked up one by one.)
-- The menu by the button: all suffixes known, the best first (the index of the scans, db.suffix "suffix|||"). Ticked
-- ones are searched in turn: when a search of the one on the menu is done, the next ticked one is put there and in the
-- search box. A click on a name searches that one next (db.sfxAt). The menu's order: AHDealsPrices.sweep first (the
-- private sweep.py: per suffix, the deals a search would have found a day in Blizzard's snapshots, by ROI x the chance
-- to sell), then the index. The ticks are set by hand (db.sfxUse[name]; by default ticked when the sweep's score is
-- above 0, without one at SFX_MIN x plain items or more). (6.12.2026: ticks that set themselves - a deal in the last 8
-- searches - left suffixes out whose deals come now and then; the owner: some suffixes are dead, which is easy to see.)
-- By each name: the deals its searches found and how long ago the last was - db.sfxFound[name] = { n = deals, s =
-- searches, t = the last search, lt = the last that found one }, from the searches kept (db.searchTimes) at first.
-- Sweep - the one button (6.12.2026, AHDeals.lua NS.MainClick: "one button to sweep and buy - I buy everything found"):
-- a deal ready -> it buys the deal's cheapest auction, the most profit first (a click a purchase, as the game wants);
-- else it starts a sweep: each ticked suffix searched once in turn, the deals piling up in the list while the next
-- ones are searched (buying goes first: the look-ups wait for it). No Stop: a click on a suffix in the menu, a search
-- of the player's own or the auction house closing ends it. Nothing is searched that a click did not start (as
-- Auctionator: one click, several searches). Which suffix next - by weight (8.12.2026, the owner: "the sweep should
-- search my most profitable suffixes more often - a very valuable one several times in a full sweep"): a search finds
-- the deals that came since the last search of that suffix, and they go (bought, expired) as time passes - 5.12-8.12.2026,
-- 3,300 searches: 0.28 deals a search 1-3 min after the last, 0.46 at 3-10, 0.94 at 10-30, best fit c x (1 - e^(-dt/T))
-- with T = W_T s. So a search of suffix i now is worth w_i x grow(dt_i), w_i = deals per unit of growth (its own,
-- weighed with W_K units of the sweep's score - AHDealsPrices.sweep, which follows our own deals a search at 0.96) x
-- the profit of its deals (its own with W_M deals of the mean), per second its searches take (0.6 - 5.3 s; not the
-- wait for the player buying). The sweep
-- searches the ticked one worth most each time; one it searched already again (at most as many times more as there are
-- suffixes ticked, W_GAP s after the last) - it is over when each was searched once. (db.sfxFound[name]: g / dg = the
-- growth and deals since the search before, v / vn = profit and deals, sec / sn = seconds and searches.)
-- Sweep all (6.12.2026, the owner: "some want to sweep and buy all they see, some sweep long and buy a few"): the same
-- sweep, but it does not wait at the deals - every ticked suffix once, the deals piling up in the list (KEEP), bought
-- from the list or with Sweep when one likes. A deal found before a later suffix search takes two clicks: the game has
-- let its auction go, the first looks it up again. A click while it runs stops it ("Stop"). While the player buys
-- (busy: a click, a deal looked up again for one, the mouse on a Buy button) it waits too, as Sweep (8.12.2026).
-- 19.12.2026: Sweep searches boxes instead of suffixes (BOXES, pickNext - the box sweep: page 1 of 25 queries, cheapest
-- first, with a slow loop of the ticked suffixes, all pages).
-- 19.12.2026, the owner: two ticks by the rules instead of Sweep / Sweep all - Segment (db.sweepSegment): the boxes, else
-- the ticked suffixes; Stop at deal (db.stopAtDeal): wait at the deals and go on until Stop, else one round (each box /
-- suffix once, in order) without waiting. So: both = the box sweep; neither = the old Sweep all; Stop at deal alone =
-- the old Sweep, the suffixes by their weights (pickSuffix), on until Stop. One button searches (and buys), Stop stops.
-- The value a deal is judged by is at most the usual cheapest (NS.MarketFair) when over CAP_X x that (3.12.2026, API
-- forward test: such keys sold at the usual cheapest, 0.44-0.79 x the value; 10 of 156 deals, every one false).
-- db.liveDiag: the last search - its first rows (item ID : suffix : item level | name | cheapest | units) and counts.

local SFX_MIN = 1.3 -- 2.12.2026: 23 of 44 suffixes, from of Shadow Wrath (11.6) to of the Bandit (1.33)
-- the sweep's weights (see the top): T s; s before a suffix again; the weight of the score / the mean profit; s a search
-- (W_GAP 10 s since 10.12.2026, was 30 - Erik: "extrem konkurrens om dem ... framförallt Shadow Wrath": the best searched
-- again as soon as their weight says so; simulated: Shadow Wrath every ~14 s (was ~28), Tiger / Agility ~20 s)
local W_T, W_GAP, W_K, W_M, W_SECS = 600, 10, 5, 5, 2.5
local function grow(dt) return 1 - math.exp(-math.max(0, dt) / W_T) end
local QUEUE_MAX, TIMEOUT, SEARCH_WAIT, KEEP = 250, 3, 6, 100 -- look-ups a search, seconds to wait, deals kept
-- (3.12.2026: twice the auction house's search found nothing - "No items found" - right after a purchase: the button
-- stayed grey 15 s. Now the search waits for the game's throttle, and nothing back, an empty list or a failure ends it
-- at once or after SEARCH_WAIT - search it again from the menu, the same suffix stays.)
local POLL = 1 -- seconds after a look-up without an answer: what the game holds of the item counts (a list it had
-- already may come without an event - 3.12.2026: "of Agility", 10 look-ups very slow)
local CUT = 0.05 -- the auction house's cut
local PANEL_ROWS, ENTRY_W, ENTRY_H = 22, 214, 18
local A = C_AuctionHouse
local ahOpen = AuctionHouseFrame and AuctionHouseFrame.IsShown and AuctionHouseFrame:IsShown() and true or false
local queue, inflight = {}, nil
local cur -- the search: { name, sfx, state = searching / checking / done, seen, st, deals, total, checked, at }
local deals = {} -- the list, the newest search's deals first
local ui -- { pick, sweep, status, page, panel } once the Deals page is built
local note -- a message to show for a while instead of the search's state: { text, t }
local asked -- the text of the last search sent to the auction house, not answered yet ("" without one)
local chain -- the sweep: { left = searches it may still do, i = searches sent, found = deals, done = suffixes searched,
-- now = the suffix searched, last, wait }
local CHAIN_GAP = 0 -- seconds between two searches of the sweep (8.12.2026: 0.3 -> 0, the next one goes when the last is
-- done - report() - and the game's throttle lets it; the sweep's searches were 1.5 s apart on 6.12)
local CAP_X = 1.2
-- a row looked up and turned down is not looked up again while the search list shows it exactly the same (10.12.2026,
-- Erik: "Upprepade uppslag på samma item i samma sökresultat inom en viss tid?" - since the best suffixes are searched
-- every 15-25 s, 48 of 84 look-ups were a key looked up before; a2b93a3 of 8.12 again, stricter): the same cheapest price
-- and the same units (more: a new auction, fewer: the ones above it bought - its sell plan may change), within SAME_FOR
-- s, the same rules and price list; an answer without auctions or a time-out marks nothing.
-- rejected[ikText(row's key)] = { price, qty, t, gen }
local SAME_FOR = 1800
local rejected = {}

local function getDB() return NS.DB and NS.DB() end
local function ikText(k) return string.format("%d:%d:%d", k.itemID or 0, k.itemSuffix or 0, k.itemLevel or 0) end
-- buying goes first: a purchase on its way, or purchases being clicked (the last click BUY_HOLD s ago at most, more
-- deals ready) - the sweep's queries wait, so that a click finds the game's throttle free (6.12.2026: a purchase sent
-- while a look-up held the throttle failed)
local BUY_HOLD = 2.5
-- deals of the last suffix search not bought yet (that one can afford): the sweep's next suffix search waits for them -
-- it would let the game forget their auctions (6.12.2026: purchases after the next suffix search failed without a word,
-- 6 of 6 - before it, 8 of 8 went through)
local function dealsWaiting()
  local gen, money = NS.BrowseGen or 0, GetMoney()
  for _, r in ipairs(deals or {}) do
    local a = r.list and r.list[1]
    if a and (r.gen or 0) == gen and (r.left or r.qty) > 0 and a.price <= money and time() - (r.at or 0) <= 600 then return true end
  end
end
-- a deal just found: the look-ups wait DEAL_HOLD s for its first click, so that the click finds the throttle free
-- (8.12.2026: a deal was clicked 1 s after it came, median - into the next look-up, which holds the throttle ~0.8 s of
-- every 0.9 s; purchases sent 3-15 s after the last click failed 7-9 %, within 2 s 0 %). In Sweep all only while the
-- player buys (a click in the last minute): there the deals may wait for later.
local DEAL_HOLD = 1.5
-- the player buying, in both sweeps (8.12.2026, the owner: in Sweep all a purchase took 3-4 clicks, also after Stop -
-- the buy log: clicks turned away by the throttle, held by the next look-up; a deal looked up again let go by the next
-- suffix search before its click): a deal looked up again for a click waits READY_HOLD s for it, a Buy button (a row's,
-- Sweep's) under the mouse HOVER_MAX s at most (from the mouse coming or the last click)
local READY_HOLD, HOVER_MAX = 4, 3
-- after a purchase the game sends a query of its own, 0.6-0.8 s after it (8.12.2026: 245 of 264 purchases), answered by
-- ~1.2 s: a search sent just before it got no answer ("of the Prophet: the auction house did not answer", sent 0.7 s
-- after the sweep's last deal was bought - BUY_HOLD held only while more deals were left). Nothing is sent for
-- BID_SETTLE s after a purchase (NS.lastBidT, the hooks by SendBrowseQuery's below), deals left or not.
-- 8.12.2026 (42 purchases: the game's message 0.6-0.8 s after 40, its READY 1.1-1.3 s; ours went at 1.6-1.8 s): until
-- the game's own message after the purchase is sent (Record.lua NS.gameSentT, BID_GAME s after it at the earliest - not
-- an earlier purchase's), BID_SETTLE s at most; then the throttle's READY (each sender waits for it) - ~1.15 s.
local BID_SETTLE, BID_GAME = 2.0, 0.45
local dealT -- GetTime() of the last deal found
-- why the sweep waits now (nil: it does not): buying, settle, click, ready, hover, deal
local function holdReason()
  if NS.IsBuying and NS.IsBuying() then return "buying" end
  if NS.lastBidT and GetTime() - NS.lastBidT < BID_SETTLE
    and not (NS.gameSentT and NS.gameSentT >= NS.lastBidT + BID_GAME) then return "settle" end
  if not (NS.NextDeal and NS.NextDeal()) then return nil end
  local now = GetTime()
  if NS.lastBuyClick and now - NS.lastBuyClick < BUY_HOLD then return "click" end
  if NS.buyReadyT and now - NS.buyReadyT < READY_HOLD then return "ready" end
  if NS.buyHover and now - math.max(NS.buyHover, NS.lastBuyClick or 0) < HOVER_MAX then return "hover" end
  if dealT ~= nil and now - dealT < DEAL_HOLD
    and (not (chain and chain.all) or (NS.lastBuyClick ~= nil and now - NS.lastBuyClick < 60)) then return "deal" end
end
-- (in db.ahLog when the reason changes, as it is asked - 8.12.2026, to see what each hold costs: HOLD reason / "")
local holdWas
local function busy()
  local why = holdReason()
  if why ~= holdWas then holdWas = why; if NS.AHNote then NS.AHNote("HOLD", why or "") end end
  return why ~= nil
end
-- Min profit (copper), Min ROI (a share), Max price of a unit (copper, nil: none)
local function rules()
  local d = getDB() or {}
  return d.minProfit or 0, (d.minRoi or 0) / 100, tonumber(d.maxPrice)
end
-- the rules and the price list a row was turned down by (rejected[].gen)
local function ruleGen()
  local minProfit, minRoi, maxPrice = rules()
  return string.format("%d:%s:%s:%s", NS.ScanGen or 0, tostring(minProfit), tostring(minRoi), tostring(maxPrice))
end
-- a sell price the price list is unsure of asks for more margin (the private PLAN.md: LOW_ROI x Min ROI)
local function roiFor(minRoi, conf)
  return conf == "low" and minRoi * (NS.P and NS.P.LOW_ROI or 1.5) or minRoi
end

-- the suffix list ---------------------------------------------------------------------------------------------------
-- { { name, index or nil }, ... }: those with an index the best first, then the others by name
-- (built again only after a scan's analysis (NS.ScanGen) or a new suffix name - 5.12.2026: ~4k matches and a sort, 1-3
-- times for each answer of a search; every caller only reads it)
local listCache, listGen, listNames
local function suffixList()
  local gen, names = NS.ScanGen or 0, 0
  for _ in pairs(NS.SuffixNames and NS.SuffixNames() or {}) do names = names + 1 end
  if listCache and listGen == gen and listNames == names then return listCache end
  local list, seen = {}, {}
  for seg, v in pairs(NS.SuffixIndex and NS.SuffixIndex() or {}) do
    local s = type(seg) == "string" and seg:match("^(.-)|||$")
    if s and s ~= "" and type(v) == "number" and not seen[s] then seen[s] = true; list[#list + 1] = { s, v } end
  end
  for _, s in pairs(NS.SuffixNames and NS.SuffixNames() or {}) do
    if type(s) == "string" and s ~= "" and not seen[s] then seen[s] = true; list[#list + 1] = { s } end
  end
  -- e[3]: the sweep's score (AHDealsPrices.sweep, the private sweep.py), those with one first
  local P, sw = AHDealsPrices, {}
  if type(P) == "table" and type(P.sweep) == "table" then
    for k, x in pairs(P.sweep) do if type(k) == "string" and type(x) == "number" then sw[k:lower()] = x end end
  end
  for _, e in ipairs(list) do e[3] = sw[e[1]:lower()] end
  table.sort(list, function(x, y)
    if (x[3] ~= nil) ~= (y[3] ~= nil) then return x[3] ~= nil end
    if x[3] and x[3] ~= y[3] then return x[3] > y[3] end
    if (x[2] ~= nil) ~= (y[2] ~= nil) then return x[2] ~= nil end
    if x[2] and x[2] ~= y[2] then return x[2] > y[2] end
    return x[1] < y[1]
  end)
  listCache, listGen, listNames = list, gen, names
  return list
end

local function isOn(d, e)
  local u = (type(d.sfxUse) == "table" and d.sfxUse or {})[e[1]]
  if u ~= nil then return u end
  if e[3] ~= nil then return e[3] > 0 end -- the sweep's score: a search would have found deals
  return (e[2] or 0) >= SFX_MIN
end

-- a search of a suffix over, in db.sfxFound ("empty", nothing found, counts as a search without deals; one the auction
-- house did not answer or that closing it cut off not at all)
-- (the weights' counts: since the search before; v: the profit of its deals; secs: how long it took)
local function addGrowth(r, dt, n, secs)
  if dt and dt > 0 then r.g, r.dg = (r.g or 0) + grow(dt), (r.dg or 0) + n end
  if secs then r.sec, r.sn = (r.sec or 0) + secs, (r.sn or 0) + 1 end
end
local function addRun(d, name, t, n, v, secs)
  d.sfxFound = type(d.sfxFound) == "table" and d.sfxFound or {}
  local r = d.sfxFound[name]
  if type(r) ~= "table" then r = { n = 0, s = 0 }; d.sfxFound[name] = r end
  addGrowth(r, r.t and t - r.t, n, secs)
  if v then r.v, r.vn = (r.v or 0) + v, (r.vn or 0) + n end
  r.n, r.s, r.t = (tonumber(r.n) or 0) + n, (tonumber(r.s) or 0) + 1, t
  if n > 0 then r.lt = t end
end
local function recordRun(c)
  local d = getDB()
  if not (d and c and c.sfx) or (c.failed and c.failed ~= "empty") then return end
  local st = c.st or {}
  addRun(d, c.sfx, time(), st.deals or 0, c.val or 0, st.t0 and GetTime() - st.t0 - (st.busy or 0))
end

-- what a search of each suffix of the list brings per unit of growth and second (see the top): name -> weight
local function weights(list)
  local d = getDB() or {}
  local F = type(d.sfxFound) == "table" and d.sfxFound or {}
  local sg, sd, gs, ds, sv, svn, ss, ns = 0, 0, 0, 0, 0, 0, 0, 0
  for _, e in ipairs(list) do
    local r = F[e[1]]
    if e[3] then ss, ns = ss + e[3], ns + 1 end
    if type(r) == "table" then
      sg, sd, sv, svn = sg + (r.g or 0), sd + (r.dg or 0), sv + (r.v or 0), svn + (r.vn or 0)
      if e[3] then gs, ds = gs + (r.g or 0) * e[3], ds + (r.dg or 0) end
    end
  end
  local R = sg > 0 and sd / sg or 1 -- deals a unit of growth, all suffixes
  local a = gs > 0 and ds / gs or (ss > 0 and R * ns / ss) or 0 -- the same a point of the score
  local V = svn > 0 and sv / svn or 1 -- the profit of a deal, all suffixes
  local W = {}
  for _, e in ipairs(list) do
    local r = F[e[1]]
    r = type(r) == "table" and r or {}
    local rate = ((r.dg or 0) + W_K * (e[3] and a * e[3] or R)) / ((r.g or 0) + W_K)
    local each = ((r.v or 0) + W_M * V) / ((r.vn or 0) + W_M)
    local secs = ((r.sec or 0) + 3 * W_SECS) / ((r.sn or 0) + 3)
    W[e[1]] = rate * each / math.max(0.5, secs)
  end
  return W
end

-- "12m", "3h", "2d" since t
local function ago(t)
  local s = math.max(0, time() - t)
  if s < 3600 then return math.floor(s / 60) .. "m" end
  if s < 2 * 86400 then return math.floor(s / 3600) .. "h" end
  return math.floor(s / 86400) .. "d"
end

-- the suffix to search next: db.sfxAt, else the first ticked one; and the list
local function current()
  local list, d = suffixList(), getDB() or {}
  for _, e in ipairs(list) do if e[1] == d.sfxAt then return e[1], list end end
  for _, e in ipairs(list) do if isOn(d, e) then return e[1], list end end
  return list[1] and list[1][1], list
end

-- the next ticked suffix after this one, round the list (itself when it is the only one)
local function nextOn(name)
  local list, d = suffixList(), getDB() or {}
  local at = 0
  for i, e in ipairs(list) do if e[1] == name then at = i end end
  for j = 1, #list do
    local e = list[(at + j - 1) % #list + 1]
    if isOn(d, e) then return e[1] end
  end
end

local function setBox(text)
  local ah = AuctionHouseFrame
  local box = ah and ah.SearchBar and ah.SearchBar.SearchBox
  if box then pcall(box.SetText, box, text) end
end

local function boxText()
  local ah = AuctionHouseFrame
  local box = ah and ah.SearchBar and ah.SearchBar.SearchBox
  local ok, text = pcall(function() return box and box:GetText() end)
  return ok and type(text) == "string" and text:lower():match("^%s*(.-)%s*$") or nil
end

-- the status line and the buttons -----------------------------------------------------------------------------------
local function running() return cur and (cur.state == "searching" or cur.state == "checking") end

-- one short line (8.12.2026, the owner: "less chatty but still informative"): the suffix without "of (the)", what the
-- search does, and when done its deals, items and seconds
local function shortName(name) return name and (name:gsub("^of the ", ""):gsub("^of ", "")) or "?" end
local function statusCore()
  if not ahOpen then return "|cff909090Open the auction house|r" end
  local c = cur
  if not c then return current() and "|cff909090Ready|r" or "|cff909090No suffixes yet|r" end
  local who = shortName(c.name)
  if c.state == "searching" then
    return c.waiting and "|cffffd000Waiting for the auction house...|r" or ("|cffffd000" .. who .. ": searching...|r")
  end
  if c.state == "checking" then
    return string.format("|cffffd000%s: checking %d/%d|r", who, math.min(c.checked + 1, c.total), c.total)
  end
  if c.failed == "empty" then return "|cffff5050" .. who .. ": nothing found - try again|r" end
  if c.failed then return "|cffff5050" .. who .. ": no answer - try again|r" end
  local n = c.deals == 0 and "|cff909090no deals|r" or ("|cff40ff40" .. c.deals .. (c.deals == 1 and " deal" or " deals") .. "|r")
  return string.format("%s: %s · %d items · %d s%s", who, n, c.st.rows, c.st.secs or 0,
    c.st.timeout > 0 and string.format(" · |cffff9040%d unanswered|r", c.st.timeout) or "")
end

-- a sweep's line: empty while all goes well (10.12.2026, the owner: "typ ingen info där så länge som allt är bra. Man
-- ser att sökningen ändras både i comboboxen och i sökfältet i AH" - before: "38/44 Magic: searching..." each query);
-- a search's trouble (alert: timed) and the notes (a purchase's) stay ALERT_FOR s
local ALERT_FOR = 10
local alert
local function statusText()
  local n = note and GetTime() - note.t < 10 and note
  local a = chain and ahOpen and alert and GetTime() - alert.t < ALERT_FOR and alert
  if n or a then return (a and not (n and n.t > a.t) and a or n).text end -- (the later)
  if chain and ahOpen then return "" end
  return statusCore()
end

local function fillPanel()
  local p = ui and ui.panel
  if not (p and p:IsShown()) then return end
  local now, list = current()
  local d = getDB() or {}
  for i, e in ipairs(list) do
    local en = p.entries[i]
    if not en then
      en = CreateFrame("Frame", nil, p)
      en:SetSize(ENTRY_W, ENTRY_H)
      en.check = CreateFrame("CheckButton", nil, en, "UICheckButtonTemplate")
      en.check:SetSize(20, 20); en.check:SetPoint("LEFT", 0, 0)
      en.check:SetScript("OnClick", function(self)
        local db = getDB()
        if not db then return end
        db.sfxUse = type(db.sfxUse) == "table" and db.sfxUse or {}
        db.sfxUse[en.name] = self:GetChecked() and true or false
      end)
      en.label = CreateFrame("Button", nil, en)
      en.label:SetSize(ENTRY_W - 22, ENTRY_H); en.label:SetPoint("LEFT", en.check, "RIGHT", 0, 0)
      en.text = en.label:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
      en.text:SetPoint("LEFT", 2, 0); en.text:SetJustifyH("LEFT")
      -- the deals found and how long ago the last was (db.sfxFound)
      en.info = en.label:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
      en.info:SetPoint("RIGHT", -6, 0); en.info:SetJustifyH("RIGHT")
      local hl = en.label:CreateTexture(nil, "HIGHLIGHT"); hl:SetColorTexture(1, 1, 1, 0.15); hl:SetAllPoints()
      en.label:SetScript("OnClick", function()
        if chain and NS.StopSweep then NS.StopSweep() end
        NS.PickSuffix(en.name)
        NS.SearchSuffix(en.name)
      end)
      en.label:SetScript("OnEnter", function(self)
        local db = getDB() or {}
        local r = type(db.sfxFound) == "table" and db.sfxFound[en.name]
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:AddLine(en.name)
        if type(r) == "table" and (tonumber(r.s) or 0) > 0 then
          GameTooltip:AddLine(string.format("%d deal%s in %d search%s", r.n or 0, r.n == 1 and "" or "s", r.s,
            r.s == 1 and "" or "es"), 1, 1, 1)
          GameTooltip:AddLine("Last deal: " .. (r.lt and ago(r.lt) .. " ago" or "never"), 0.7, 0.7, 0.7)
          if r.t then GameTooltip:AddLine("Last search: " .. ago(r.t) .. " ago", 0.7, 0.7, 0.7) end
        else
          GameTooltip:AddLine("Not searched yet", 0.7, 0.7, 0.7)
        end
        -- its weight in the sweep, against the middle one of those ticked
        local list = suffixList()
        local W, on = weights(list), {}
        for _, e in ipairs(list) do if isOn(db, e) then on[#on + 1] = W[e[1]] end end
        table.sort(on)
        local mid = on[math.floor((#on + 1) / 2)]
        if mid and mid > 0 and W[en.name] then
          GameTooltip:AddLine(string.format("Sweep weight: x%.1f the middle suffix", W[en.name] / mid), 0.5, 0.75, 1)
        end
        GameTooltip:Show()
      end)
      en.label:SetScript("OnLeave", function() GameTooltip:Hide() end)
      p.entries[i] = en
    end
    local col, row = math.floor((i - 1) / PANEL_ROWS), (i - 1) % PANEL_ROWS
    en:ClearAllPoints(); en:SetPoint("TOPLEFT", 8 + col * ENTRY_W, -24 - row * ENTRY_H)
    en.name = e[1]
    en.check:SetChecked(isOn(d, e))
    en.text:SetText((e[1] == now and "|cff40ff40" or "") .. e[1] .. (e[1] == now and "|r" or ""))
    local r = type(d.sfxFound) == "table" and d.sfxFound[e[1]]
    if type(r) ~= "table" or (tonumber(r.s) or 0) == 0 then en.info:SetText("")
    elseif (tonumber(r.n) or 0) == 0 then en.info:SetText("|cff8080800|r")
    else en.info:SetText(string.format("%d |cff909090%s|r", r.n, r.lt and ago(r.lt) or "")) end
    en:Show()
  end
  for i = #list + 1, #p.entries do p.entries[i]:Hide() end
  p:SetSize(16 + math.max(1, math.ceil(#list / PANEL_ROWS)) * ENTRY_W, 32 + math.min(math.max(#list, 1), PANEL_ROWS) * ENTRY_H)
end

local function updateButtons()
  -- the one button (AHDeals.lua NS.MainLabel): Buy the next deal, "..." while buying, Sweeping, Sweep
  local text, on
  if NS.MainLabel then text, on = NS.MainLabel(chain ~= nil, ahOpen and current() ~= nil) end
  text = text or (chain and "Sweeping..." or "Sweep")
  on = on == nil and (chain == nil and ahOpen and current() ~= nil) or on or false
  ui.sweep:SetText(text)
  ui.sweep:SetEnabled(on)
  ui.all:SetEnabled(chain ~= nil)
end
local function updateUI()
  if not ui then return end
  updateButtons()
  ui.pick:SetText(current() or "-")
  ui.status:SetText(statusText())
  fillPanel()
end

-- a message (of the Buy button) in the status line for 10 seconds
NS.SearchUpdate = function() updateUI() end
-- the game's throttle went free or busy (Record.lua): the one button (Buy waits for it to be free)
NS.SearchThrottle = function() if ui and ui.page and ui.page:IsShown() then updateButtons() end end
NS.SetStatus = function(text)
  note = { text = text, t = GetTime() }
  updateUI()
  C_Timer.After(10.1, updateUI)
end

-- the suffix to search next, from the menu
NS.PickSuffix = function(name)
  local d = getDB()
  if d then d.sfxAt = name end
  setBox(name)
  if ui and ui.panel then ui.panel:Hide() end
  updateUI()
end

-- the keys of the rows ------------------------------------------------------------------------------------------------
-- the suffix name at the end of an item's name ("Jet Loop of the Elder" -> "of the Elder"), the longest known
local function suffixInName(name)
  if type(name) ~= "string" then return nil end
  local best
  for _, nm in pairs(NS.SuffixNames and NS.SuffixNames() or {}) do
    if #nm < #name and name:sub(-#nm - 1) == " " .. nm and (not best or #nm > #best) then best = nm end
  end
  return best
end

-- the search's suffix number -> the suffix name (false when two were seen); true when it was new
local function learnName(byName, k, nm)
  local s = k.itemSuffix
  if not (s and s > 0 and nm) then return false end
  if byName[s] == nil then byName[s] = nm; return true end
  if byName[s] ~= nm then byName[s] = false end
  return false
end

-- a suffix number of ours for the name (to work out what the suffix is worth on an item that never had it)
local function numberOf(nm)
  for b, n in pairs(NS.SuffixNames and NS.SuffixNames() or {}) do if n == nm then return b end end
end

-- not gear: a row without a suffix of an item that cannot be worn - a search for "of Agility" finds Scroll of Agility
-- and Elixir of Agility too: stacked goods, a look-up of their item key never answers (3.12.2026: 7 of 10 look-ups
-- waited 3 s for nothing; their names were not loaded, so the game did not say they were stacked goods yet)
local function notGear(k)
  if (k.itemSuffix or 0) > 0 then return false end
  local f = (C_Item and C_Item.GetItemInfoInstant) or GetItemInfoInstant
  if not f then return false end
  local ok, id, _, _, loc = pcall(f, k.itemID)
  return ok and id ~= nil and (loc == nil or loc == "")
end

-- the suffix name of a row, its key (nil when neither the scan nor the history had the item with it)
local function keyOf(d, k, info)
  local byName = type(d.sfxNameBy) == "table" and d.sfxNameBy or {}
  local nm = suffixInName(info.itemName) or ((k.itemSuffix or 0) > 0 and byName[k.itemSuffix]) or nil
  if nm then return nm, NS.KeyFor and NS.KeyFor(k.itemID, nm) end
  if (k.itemSuffix or 0) == 0 then return nil, k.itemID .. ":" end -- no suffix at all
end

-- the value a deal is judged by: at most the usual cheapest when over CAP_X x that (and whether it was cut)
local function capValue(key, v)
  if NS.CapWorth then return NS.CapWorth(key, v) end
  local f = key and v and NS.MarketFair and NS.MarketFair(key)
  if f and f > 0 and v > CAP_X * f then return f, true end
  return v, false
end

-- whether a row is worth a look-up: what it sells for (by its key, or by its suffix on the item) leaves the margin
-- over its cheapest price - job.rank: that price against the value, the best first; a row without a suffix name is
-- looked up last (it teaches the suffix number)
local function consider(d, job, st)
  local k, info = job.itemKey, job.info
  local nm, key = keyOf(d, k, info)
  local v, conf, _
  local vkey = key
  if key then
    v, _, conf = NS.Value(key, k.itemID, info.itemName, info.quality, info.iconFileID)
  elseif nm then
    local b = numberOf(nm)
    vkey = b and (k.itemID .. "::" .. b)
    if b then v, _, conf = NS.Value(vkey, k.itemID, info.itemName, info.quality, info.iconFileID, true) end
  else
    job.unknown, job.rank = true, 2
    st.unknown = st.unknown + 1
    return true
  end
  if not v then st.noValue = st.noValue + 1; return false end
  v = capValue(vkey, v)
  local minProfit, minRoi, maxPrice = rules()
  minRoi = roiFor(minRoi, conf)
  local net = v * (1 - CUT) - job.price
  if net < minProfit or net < minRoi * job.price or (maxPrice and job.price > maxPrice) then
    -- (10.12.2026, Rule.lua: what the shadow rule would have bought of those Min ROI turns down)
    if net >= minProfit and NS.ShadowRow and not (maxPrice and job.price > maxPrice) then
      NS.ShadowRow(vkey, job.price, v, conf, minProfit, "0")
    end
    st.dear = st.dear + 1; return false
  end
  -- two or more of the key held that already ran out: no more of it (10.12.2026, Rule.lua)
  if NS.BuyBlocked and NS.BuyBlocked(vkey) then
    if NS.ShadowRow then NS.ShadowRow(vkey, job.price, v, conf, minProfit, "b") end
    st.dear = st.dear + 1; return false
  end
  -- a key that seldom sells must leave more (12.12.2026, Rule.lua NS.SlowProfit)
  if NS.SlowNeed and net < NS.SlowNeed(vkey, minProfit) then
    local on = net < NS.SlowProfit(vkey, minProfit) -- (off: shadow only - PRM.SLOW_ON)
    if NS.ShadowRow then NS.ShadowRow(vkey, job.price, v, conf, minProfit, on and "s" or "S") end
    if on then st.dear = st.dear + 1; return false end
  end
  local m = rejected[ikText(k)]
  if m and job.price == m.price and job.qty == m.qty and GetTime() - m.t < SAME_FOR and m.gen == ruleGen() then
    st.same = st.same + 1
    if NS.AHNote then NS.AHNote("SAME", ikText(k)) end -- (the AH log: a look-up saved)
    return false
  end
  job.rank = job.price / v
  st.cands = st.cands + 1
  return true
end

-- judging -----------------------------------------------------------------------------------------------------------
-- how many to buy at most: 1 + QTY_PER_SALE x the sales of the key seen (the price list's info: ours, the API's, the
-- scans' before it) - no stack of a key that sold once (3.12.2026: 3 Imposing Vests of the Monkey at 2g70, one sale)
local function maxCopies(info)
  local c = {}
  for x in (tostring(info or ""):match("^[^|]*|[^|]*|[^|]*|[^|]*|[^|]*|([%d/]+)") or ""):gmatch("%d+") do c[#c + 1] = tonumber(x) end
  return 1 + (NS.P and NS.P.QTY_PER_SALE or 1) * ((c[1] or 0) + (c[3] or 0) + (c[4] or 0))
end

-- the auctions of a key against what it sells for: the most of the cheapest (no more than maxQty units) that each leave
-- Min profit and Min ROI by what a unit brings once they are bought - the Sell page's own analysis (NS.SellPlan, 5.12.2026:
-- the price against the auctions left, the chance it sells, the deposits and the waiting; before: the value, or just
-- under the next auction left). nil when none do. maxPrice: no unit dearer (the Deals page's Max price; nil: none)
local function judge(all, v, minProfit, minRoi, maxQty, key, info, id, maxPrice)
  local top, units = 0, 0
  for k = 1, #all do
    if maxPrice and all[k].unit > maxPrice then break end
    units = units + all[k].q
    if k > 1 and units > (maxQty or math.huge) then break end
    top = k
  end
  for k = top, 1, -1 do
    local nxt = all[k + 1] and all[k + 1].unit
    local plan = NS.SellPlan and NS.SellPlan(key, v, info, nxt, #all - k, nil, id)
    local sell = plan and plan.price or ((nxt and nxt - 1 < v) and nxt - 1 or v)
    local each = plan and plan.e or sell * (1 - CUT) -- what a unit brings
    local u = all[k].unit
    local net = each - u
    if net >= minProfit and net >= minRoi * u then
      local list, qty, cost = {}, 0, 0
      for i = 1, k do list[i] = all[i]; qty, cost = qty + all[i].q, cost + all[i].price end
      local profit = each * qty - cost
      -- what the deal was judged by, for the expectation log once a unit is bought (NS.ExpLog, 14.12.2026)
      local held, failed = 0, 0
      if NS.Held then held, failed = NS.Held(key) end
      local exp = { v = v, each = each, mp = minProfit, mr = minRoi, n = #all, held = held, failed = failed,
        vendor = plan and plan.vendor, src = plan and plan.src }
      return { list = list, qty = qty, left = qty, cost = cost, sell = sell, hi = u, lo = all[1].unit, profit = profit,
        roi = profit / cost, next = nxt, others = #all - k, hours = plan and plan.hours, odds = plan and plan.odds, exp = exp }
    end
  end
end

-- the Sell page (8.12.2026): which of a key's auctions (cheapest first) to buy before ours goes up - the cheapest that
-- are deals by the rules here (Min profit, Min ROI, the copies its sales allow less have: those bought so already)
NS.JudgeAuctions = function(all, key, v, conf, info, id, have)
  local minProfit, minRoi = rules()
  v = v and capValue(key, v)
  local maxQty = maxCopies(info) - (have or 0)
  if not (v and all and all[1]) or maxQty < 1 or (NS.BuyBlocked and NS.BuyBlocked(key)) then return nil end
  if NS.SlowProfit then minProfit = NS.SlowProfit(key, minProfit) end -- (12.12.2026: a key that seldom sells)
  return judge(all, v, minProfit, roiFor(minRoi, conf), maxQty, key, info, id)
end

-- the auctions of an item the game has, by our key (not ours; the cheapest first)
local function readItem(itemKey)
  local n = A.GetNumItemSearchResults and A.GetNumItemSearchResults(itemKey) or 0
  if n == 0 then return nil end
  local ok, info = pcall(A.GetItemKeyInfo, itemKey)
  if not ok or type(info) ~= "table" then info = {} end
  if info.isCommodity then return nil end
  local fresh, any = {}, false
  for i = 1, n do
    local a = A.GetItemSearchResultInfo(itemKey, i)
    if a and a.buyoutAmount and a.buyoutAmount > 0 and not a.containsOwnerItem and a.itemLink and not (NS.IsGone and NS.IsGone(a.auctionID)) then
      local key = NS.VariantKey(a.itemLink)
      if key then
        local f = fresh[key]
        if not f then
          f = { id = itemKey.itemID, itemKey = itemKey, link = a.itemLink, name = a.itemLink:match("%[(.-)%]"), tex = info.iconFileID,
            quality = info.quality, all = {} }
          fresh[key], any = f, true
        end
        local q = (a.quantity and a.quantity > 0) and a.quantity or 1
        f.all[#f.all + 1] = { id = a.auctionID, price = a.buyoutAmount, q = q, unit = a.buyoutAmount / q, left = a.timeLeft }
      end
    end
  end
  for _, f in pairs(fresh) do table.sort(f.all, function(x, y) return x.unit < y.unit end) end
  return any and fresh or nil
end

-- a deal into the list: under those of its search found before it; one row a key
local function addDeal(key, f, v, how, res, conf, info)
  local c = cur
  local typeName, level, typeOrder = NS.ItemInfo(f.id)
  local r = { key = key, itemKey = f.itemKey, rowKey = f.rowKey, all = f.all, worth = v, how = how, conf = conf, info = info, typeName = typeName, typeOrder = typeOrder, search = c.name:lower(),
    at = time(), gen = NS.BrowseGen or 0, page = f.page, g = { id = f.id, link = f.link, name = f.name, tex = f.tex, quality = f.quality, reqLevel = level } }
  dealT = GetTime()
  NS.LastDealT = dealT -- (AHDeals.lua: the query of our own auctions waits for its click)
  -- (the search list's row came on a later page - RequestMoreBrowseResults: db.searchTimes' last field, the buy log's)
  if (f.page or 1) > 1 then c.st.deals2 = (c.st.deals2 or 0) + 1 end
  for k, x in pairs(res) do r[k] = x end
  for i = #deals, 1, -1 do
    if deals[i].key == key then
      if deals[i].search == r.search and not deals[i].old then deals[i] = r; if NS.Refresh then NS.Refresh() end; return end
      table.remove(deals, i)
      if i <= c.at then c.at = c.at - 1 end
    end
  end
  -- (a key once a sweep: overlapping boxes find the same deal again - 19.12.2026, "4 deals" with 3 in the list)
  if c.chain and chain then
    chain.keys = chain.keys or {}
    if not chain.keys[key] then chain.keys[key] = true; chain.found = chain.found + 1 end
  end
  c.at = c.at + 1
  table.insert(deals, c.at, r)
  c.deals = c.deals + 1
  c.val = (c.val or 0) + math.max(0, tonumber(r.profit) or 0)
  c.st.deals = c.deals
  if NS.NoteDeal then NS.NoteDeal(key, r.sell, r.qty, r.cost, r.next or false, r.others) end
  if NS.Refresh then NS.Refresh() end
end

-- the search ----------------------------------------------------------------------------------------------------------
-- a new search: the list keeps the deals of other searches not bought or gone yet (greyed), the newest on top
local function begin(name, sfx)
  queue, inflight = {}, nil
  if NS.StopRefresh then NS.StopRefresh() end -- (the sweep's last look-ups: a new search lets them go anyway)
  -- a search of the player's own ends the sweep's run (not the answer to its last search, come late)
  if chain and chain.now ~= name and chain.last ~= name then chain = nil end
  -- (the timing - db.searchTimes: wait = before each look-up, net / netTO = its answer / the time-outs, cpuRows /
  -- cpuJudge = ms working on the rows / the answers)
  local st = { at = date("%d.%m %H:%M:%S"), text = name, rows = 0, cands = 0, unknown = 0, noValue = 0, dear = 0, skip = 0, same = 0,
    looked = 0, got = 0, timeout = 0, deals = 0, sample = {}, t0 = GetTime(), throttle = 0, busy = 0, more = 0, answers = {},
    wait = 0, net = 0, netTO = 0, cpuRows = 0, cpuJudge = 0 }
  cur = { name = name, sfx = sfx, state = "searching", seen = {}, st = st, deals = 0, total = 0, checked = 0, at = 0, chain = chain ~= nil }
  local d = getDB()
  if d then
    d.liveDiag = st
  end
  local keep, lower = {}, name:lower()
  for _, r in ipairs(deals) do
    if r.search ~= lower and (r.left or r.qty) > 0 and r.list and r.list[1] and #keep < KEEP then r.old = true; keep[#keep + 1] = r end
  end
  deals = keep
  if NS.Refresh then NS.Refresh() end
end

-- The timing of a search (5.12.2026), one line each in db.searchTimes (the last TIMES_MAX; tools/ahdata.py keeps them
-- all - tools/timing.py, "/ahdeals timing"): "end time|suffix|in a sweep (1/0)|rows|candidates|looked up|answered|
-- timed out|deals|seconds in all|to send the search (the game's throttle)|its answer (to the first rows)|ms on the rows|
-- s before the look-ups (throttle, buying, more rows; .05 s after each answer)|s to their answers|s timed out|ms on the
-- answers|of the wait: throttle|buying|more rows|failed|deals from a later page of the list (8.12.2026)|sent how: ui /
-- direct (19.12.2026; searchModeNow; box: the box sweep)|rows of quality poor/common|rows of commodities|the query sent
-- (qText)|the box (its number; "" a suffix)|its page 2 asked for (the guard, 1/0)|the dearest price of its rows (copper)"
local TIMES_MAX = 500
local boxMsgs, boxBack = 0, 0 -- the sweep's messages (pages) and the slow loop's of them, since the reload (pickNext)
local function timed(c)
  if not c or c.timed then return end
  c.timed = true
  recordRun(c)
  local d, st = getDB(), c.st
  -- the sweep's messages (pickNext): the slow loop's share
  if c.chain and not (c.failed and c.failed ~= "empty") then
    local p = c.page or 1
    boxMsgs = boxMsgs + p
    if not c.box then boxBack = boxBack + p end
  end
  if not d then return end
  -- a box's searches (db.boxFound[n]: t the last, s searches, n deals, v their profit, g guard, r rows)
  if c.box and not (c.failed and c.failed ~= "empty") then
    d.boxFound = type(d.boxFound) == "table" and d.boxFound or {}
    local r = d.boxFound[c.box.n]
    if type(r) ~= "table" then r = { s = 0, n = 0, v = 0, g = 0, r = 0 }; d.boxFound[c.box.n] = r end
    r.t, r.s, r.n = time(), (r.s or 0) + 1, (r.n or 0) + (st.deals or 0)
    r.v, r.g, r.r = (r.v or 0) + (c.val or 0), (r.g or 0) + (st.guard or 0), (r.r or 0) + (st.rows or 0)
  end
  if type(d.searchTimes) ~= "table" then d.searchTimes = {} end
  local T, now = d.searchTimes, GetTime()
  local sent = st.tSent and st.tSent - st.t0 or now - st.t0
  T[#T + 1] = string.format("%d|%s|%d|%d|%d|%d|%d|%d|%d|%.1f|%.1f|%.1f|%.0f|%.1f|%.1f|%.1f|%.0f|%.1f|%.1f|%.1f|%s|%d|%s|%d|%d|%s|%s|%d|%d", time(),
    c.name, c.chain and 1 or 0, st.rows, st.cands, st.looked, st.got, st.timeout, st.deals, now - st.t0, sent,
    st.tRows and st.tRows - (st.tSent or st.t0) or 0, st.cpuRows, st.wait, st.net, st.netTO, st.cpuJudge, st.throttle,
    st.busy, st.more, c.failed and tostring(c.failed) or "", st.deals2 or 0, st.mode or "", st.low or 0, st.comm or 0, st.q or "",
    c.box and tostring(c.box.n) or "", st.guard or 0, st.top or 0)
  -- the sweep's line (statusText): a search's trouble, for ALERT_FOR s
  if c.chain then
    local who = shortName(c.name)
    local t = c.failed == "empty" and who .. ": nothing found" or c.failed == "send" and who .. ": not sent"
      or c.failed and c.failed ~= "closed" and who .. ": no answer"
      or st.timeout > 0 and string.format("%s: %d unanswered", who, st.timeout) or nil
    if t then alert = { text = "|cffff5050" .. t .. "|r", t = GetTime() }; C_Timer.After(ALERT_FOR + 0.1, updateUI) end
  end
  if #T > TIMES_MAX + 50 then
    local drop = #T - TIMES_MAX
    for i = 1, #T - drop do T[i] = T[i + drop] end
    for i = #T, #T - drop + 1, -1 do T[i] = nil end
  end
end

local function report()
  local c = cur
  if not c or c.state ~= "checking" then return end
  c.state, c.done = "done", date("%H:%M")
  c.st.secs = math.floor(GetTime() - (c.st.t0 or GetTime()) + 0.5)
  timed(c)
  -- a search of the suffix on the menu: the next ticked one goes there and in the search box - not a sweep's (10.12.2026:
  -- the box showed it ~0.23 s after each answer, half the changes Erik saw, never searched then - "Men i så fall borde
  -- vi ta bort de extra textbyten, som aldrig blir en sökning?"; the box and the menu show the suffix searched)
  if c.sfx and not c.chain and not c.stepped and not c.failed and c.sfx == current() then
    c.stepped = true
    local nxt, d = nextOn(c.sfx), getDB()
    if nxt and d then d.sfxAt = nxt; setBox(nxt) end
  end
  updateUI()
  -- the sweep's next search at once (8.12.2026: before, its ticker found it done up to 0.25 s later, then CHAIN_GAP)
  if chain and NS.SweepStep then C_Timer.After(0, NS.SweepStep) end
end

local sendNext, lookUp
sendNext = function()
  if inflight or not ahOpen then return end
  local c = cur
  -- nothing left to look up: done at once (6.12.2026: it waited for the game's throttle first - 30 % of a sweep's time)
  if #queue == 0 then
    if c and c.more and GetTime() - c.more < 5 then c.st.more = c.st.more + 0.5; C_Timer.After(0.5, sendNext); return end
    report()
    return
  end
  -- sent the moment the game's throttle is free (Send.lua), not while the player buys (busy); what it waited for, in
  -- db.liveDiag: busy (buying), throttle (the game's), more (rows coming)
  NS.WhenFree("lookup", NS.PRIO.lookup, function(wThr, wHold)
    if inflight or not ahOpen or cur ~= c then return end
    if c then c.st.busy, c.st.throttle = c.st.busy + wHold, c.st.throttle + wThr end
    if #queue == 0 then sendNext(); return end
    lookUp(c)
  end, busy)
end

-- the first row waiting, looked up now
lookUp = function(c)
  local job = table.remove(queue, 1)
  local order = Enum and Enum.AuctionHouseSortOrder
  if NS.AHTag then NS.AHTag("lookup") end
  local ok = pcall(A.SendSearchQuery, job.itemKey, { { sortOrder = order and order.Buyout or 4, reverseSort = false } }, true)
  if not ok then
    if c then c.checked = c.checked + 1 end
    C_Timer.After(0.2, sendNext)
    return
  end
  inflight, job.sent = job, GetTime()
  if c then c.st.looked, c.st.wait = c.st.looked + 1, c.st.wait + job.sent - (c.readyAt or job.sent) end
  C_Timer.After(POLL, function()
    local n = inflight == job and A.GetNumItemSearchResults and A.GetNumItemSearchResults(job.itemKey) or 0
    if n > 0 then NS.ItemAnswer(job.itemKey, "poll") end
  end)
  C_Timer.After(TIMEOUT, function()
    if inflight == job then
      inflight = nil
      if c then
        c.st.timeout, c.checked = c.st.timeout + 1, c.checked + 1
        c.st.netTO, c.readyAt = c.st.netTO + GetTime() - job.sent, GetTime()
        if #c.st.answers < 12 then c.st.answers[#c.st.answers + 1] = string.format("%d|-|%.1f", job.itemKey.itemID, GetTime() - job.sent) end
      end
      updateUI()
      sendNext()
    end
  end)
end

-- How a suffix search is sent (19.12.2026, a measurement): "ui" = the auction house's own search box (StartSearch),
-- "direct" = C_AuctionHouse.SendBrowseQuery ourselves, with the box's last query (its filters, categories, levels,
-- sorts) and only the text changed - as Dealinator does, but with the player's filters. db.searchMode: nil = direct
-- (the default since 19.12.2026); "ab" = every other search each way ("/ahdeals timing"); "ui" = the search box only.
local uiQuery    -- the last query the game's own window sent (the hook below)
local direct     -- true while we send one ourselves
local abFlip = false
local function copyQuery(q, text)
  local t = {}
  for k, v in pairs(q) do t[k] = v end
  t.searchString = text
  return t
end
local function searchModeNow()
  local d = getDB() or {}
  local m = d.searchMode
  if m == "ui" then return "ui" end
  if not uiQuery then return "ui" end -- (no query of the window's to copy yet: its filters unknown)
  if m == "ab" then abFlip = not abFlip; return abFlip and "direct" or "ui" end
  return "direct" -- (since 19.12.2026 the default, its button gone: the A/B measurement found them as fast, direct smoother)
end
NS.SetSearchMode = function(m)
  local d = getDB()
  if not d then return end
  if m == "ui" or m == "ab" then d.searchMode = m else d.searchMode = nil end
  print("|cff33ff99AHDeals:|r suffix searches: " .. (d.searchMode or "direct") ..
    (uiQuery and "" or " - the first one through the search box, to learn its filters"))
end

-- the box sweep (19.12.2026; the analysis: AHDealsPrivate PLAN.md): Sweep searches "boxes" - a text, item classes, a
-- level range, green and better, cheapest first (two sort keys: one alone is ignored) - page 1 only: 25 boxes hold ~95 %
-- of the deals' profit in ~25 messages, where the suffixes took ~50. A box: text, class groups, levels, cut (the price
-- page 1 must reach, gold; nil: it fits one page), seconds between its searches by day / evening / late / night.
-- (The auction house ignores one-letter words: "of the b" is "of the".)
local BOX_GROUP = { Misc = { { 4, 0 } }, Cloth = { { 4, 1 } }, Leather = { { 4, 2 } }, Mail = { { 4, 3 } }, Plate = { { 4, 4 } },
  Shield = { { 4, 6 } }, W1h = { { 2, 0 }, { 2, 4 }, { 2, 7 }, { 2, 13 }, { 2, 15 } }, W2h = { { 2, 1 }, { 2, 5 }, { 2, 6 }, { 2, 8 } },
  Staff = { { 2, 10 } }, Ranged = { { 2, 2 }, { 2, 3 }, { 2, 16 }, { 2, 18 }, { 2, 19 } } } -- (a bare weapon class is ignored)
local BOX_QUALITY = { 8, 9, 10, 11, 12 }
local BOX_SORTS = { { sortOrder = Enum and Enum.AuctionHouseSortOrder and Enum.AuctionHouseSortOrder.Price or 0, reverseSort = false },
  { sortOrder = 1, reverseSort = true } }
local BOX_GUARD = 0.7 -- page 2 only when page 1 is full and stops below this x its cut (a box gone wrong)
local BOX_BACKSTOP = { 0.09, 0.05, 0.05, 0.27 } -- the share of the messages for the slow loop (a ticked suffix, all pages)
local BOXES = {
  { "of the Tiger", { "Misc", "Cloth", "Leather", "Plate", "W1h", "Staff" }, 5, 60, 10.36, { 14, 14, 14, 20 } },
  { "of the", { "Misc" }, 5, 60, 1.29, { 12, 12, 12, 17 } },
  { "of", { "Misc", "Cloth", "Ranged" }, 55, 60, 3.96, { 21, 19, 19, 29 } },
  { "of the", { "Cloth", "Leather", "Staff" }, 10, 29, 0.22, { 20, 18, 18, 29 } },
  { "of Agility", { "Misc", "Leather", "Mail", "W1h", "Ranged" }, 10, 60, 10.36, { 16, 14, 14, 22 } },
  { "wrath", { "Misc", "Cloth", "Mail", "Plate" }, 15, 54, 1.51, { 14, 14, 14, 20 } }, -- (wrath: as often as Tiger - Shadow Wrath, extreme competition; the analysis 21 / 19 / 28)
  { "of the", { "Leather", "Plate", "Staff" }, 30, 60, 0.94, { 28, 26, 26, 37 } },
  { "of Healing", { "Misc", "Cloth", "Leather", "Plate", "Shield", "Staff", "Ranged" }, 5, 60, 4.65, { 23, 21, 21, 26 } },
  { "of Power", { "Misc", "Cloth", "Leather", "Mail", "Plate", "W1h", "W2h", "Staff" }, 5, 60, 2.09, { 23, 23, 23, 28 } },
  { "of Magic", { "Misc", "Cloth", "Leather", "Shield", "W1h", "Staff" }, 5, 60, 8.83, { 25, 24, 24, 32 } },
  { "of the", { "Misc", "Mail", "Plate", "Shield" }, 55, 60, 6.41, { 19, 18, 18, 26 } },
  { "of the", { "Mail" }, 35, 49, 1.51, { 32, 30, 30, 40 } },
  { "of the Sorcerer", { "Misc", "Cloth", "Leather", "Shield", "W1h", "Staff" }, 5, 60, 2.45, { 30, 29, 29, 32 } },
  { "wrath", { "Misc", "Cloth", "Plate", "Ranged" }, 45, 60, 27.11, { 14, 14, 14, 20 } }, -- (the dear Shadow Wrath, 258 g 8-19.12; the analysis 38 / 36 / 48)
  { "of the", { "Misc", "Mail", "Plate", "Shield" }, 45, 49, 2.45, { 34, 32, 32, 43 } },
  { "of Strength", { "Misc", "Cloth", "Leather", "Mail", "Plate", "Shield", "W2h" }, 5, 60, 2.09, { 42, 42, 42, 51 } },
  { "of the", { "Misc", "Plate", "Shield" }, 50, 54, 3.38, { 57, 54, 54, 70 } },
  { "of the Monkey", { "Misc", "Cloth", "Leather", "Mail", "W1h" }, 5, 60, 3.96, { 37, 37, 37, 37 } },
  { "of the", { "Plate", "Shield" }, 30, 44, 1.78, { 39, 38, 38, 50 } },
  { "of", { "Misc", "Cloth", "Staff" }, 5, 14, 0.42, { 52, 54, 54, 58 } },
  { "of the", { "Mail", "Staff" }, 20, 34, 0.68, { 38, 38, 38, 47 } },
  { "of Healing", { "Mail", "Plate", "Ranged" }, 5, 60, nil, { 75, 111, 111, 55 } },
  { "of the Bandit", { "Misc", "Cloth", "Leather", "W1h", "Ranged" }, 5, 60, nil, { 38, 38, 38, 37 } },
  { "of the", { "Leather", "Mail", "Shield" }, 5, 19, 0.42, { 53, 53, 53, 61 } },
  { "of the", { "Cloth", "Leather" }, 20, 29, 0.42, { 59, 61, 61, 64 } },
}
for i, b in ipairs(BOXES) do
  b.n, b.text, b.groups, b.lo, b.hi, b.cut, b.iv = i, b[1], b[2], b[3], b[4], b[5], b[6]
  b.label = string.format("box %d %s", i, b[1])
end
-- 1 day (7-17), 2 evening (17-21), 3 late (21-24), 4 night (0-7)
local function boxBlock()
  local h = tonumber(date("%H")) or 12
  return h < 7 and 4 or h < 17 and 1 or h < 21 and 2 or 3
end
local function boxQuery(b)
  local classes = {}
  for _, g in ipairs(b.groups) do
    for _, x in ipairs(BOX_GROUP[g] or {}) do classes[#classes + 1] = { classID = x[1], subClassID = x[2] } end
  end
  return { searchString = b.text, sorts = BOX_SORTS, filters = BOX_QUALITY, itemClassFilters = classes, minLevel = b.lo, maxLevel = b.hi }
end
NS.BoxQuery = function(n) return BOXES[n] and boxQuery(BOXES[n]) end -- (for tests)

-- a suffix (name), or a box (its label)
local function searchSuffix(name, box)
  name = box and box.label or name or current()
  local ah = AuctionHouseFrame
  if not name then return end
  if not (ahOpen and ah and ah:IsShown()) then NS.SetStatus("Open the auction house first."); return end
  if running() then return end
  local d = getDB()
  if d and not box then d.sfxAt = name end
  if ui and ui.panel then ui.panel:Hide() end
  if not chain then note = nil end -- (a sweep's: a purchase's note stays its 10 s - statusText)
  begin(name, not box and name or nil)
  local c = cur
  c.box, c.qtext = box, box and box.text
  -- sent when the game's throttle lets it (else the auction house may answer nothing - Send.lua), at most 3 s later
  local function send()
    if cur ~= c or c.state ~= "searching" then return end
    c.waiting = nil
    c.st.tSent = GetTime()
    local mode = box and "box" or searchModeNow()
    c.st.mode = mode
    local ok = pcall(function()
      if NS.AHTag then NS.AHTag("browse") end
      if mode == "box" then
        direct = true
        local ok2, err = pcall(A.SendBrowseQuery, boxQuery(box))
        direct = nil
        if not ok2 then error(err) end
        return
      end
      if mode == "direct" then
        direct = true
        local ok2, err = pcall(A.SendBrowseQuery, copyQuery(uiQuery, name))
        direct = nil
        if not ok2 then error(err) end
        return
      end
      if ah.SetDisplayMode and AuctionHouseFrameDisplayMode then ah:SetDisplayMode(AuctionHouseFrameDisplayMode.Buy) end
      ah.SearchBar.SearchBox:SetText(name)
      ah.SearchBar:StartSearch()
    end)
    if not ok then c.state, c.failed = "done", "send"; timed(c) end
    C_Timer.After(SEARCH_WAIT, function()
      if cur == c and c.state == "searching" then
        c.state, c.failed = "done", "no answer"; timed(c)
        -- the sweep's: searched again once, at once (chainStep - 8.12.2026: it went on to the next suffix)
        if chain and c.chain and not (chain.retried and chain.retried[name]) then chain.retry = box or name end
        updateUI()
      end
    end)
    updateUI()
  end
  c.waiting = true
  updateUI()
  -- (the sweep's: not while the player buys - it would let the game forget the auctions being bought)
  NS.WhenFree("browse", NS.PRIO.browse, send, function() return c.chain and busy() end, 3)
end
NS.SearchSuffix = function(name) searchSuffix(name) end
NS.StatusText = function() return statusText() end -- (for tests)

-- the sweep ---------------------------------------------------------------------------------------------------------
-- the next suffix of a suffix sweep that waits at deals (Segment off, Stop at deal on - the sweep before the boxes): the
-- ticked one worth most now (see the top), W_GAP s since its last search at least; nil: none yet
local function pickSuffix(ch)
  local list, d = suffixList(), getDB() or {}
  local F = type(d.sfxFound) == "table" and d.sfxFound or {}
  local W, now = weights(list), time()
  local best, bs
  for _, e in ipairs(list) do
    local name = e[1]
    if ch.set[name] then
      local r = F[name]
      local dt = type(r) == "table" and r.t and now - r.t or 1e9
      if dt >= W_GAP then
        local x = (W[name] or 0) * grow(dt)
        if not best or x > bs then best, bs = name, x end
      end
    end
  end
  return best
end

-- Sweep's next search (19.12.2026, the box sweep): the slow loop's suffix when it is behind its share of the messages
-- (BOX_BACKSTOP: the ticked one searched longest ago, all pages), else the box most overdue - the time since its last
-- search over its interval now (db.boxFound[n].t). A box of one suffix that is not ticked is not searched.
local BACK_COST = 1.7 -- the messages of a suffix search, about
local function pickNext(ch)
  local d = getDB() or {}
  local blk, now = boxBlock(), time()
  if boxBack + BACK_COST <= BOX_BACKSTOP[blk] * (boxMsgs + BACK_COST) then
    local F = type(d.sfxFound) == "table" and d.sfxFound or {}
    local best, bt
    for _, e in ipairs(suffixList()) do
      if ch.set[e[1]] then
        local r = F[e[1]]
        local t = type(r) == "table" and tonumber(r.t) or 0
        if not best or t < bt then best, bt = e[1], t end
      end
    end
    if best then return best end
  end
  local B = type(d.boxFound) == "table" and d.boxFound or {}
  local best, bs
  for _, b in ipairs(BOXES) do
    if ch.boxOn[b.n] then
      local r = B[b.n]
      local x = (type(r) == "table" and r.t and now - r.t or 1e9) / b.iv[blk]
      if not best or x > bs then best, bs = b, x end
    end
  end
  return nil, best
end
-- the boxes Sweep searches: all but those of one suffix not ticked
local function boxesOn(set)
  local on, single = {}, {}
  for _, e in ipairs(suffixList()) do single[e[1]:lower()] = e[1] end
  for _, b in ipairs(BOXES) do
    local s = single[b.text:lower()]
    on[b.n] = not s or set[s] or false
  end
  return on
end

local function endChain(text)
  local ch = chain
  chain = nil
  if text then NS.SetStatus(text) else updateUI() end
  -- its last step: the deals of the earlier suffixes looked up again, so that their first click buys (AHDeals.lua)
  if ch and ahOpen and NS.RefreshDeals then NS.RefreshDeals() end
end
-- a search, the sweep or the player buying (AHDeals.lua NS.RefreshDeals waits for them)
NS.SweepBusy = function() return running() or chain ~= nil or busy() end

-- the next search of the sweep, once the last is over (four times a second while it runs)
local function chainStep()
  local ch = chain
  if not ch then return end
  if not ahOpen then endChain(); return end
  if running() or busy() or (not ch.all and dealsWaiting()) then return end
  if ch.now then ch.now, ch.wait = nil, GetTime() + CHAIN_GAP end -- its search is over
  -- a search the auction house did not answer: once more (searchSuffix)
  if ch.retry then
    local x = ch.retry
    local box = type(x) == "table" and x or nil
    local name = box and box.label or x
    ch.retry, ch.retried = nil, ch.retried or {}
    ch.retried[name], ch.now, ch.last = true, name, name
    searchSuffix(not box and name or nil, box)
    return
  end
  -- the end of a sweep, short: "Sweep done: 3 deals · 14 suffixes"
  local function done()
    return string.format("Sweep done: %s · %d %s", ch.found > 0 and string.format("|cff40ff40%d deal%s|r", ch.found,
      ch.found == 1 and "" or "s") or "|cff909090no deals|r", ch.i, ch.seg and "boxes" or "suffixes")
  end
  if ch.left <= 0 then endChain(done()); return end
  if GetTime() < (ch.wait or 0) then return end
  local name, box
  if ch.round then
    -- one round: each box / ticked suffix once, in order
    if ch.seg then
      for _, b in ipairs(BOXES) do if ch.boxOn[b.n] and not ch.done[b.label] then box = b; break end end
    else
      for _, e in ipairs(suffixList()) do if ch.set[e[1]] and not ch.done[e[1]] then name = e[1]; break end end
    end
  elseif ch.seg then
    name, box = pickNext(ch)
  else
    name = pickSuffix(ch)
    if not name and (ch.i > 0 or current()) then return end -- (each searched within W_GAP s: the next tick)
  end
  if not (name or box) then endChain(ch.i == 0 and "|cff909090No suffixes ticked|r" or done()); return end
  local label = box and box.label or name
  ch.left = ch.left - 1
  ch.i, ch.now, ch.last, ch.done[label] = ch.i + 1, label, label, true
  searchSuffix(name, box)
end

-- the Sweep button: the sweep the two ticks say (see the top)
local function startSweep()
  if chain then return end
  if not (ahOpen and AuctionHouseFrame and AuctionHouseFrame:IsShown()) then NS.SetStatus("Open the auction house first."); return end
  local d, n, set = getDB() or {}, 0, {}
  for _, e in ipairs(suffixList()) do if isOn(d, e) then n, set[e[1]] = n + 1, true end end
  if n == 0 then set[current() or ""] = true end -- (none ticked: the one shown)
  local seg, wait = d.sweepSegment ~= false, d.stopAtDeal ~= false
  -- ch.all: it does not wait at the deals (busy, chainStep; Stop at deal counts at once - NS.SweepOptions); ch.round:
  -- one round, else on until Stop or the auction house closes
  local ch = { left = math.huge, set = set, i = 0, found = 0, done = {}, all = not wait or nil, round = not wait or nil,
    seg = seg or nil, boxOn = boxesOn(set) }
  chain = ch
  if ui and ui.panel then ui.panel:Hide() end
  local t
  t = C_Timer.NewTicker(0.25, function() if chain ~= ch then t:Cancel() else chainStep() end end)
  chainStep()
  updateUI()
end
NS.Sweep = startSweep -- (for tests)
NS.StartSweep = startSweep
NS.SweepStep = chainStep
NS.StopSweep = function() if chain then endChain("Sweep stopped.") end end
-- a tick changed (AHDeals.lua): Stop at deal counts at once for a sweep running; Segment from the next one
NS.SweepOptions = function()
  local d = getDB() or {}
  if chain then chain.all = d.stopAtDeal == false or nil end
  updateUI()
end
NS.Sweeping = function() return chain end -- (for tests)
NS.Deals = function() return deals end

-- "/ahdeals timing": where the searches of the last 2 hours spent their time (db.searchTimes; tools/timing.py the same
-- over all kept)
NS.TimingReport = function()
  local d = getDB()
  local T = d and type(d.searchTimes) == "table" and d.searchTimes or {}
  local from, n, sw, gaps, gapN, prevEnd = time() - 2 * 3600, 0, 0, 0, 0, nil
  -- by how they were sent (field 23): searches, s to send, s to the answer, rows, look-ups, s throttled before them,
  -- s from the search before's end (in a sweep: the gap after a search, put on that search's way)
  local M, prevMode = {}, nil
  local s = { total = 0, send = 0, answer = 0, rows = 0, wait = 0, net = 0, to = 0, judge = 0, thr = 0, buy = 0, more = 0,
    looked = 0, got = 0, timeout = 0, deals = 0 }
  for _, line in ipairs(T) do
    local f = {}
    for x in (line .. "|"):gmatch("([^|]*)|") do f[#f + 1] = x end
    local t, total = tonumber(f[1]) or 0, tonumber(f[10]) or 0
    if t >= from and #f >= 20 then
      n = n + 1
      if f[3] == "1" then
        sw = sw + 1
        local start = t - total
        if prevEnd and start - prevEnd >= 0 and start - prevEnd < 30 then
          gaps, gapN = gaps + start - prevEnd, gapN + 1
          local pm = prevMode and M[prevMode]
          if pm then pm.gap, pm.gapN = pm.gap + start - prevEnd, pm.gapN + 1 end
        end
        prevEnd = t
      else prevEnd = nil end
      local mode = f[23] ~= "" and f[23] or nil
      prevMode = f[3] == "1" and mode or nil
      if mode then
        M[mode] = M[mode] or { n = 0, send = 0, answer = 0, rows = 0, looked = 0, thr = 0, gap = 0, gapN = 0, failed = 0 }
        local m = M[mode]
        m.n, m.send, m.answer = m.n + 1, m.send + (tonumber(f[11]) or 0), m.answer + (tonumber(f[12]) or 0)
        m.rows, m.looked, m.thr = m.rows + (tonumber(f[4]) or 0), m.looked + (tonumber(f[6]) or 0), m.thr + (tonumber(f[18]) or 0)
        if f[21] ~= "" and f[21] ~= "empty" then m.failed = m.failed + 1 end
      end
      s.total, s.send, s.answer = s.total + total, s.send + (tonumber(f[11]) or 0), s.answer + (tonumber(f[12]) or 0)
      s.rows, s.wait, s.net = s.rows + (tonumber(f[13]) or 0) / 1000, s.wait + (tonumber(f[14]) or 0), s.net + (tonumber(f[15]) or 0)
      s.to, s.judge = s.to + (tonumber(f[16]) or 0), s.judge + (tonumber(f[17]) or 0) / 1000
      s.thr, s.buy, s.more = s.thr + (tonumber(f[18]) or 0), s.buy + (tonumber(f[19]) or 0), s.more + (tonumber(f[20]) or 0)
      s.looked, s.got, s.timeout = s.looked + (tonumber(f[6]) or 0), s.got + (tonumber(f[7]) or 0), s.timeout + (tonumber(f[8]) or 0)
      s.deals = s.deals + (tonumber(f[9]) or 0)
    end
  end
  local function out(text) print("|cff33ff99AHDeals:|r " .. text) end
  if n == 0 then out("No searches timed in the last 2 hours."); return end
  local function pc(x) return math.floor(100 * x / math.max(s.total, 0.1) + 0.5) end
  local rest = s.total - s.send - s.answer - s.rows - s.wait - s.net - s.to - s.judge
  out(string.format("Searches, last 2 h: %d (%d in sweeps), %d s in all, %d deals%s.", n, sw, s.total, s.deals,
    gapN > 0 and string.format("; %.1f s between two searches of a sweep", gaps / gapN) or ""))
  out(string.format("1 send (the game's throttle): %.0f s (%d%%). 2 the auction house's answer: %.0f s (%d%%). 3 the rows: %.1f s (%d%%).",
    s.send, pc(s.send), s.answer, pc(s.answer), s.rows, pc(s.rows)))
  out(string.format("4 look-ups (%d): waiting to send %.0f s (%d%% - throttle %.0f, buying %.0f, more rows %.0f), answers %.0f s (%d%%), timed out %d = %.0f s (%d%%).",
    s.looked, s.wait, pc(s.wait), s.thr, s.buy, s.more, s.net, pc(s.net), s.timeout, s.to, pc(s.to)))
  out(string.format("5 judging the answers: %.1f s (%d%%). The rest: %.0f s (%d%%). A look-up: %.1f s.", s.judge, pc(s.judge),
    rest, pc(rest), s.looked > 0 and (s.wait + s.net + s.to + s.judge) / s.looked or 0))
  for _, mode in ipairs({ "ui", "direct" }) do
    local m = M[mode]
    if m and m.n > 0 then
      out(string.format("%s: %d searches, %.2f s to send, %.2f s to the answer, %d rows, throttled %.2f s per look-up, %s, %d failed.",
        mode == "ui" and "Search box" or "Direct", m.n, m.send / m.n, m.answer / m.n, m.rows / m.n,
        m.looked > 0 and m.thr / m.looked or 0, m.gapN > 0 and string.format("%.2f s to the next search", m.gap / m.gapN) or "-", m.failed))
    end
  end
end

-- the lowest price of each item in the latest suffix searches, when none of ours was among its auctions (the Sell page
-- posts at it, with no look-up of its own, while it is fresh): [key] = { lowest buyout, auctions, when }
local listed = {}
function NS.BrowseListing(key)
  local e = key and listed[key]
  if e then return e[1], e[2], e[3] end
end

-- the result list of a search: the rows worth a look-up, the most promising first
local function onBrowse(fresh, tAns)
  if NS.FilterTesting or NS.KeysAsked then return end -- (FilterTest.lua's queries; a list of item keys: not a search)
  local d = getDB()
  if not d then return end
  local ok, list = pcall(A.GetBrowseResults)
  if not (ok and type(list) == "table") then return end
  -- a new search (its text, from the query sent - SendBrowseQuery, hooked below): ours (the button), or one of the
  -- player's own; a list that comes without one is the same search updated - only its new rows count
  local text = fresh and asked or nil
  if fresh then asked = nil end
  if text == nil and not cur and fresh then text = boxText() end -- (no hook)
  if text ~= nil and not (cur and cur.state == "searching" and text == (cur.qtext or cur.name):lower()) then
    if text == "" then return end
    local sfx
    for _, e in ipairs(suffixList()) do if e[1]:lower() == text then sfx = e[1] end end
    begin(sfx or text, sfx)
  elseif not cur then return end
  local c, st = cur, cur.st
  local p0 = debugprofilestop()
  st.tRows = st.tRows or tAns or GetTime()
  local rows = {}
  for _, res in ipairs(list) do
    local k = res.itemKey
    if type(k) == "table" and k.itemID and not c.seen[ikText(k)] then c.seen[ikText(k)] = true; rows[#rows + 1] = res end
  end
  if #rows == 0 and c.state ~= "searching" then return end
  if #rows == 0 and #list == 0 then c.state, c.failed, c.done = "done", "empty", date("%H:%M"); timed(c); updateUI(); return end
  c.state = "checking"
  if not inflight then c.readyAt = GetTime() end
  d.sfxNameBy = type(d.sfxNameBy) == "table" and d.sfxNameBy or {}
  local infos = {}
  for i, res in ipairs(rows) do
    local ok2, info = pcall(A.GetItemKeyInfo, res.itemKey)
    infos[i] = ok2 and type(info) == "table" and info or {}
    learnName(d.sfxNameBy, res.itemKey, suffixInName(infos[i].itemName))
  end
  local comm = type(d.commodity) == "table" and d.commodity or {} -- (onCommodity: the game said so)
  for i, res in ipairs(rows) do
    local k, info, price = res.itemKey, infos[i], res.minPrice or 0
    st.rows = st.rows + 1
    -- (19.12.2026: the search box's filters seem not to hold - white items, an elixir: counted, searchTimes 24-25)
    if type(info.quality) == "number" and info.quality <= 1 then st.low = (st.low or 0) + 1 end
    if info.isCommodity then st.comm = (st.comm or 0) + 1 end
    if #st.sample < 12 then
      st.sample[#st.sample + 1] = string.format("%s|%s|%d|%d|%s", ikText(k), info.itemName or "?", price, res.totalQuantity or 0,
        info.isCommodity and "commodity" or "")
    end
    if info.isCommodity or comm[k.itemID] or (k.battlePetSpeciesID or 0) > 0 or price <= 0 or notGear(k) then st.skip = st.skip + 1
    else
      if not res.containsOwnerItem then
        local _, key = keyOf(d, k, info)
        if key then listed[key] = { price, res.totalQuantity or 1, time() } end
      end
      local job = { itemKey = k, price = price, qty = res.totalQuantity or 0, info = info, page = c.page or 1 }
      if consider(d, job, st) then queue[#queue + 1] = job end
    end
  end
  table.sort(queue, function(x, y) return x.rank < y.rank end)
  while #queue > QUEUE_MAX do table.remove(queue) end
  c.total = c.checked + #queue + (inflight and 1 or 0)
  -- the rest of a long list
  c.more = nil
  local more = A.HasFullBrowseResults and A.RequestMoreBrowseResults and not A.HasFullBrowseResults()
  if c.box then
    -- a box: page 1 only (cheapest first: its deals are there), page 2 when page 1 is full and stops below BOX_GUARD x
    -- its cut (the box holds more than it should: searchTimes' guard field)
    local top = 0
    for _, res in ipairs(list) do if (res.minPrice or 0) > top then top = res.minPrice end end
    st.top = top
    more = more and (c.page or 1) == 1 and c.box.cut ~= nil and #list >= 500 and top < BOX_GUARD * c.box.cut * 1e4
    if more then st.guard = 1 end
  end
  if more then
    -- (asked for when the throttle is free, before the look-ups - Send.lua: 9.12.2026, asked for at once the game queued
    -- it, and dropped it for a look-up sent before it went; c.more: its rows are coming, sendNext waits for them)
    c.more = GetTime()
    NS.WhenFree("more", NS.PRIO.more, function()
      if cur ~= c then return end
      if A.HasFullBrowseResults() then c.more = nil; return end
      if NS.AHTag then NS.AHTag("more") end
      if pcall(A.RequestMoreBrowseResults) then c.more, c.page = GetTime(), (c.page or 1) + 1 else c.more = nil end
    end, nil, 3)
  end
  st.cpuRows = st.cpuRows + debugprofilestop() - p0
  updateUI()
  sendNext()
end

-- after a look-up taught a suffix: the rows still waiting without one, again
local function resolveWaiting(d)
  local c = cur
  if not c then return end
  for i = #queue, 1, -1 do
    local job = queue[i]
    if job.unknown then
      job.unknown = nil
      c.st.unknown = c.st.unknown - 1
      if not consider(d, job, c.st) then table.remove(queue, i) end
    end
  end
  table.sort(queue, function(x, y) return x.rank < y.rank end)
  c.total = c.checked + #queue + (inflight and 1 or 0)
end

-- the auctions of the item looked up came
local function onItem(itemKey, how)
  if type(itemKey) ~= "table" then return end
  local job, c, d = inflight, cur, getDB()
  if not (job and c and job.itemKey.itemID == itemKey.itemID) then return end -- not ours
  local p0 = debugprofilestop()
  c.st.net = c.st.net + GetTime() - (job.sent or GetTime())
  -- db.liveDiag.answers: item ID | how (event, added, poll; - none) | seconds
  if #c.st.answers < 12 then c.st.answers[#c.st.answers + 1] = string.format("%d|%s|%.1f", itemKey.itemID, how or "?", GetTime() - (job.sent or GetTime())) end
  local fresh = d and readItem(itemKey)
  local found = 0 -- deals of the answer
  if fresh then
    d.sfxNameBy = type(d.sfxNameBy) == "table" and d.sfxNameBy or {}
    local taught = false
    for key in pairs(fresh) do
      if learnName(d.sfxNameBy, itemKey, NS.SuffixName and NS.SuffixName(key)) then taught = true end
    end
    local minProfit, minRoi, maxPrice = rules()
    for key, f in pairs(fresh) do
      local v, how, conf, info = NS.Value(key, f.id, f.name, f.quality, f.tex)
      local capped
      v, capped = capValue(key, v)
      local blocked = NS.BuyBlocked and NS.BuyBlocked(key) -- (10.12.2026, Rule.lua: held copies that ran out)
      -- (12.12.2026, Rule.lua NS.SlowProfit: a key that seldom sells must leave more - slow: a deal but for that)
      local need, roi = NS.SlowProfit and NS.SlowProfit(key, minProfit) or minProfit, roiFor(minRoi, conf)
      local res = v and not blocked and judge(f.all, v, need, roi, maxCopies(info), key, info, f.id, maxPrice)
      local slow = v and not blocked and not res and need > minProfit
        and judge(f.all, v, minProfit, roi, maxCopies(info), key, info, f.id, maxPrice)
      -- (the rule off - PRM.SLOW_ON: "S" a deal it would have turned down)
      local would = res and NS.SlowNeed and NS.SlowNeed(key, minProfit) > need
        and not judge(f.all, v, NS.SlowNeed(key, minProfit), roi, maxCopies(info), key, info, f.id, maxPrice)
      if v and NS.ShadowAuction then
        NS.ShadowAuction(key, f.all, v, conf, minProfit, would and "S" or res and "1" or blocked and "b" or slow and "s" or "0")
      end
      if res then found = found + 1; f.rowKey, f.page, res.capped = job.itemKey, job.page, capped or nil; addDeal(key, f, v, how, res, conf, info) end -- rowKey: as the search list had it
    end
    if taught then resolveWaiting(d) end
    -- turned down: not looked up again while its row is the same (SAME_FOR)
    rejected[ikText(job.itemKey)] = found == 0 and job.qty and { price = job.price, qty = job.qty, t = GetTime(), gen = ruleGen() } or nil
  end
  c.st.got, c.checked = c.st.got + 1, c.checked + 1
  inflight = nil
  updateUI()
  c.st.cpuJudge, c.readyAt = c.st.cpuJudge + debugprofilestop() - p0, GetTime()
  C_Timer.After(0.05, sendNext)
end
NS.ItemAnswer = onItem

-- the look-up was of a commodity: the game answers COMMODITY_SEARCH_RESULTS_UPDATED, never an item answer (11.12.2026,
-- "Agility: 1 unanswered" - the AH log 17:59, 18:22, 19:09: 10309:0:65, a row "of Agility" whose item info had not come,
-- so not known as one; 3 s each). The answer taken, and the item kept (db.commodity): its rows skipped from then on
local function onCommodity(itemID)
  local job, c, d = inflight, cur, getDB()
  if not (job and type(itemID) == "number" and job.itemKey.itemID == itemID) then return end -- not ours
  if d then
    if type(d.commodity) ~= "table" then d.commodity = {} end
    d.commodity[itemID] = true
  end
  inflight = nil
  if c then
    c.st.net = c.st.net + GetTime() - (job.sent or GetTime())
    if #c.st.answers < 12 then c.st.answers[#c.st.answers + 1] = string.format("%d|commodity|%.1f", itemID, GetTime() - (job.sent or GetTime())) end
    c.st.got, c.checked, c.readyAt = c.st.got + 1, c.checked + 1, GetTime()
  end
  updateUI()
  C_Timer.After(0.05, sendNext)
end

-- Min profit / Min ROI / Max price changed: the deals not bought from yet, judged again with what their search found
NS.Rejudge = function()
  local minProfit, minRoi, maxPrice = rules()
  for i = #deals, 1, -1 do
    local r = deals[i]
    if not r.bought then
      local res = r.all and judge(r.all, r.worth, minProfit, roiFor(minRoi, r.conf), maxCopies(r.info), r.key, r.info,
        r.itemKey and r.itemKey.itemID, maxPrice)
      if res then
        for k, x in pairs(res) do r[k] = x end
      else
        table.remove(deals, i)
        if cur and i <= cur.at then cur.at = cur.at - 1 end
      end
    end
  end
end

-- the bar: the status line, the suffix menu, Sweep
NS.BuildSearchBar = function(win, page, buyX, buyW)
  -- under the rules (AHDeals.lua): the status line on the left; on the right the menu (a click on a suffix searches it), Stop and Sweep above
  -- the Buy buttons (8.12.2026: the menu by the Sweep buttons, the owner: "the suffixes nearer the search")
  -- named, for a macro: "/click AHDealsGo" (it does something only while the Deals page shows)
  local sweepBtn = CreateFrame("Button", "AHDealsGo", page, "UIPanelButtonTemplate")
  sweepBtn:SetSize(buyW or 112, 24); sweepBtn:SetPoint("TOPLEFT", page, "TOPLEFT", buyX or 478, -56); sweepBtn:SetText("Sweep")
  sweepBtn:SetScript("OnClick", function()
    if not page:IsVisible() then return end
    if NS.MainClick then NS.MainClick() elseif not chain then startSweep() end
  end)
  -- the mouse on it while it buys: the sweep's queries wait (busy)
  sweepBtn:HookScript("OnEnter", function() NS.buyHover = GetTime() end)
  sweepBtn:HookScript("OnLeave", function() NS.buyHover = nil end)
  -- Stop, left of it ("/click AHDealsStop"; Sweep all before 19.12.2026 - the two ticks by the rules say how it sweeps)
  local allBtn = CreateFrame("Button", "AHDealsStop", page, "UIPanelButtonTemplate")
  allBtn:SetSize(76, 24); allBtn:SetPoint("RIGHT", sweepBtn, "LEFT", -6, 0); allBtn:SetText("Stop")
  allBtn:SetScript("OnClick", function() if chain then NS.StopSweep() end end)
  local pick = CreateFrame("Button", nil, page, "UIPanelButtonTemplate")
  pick:SetSize(140, 24); pick:SetPoint("RIGHT", allBtn, "LEFT", -6, 0)
  pick:HookScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_TOP")
    GameTooltip:AddLine("The suffix searched next", 1, 0.82, 0)
    GameTooltip:AddLine("Click: every suffix - tick the ones Sweep searches, click a name to search it now.", 1, 1, 1, true)
    GameTooltip:Show()
  end)
  pick:HookScript("OnLeave", function() GameTooltip:Hide() end)
  local arrow = pick:CreateTexture(nil, "OVERLAY")
  arrow:SetSize(16, 16); arrow:SetPoint("RIGHT", -6, 0); arrow:SetTexture("Interface\\ChatFrame\\UI-ChatIcon-ScrollDown-Up")
  local status = page:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  status:SetPoint("LEFT", page, "TOPLEFT", 10, -68); status:SetPoint("RIGHT", pick, "LEFT", -8, 0)
  status:SetJustifyH("LEFT"); status:SetWordWrap(false) -- one line
  -- the menu: every suffix, ticked = searched in turn, a click on a name = search it next (under the Sweep buttons,
  -- growing to the left)
  local panel = CreateFrame("Frame", nil, page)
  panel:SetFrameStrata("DIALOG"); panel:EnableMouse(true); panel:Hide(); panel:SetClampedToScreen(true)
  panel:SetPoint("TOPRIGHT", sweepBtn, "BOTTOMRIGHT", 0, -2)
  local edge = panel:CreateTexture(nil, "BACKGROUND", nil, -1)
  edge:SetColorTexture(0.45, 0.38, 0.2, 1); edge:SetPoint("TOPLEFT", -1, 1); edge:SetPoint("BOTTOMRIGHT", 1, -1)
  local bg = panel:CreateTexture(nil, "BACKGROUND", nil, 0)
  bg:SetColorTexture(0.05, 0.05, 0.07, 0.98); bg:SetAllPoints()
  local hint = panel:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  hint:SetPoint("TOPLEFT", 10, -8)
  hint:SetText("Click a suffix to search it now; Sweep searches the ticked ones (Segment: the boxes, those of a suffix not ticked left out). By each: deals found, time since the last.")
  panel.entries = {}
  pick:SetScript("OnClick", function()
    if panel:IsShown() then panel:Hide() else panel:Show(); fillPanel() end
  end)
  page:HookScript("OnHide", function() panel:Hide() end)
  ui = { pick = pick, sweep = sweepBtn, all = allBtn, status = status, page = page, panel = panel }
  updateUI()
end

-- a query as sent, short (searchTimes' last field): "lv min-max f filters c categories s sorts" - "/" between values
local function qList(t, f)
  if type(t) ~= "table" then return tostring(t) end
  local out = {}
  for _, v in ipairs(t) do out[#out + 1] = f and f(v) or tostring(v) end
  return table.concat(out, "/")
end
local function qText(q)
  return string.format("lv %s-%s f %s c %d s %s", tostring(q.minLevel), tostring(q.maxLevel), qList(q.filters),
    type(q.itemClassFilters) == "table" and #q.itemClassFilters or -1,
    qList(q.sorts, function(s) return type(s) == "table" and tostring(s.sortOrder) .. (s.reverseSort and "r" or "") or tostring(s) end))
end

-- the text of every search sent (the auction house's own search box, ours): a new search starts with it
if hooksecurefunc and A and A.SendBrowseQuery then
  hooksecurefunc(A, "SendBrowseQuery", function(q)
    NS.KeysAsked = nil
    if NS.FilterTesting then return end -- (FilterTest.lua's queries: not a search, not the window's filters)
    -- (each suffix search lets the game forget the auctions looked up before it: NS.BrowseGen - a deal's r.gen)
    NS.BrowseGen = (NS.BrowseGen or 0) + 1
    -- (the Buy buttons' tick / ? - AHDeals.lua NS.ReadyMark: the deals looked up before are not ready any more)
    if NS.Refresh then C_Timer.After(0, NS.Refresh) end
    asked = type(q) == "table" and type(q.searchString) == "string" and q.searchString:lower():match("^%s*(.-)%s*$") or ""
    if not direct and type(q) == "table" then uiQuery = q end -- (the window's: its filters, for a direct search)
    if cur and cur.state == "searching" and type(q) == "table" then local ok, s = pcall(qText, q); cur.st.q = ok and s or "?" end
  end)
  -- (25.12.2026: SearchForItemKeys - Sell.lua, AHLab's test - answers with the same event as a search: its rows are not one's)
  if A.SearchForItemKeys then hooksecurefunc(A, "SearchForItemKeys", function() NS.KeysAsked = true end) end
  -- a purchase (ours or the game's own window's): the game's query after it (busy, BID_SETTLE)
  for _, f in ipairs({ "PlaceBid", "ConfirmCommoditiesPurchase" }) do
    if A[f] then hooksecurefunc(A, f, function() NS.lastBidT = GetTime() end) end
  end
end

local ev = CreateFrame("Frame")
for _, e in ipairs({ "AUCTION_HOUSE_SHOW", "AUCTION_HOUSE_CLOSED", "AUCTION_HOUSE_BROWSE_RESULTS_UPDATED",
  "AUCTION_HOUSE_BROWSE_RESULTS_ADDED", "AUCTION_HOUSE_BROWSE_FAILURE", "ITEM_SEARCH_RESULTS_UPDATED", "ITEM_SEARCH_RESULTS_ADDED",
  "COMMODITY_SEARCH_RESULTS_UPDATED", "PLAYER_LOGIN" }) do
  pcall(ev.RegisterEvent, ev, e)
end
ev:SetScript("OnEvent", function(_, e, a1)
  if e == "PLAYER_LOGIN" then
    -- what earlier versions kept and nothing reads any more
    local d = getDB()
    if d then
      d.sfxAdd, d.sfxDrop, d.sfxKeys, d.liveOnly, d.live, d.liveSeen, d.liveLoaded = nil, nil, nil, nil, nil, nil, nil
      d.top, d.showLeft, d.sort = nil, nil, nil
      -- db.sfxFound starts from the searches kept (db.searchTimes); db.sfxRuns (the ticks that set themselves) goes
      d.sfxRuns = nil
      if type(d.sfxFound) ~= "table" then d.sfxW = 1 end
      if type(d.sfxFound) ~= "table" and type(d.searchTimes) == "table" then
        for _, l in ipairs(d.searchTimes) do
          local f = type(l) == "string" and { strsplit("|", l) } or {}
          local t, name, n = tonumber(f[1]), f[2], tonumber(f[9])
          if t and n and name and name:match("^of ") and (f[21] == nil or f[21] == "" or f[21] == "empty") then
            addRun(d, name, t, n, nil, (tonumber(f[10]) or 0) - (tonumber(f[19]) or 0))
          end
        end
        d.sfxW = 1
      end
      -- the sweep's weights (8.12.2026): their counts from the searches kept, once
      if d.sfxW ~= 1 and type(d.sfxFound) == "table" and type(d.searchTimes) == "table" then
        local last = {}
        for _, l in ipairs(d.searchTimes) do
          local f = type(l) == "string" and { strsplit("|", l) } or {}
          local t, name, n = tonumber(f[1]), f[2], tonumber(f[9])
          local r = name and d.sfxFound[name]
          if t and n and type(r) == "table" and (f[21] == nil or f[21] == "" or f[21] == "empty") then
            addGrowth(r, last[name] and t - last[name], n, (tonumber(f[10]) or 0) - (tonumber(f[19]) or 0))
            last[name] = t
          end
        end
        d.sfxW = 1
      end
    end
    return
  end
  A = A or C_AuctionHouse
  if not A then return end
  if e == "AUCTION_HOUSE_SHOW" then ahOpen = true; updateUI()
  elseif e == "AUCTION_HOUSE_CLOSED" then
    ahOpen, queue, inflight, chain = false, {}, nil, nil
    if running() then cur.state, cur.done, cur.failed = "done", date("%H:%M"), "closed"; timed(cur) end
    updateUI()
  else
    ahOpen = true -- these come only while it is open (also when it was open before a /reload)
    if e == "AUCTION_HOUSE_BROWSE_FAILURE" then
      asked = nil
      if cur and cur.state == "searching" then cur.state, cur.failed, cur.done = "done", "failure", date("%H:%M"); timed(cur); updateUI() end
    elseif e == "AUCTION_HOUSE_BROWSE_RESULTS_UPDATED" or e == "AUCTION_HOUSE_BROWSE_RESULTS_ADDED" then
      -- the rows judged the frame after the answer (10.12.2026, the AH log 11:22-11:41: the next query went 553 ms after
      -- an answer of 215 rows, ~605 ms after one of 500, 529 ms after a look-up - the game's throttle seems to start once
      -- the frame's work is done, and judging the rows took 33-125 ms; the look-ups wait a throttle cycle anyway)
      local fresh, t = e == "AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", GetTime()
      C_Timer.After(0.001, function() if ahOpen then onBrowse(fresh, t) end end)
    elseif e == "COMMODITY_SEARCH_RESULTS_UPDATED" then onCommodity(a1)
    else onItem(a1, e == "ITEM_SEARCH_RESULTS_ADDED" and "added" or "event") end
  end
end)

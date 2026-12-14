local ADDON, NS = ...

-- AHDeals: finds deals in searches of the auction house for a suffix ("of the Beast" ...: Search.lua) against a price
-- list - what each item sells for by the model below. The model learns from Blizzard's full auction house scan
-- (C_AuctionHouse.ReplicateItems, once every 15 minutes for all addons together - a scan started by another addon is
-- read along): the scan is price data only, its own deals (analyze) are not listed any more.
--
-- The model, per item (random bonuses like "of the Tiger" each on their own). Auctions sorted by buyout per unit:
-- p1 <= p2 <= ... with quantities q. A flip = buying the k cheapest auctions (Q units for the cost C) and listing
-- them again just under the next price s = p[k+1] - the only price that sells at once, as everything cheaper is gone.
--   profit(k) = Q * s * 0.95 - C          (5 % auction house cut)        ROI(k) = profit / C
-- A cut k counts when
--   * profit(k) >= "Min profit" and ROI(k) >= "Min ROI %" (the boxes under the list; 100 % = the money doubles)
--   * the price s is carried by a market: within s .. 2s there are at least 3 auctions, of more than one seller,
--     with at least 3 x the units bought (so the flip is a small part of what is listed around the sell price)
--   * s is at most 1.25 x the usual price of earlier scans, when there is one (a market listed high as bait)
-- Without such a market (a single auction of an item) the usual price of earlier scans is the sell price: the up to
-- 3 cheapest auctions count when they are that far below it. Not when that price came from one
-- or two auctions and is still asked now: an auction that is still there has not sold at its price.
-- Items with a random suffix ("of the Tiger") are measured against the base price of their kind (cloth, leather,
-- cloak ...) and required level with a plain suffix; the suffix index says how many times that a suffix goes for.
-- Suffixes below db.minSuffix (1.2, no box) are left out. What an item is worth comes from the sales seen between two scans
-- (auctions gone before their time was up), else from the asking prices; sell prices are cut at 1.25 x that, and a
-- wanted suffix priced like a plain one counts as a deal even as a single auction.
-- Of the cuts that count, the one with the highest profit is taken: a thin step in between (1 auction at 60s
-- between deals at 20s and a market at 1g) is bought too when that pays more.

-- LOAD_MAX: seconds to wait for item data while reading a scan (6 s lost a fifth of the items, 1.12.2026)
local AH_CUT, COOLDOWN, BATCH, WAIT, LOAD_MAX = 0.05, 900, 1000, 60, 12
local HIST_EVERY, HIST_KEEP, HIST_MAX_AGE, TARGET_AGE = 4 * 3600, 7, 30, 86400
-- suffixes: base prices, indexes and what they are worth (see the analysis below)
local SFX_ITEMS, PLAIN_MAX = 8, 1.15
local BASE_WINDOWS, BASE_MIN, ITEM_F = { 2, 5 }, 6, { 0.7, 1.4 }
-- sales: followed between scans up to 12 hours apart, for items with up to 60 auctions; used for 14 days
local TRACK_MAX, TRACK_N, MIN_LEFT_UNKNOWN, SOLD_KEEP, SOLD_DAYS, SOLD_MIN = 12 * 3600, 60, 1800, 40, 14, 4
-- every scan goes to the archive outside the game (tools/archive.py): kept until it has been on disk this long, at
-- most this many waiting
local ARCHIVE_GRACE, PENDING_MAX = 120, 8
-- how fast things sell (see "how fast things sell" below): auctions of 8 hours (the game offers 2, 8 and 24), the
-- chance within 24 hours; the top list: the 20 best by expected profit with a chance of 25 % and more.
-- SELL_Q: a price of earlier scans is sold at 90 % of it (30.11.2026: own auctions under the usual price sold 73-78 %,
-- those up to 25 % over it 22 %); HIST_CAP and WORTH_CAP 1: never more than that usual price / what it is worth
local POST_HOURS, SELL_HOURS = 8, 24
-- cheap substitutes (see below); STALE_AFTER: a cheap auction still there after 2 hours is no deal
-- LIKE / EQ_K: another item competes when it is worth 80 % of ours or more; the sell price is cut when 5 of them are
-- cheaper for what they are (with 2 almost no deal was left, 1.12.2026: in 8 levels there are nearly always two cheap
-- ones - mostly deals themselves, soon bought)
-- SUB_DOWN: an item up to 5 levels lower is worn by the same buyers too
-- EQ_K 10: our own buys (1.12.2026) - with 4, 10 of 36 that sold were left out and 16 of 24 that did not sell caught;
-- with 10, 6 and the same 16 (a few cheaper ones do not stop a sale, a flood does)
-- VENDOR_X: an item is only worth the auction house when it brings 1.5 x what a vendor pays (after the cut);
-- PROFILE: an alternative must have about the same stats as ours (their mix alike from 0.8 on, 1 = the same mix):
-- players look for a kind of item - a Tiger next to a Bear of the same worth is no competition (1.12.2026: without
-- this, 57 of 96 deals were left out, most of them the dearer suffixes)
-- PROFILE_BETTER, BETTER: a less alike mix (from 0.6) competes too when it is worth 1.1 x ours or more to our buyers
-- VENDOR_ROI: a vendor deal must bring half its price again or more (1.12.2026: 1s 31c on 45s was not worth it)
-- PRM: the algorithm's parameters (the comments above tell what each does and why it has its value). These are the
-- defaults; the model overrides them (AHDealsMarket.params in Market.lua, written by tools/market.py from
-- tools/params.py), so what changes them is decided outside the game, from the backtests (2.12.2026)
local PRM = {
  MIN_NORMAL = 3, BAND = 2, DEPTH = 3, HIST_CAP = 1, HIST_STILL = 0.8, HIST_LISTINGS = 3, -- finding deals
  SFX_POP = 1.5, SFX_SAFE = 0.7, SFX_SAFE_SOLD = 0.85, WORTH_CAP = 1, SELL_Q = 0.9, -- what they sell for
  SUB_LEVELS = 2, SUB_MAX = 5, STALE_AFTER = 2 * 3600, LIKE = 0.8, EQ_K = 10, SUB_DOWN = 5, -- the rules
  OUTLIER = 0.7, PROFILE = 0.8, PROFILE_BETTER = 0.6, BETTER = 1.1, VENDOR_X = 1.5, VENDOR_ROI = 0.5,
  SELL_GUARD = 0.7, TOP_N = 20, MIN_SELL = 0.25, -- selling, the top list
  -- the price list's sources and how sure it is (valueOf, 3.12.2026)
  W_OWN = 1, W_OWNE = 0.5, F_OWNE = 0.85, W_API = 0.5, F_API = 0.95, W_SOLD = 0.3, W_HIST = 0.2, W_PRIOR = 0.5,
  W_UNSOLD = 0.3, F_UNSOLD = 0.85, W_ALT = 0.5, F_ALT = 1.5, QTY_PER_SALE = 1,
  -- ours that ran out in a row (NS.OwnRun, 12.12.2026). OWN_RUN: from that many rounds on, a key that ran out under
  -- OWN_CAP sells for F_OWNE x the lowest price of them at most (valueOf; a dearer one keeps its price - our 950 posts
  -- after one that ran out: a lower price sold 73 % against 64 % and brought less, it only saves posts, cheaply under
  -- 1 g). One more post after r rounds sells with RUN_P x RUN_Q ^ r (those posts: 70 / 58 / 49 / 41 % after 1 / 2 / 3 /
  -- 4 and more), else it loses its deposit, DEP_X x the vendor price (24 h): when that brings less over the vendor than
  -- the post's time is worth (TIME_GOLD x POST_SEC, below), "sell to a vendor" (NS.SellPlan). Replayed on 29.11-12.12
  -- at 10 s and at 20 s: 128 and 342 posts a week fewer for 13 and 43 g a week.
  -- (The same day's first try, VENDOR_X + 0.25 x rounds, sent 112 units to the vendor of which 102 then sold.)
  OWN_RUN = 2, OWN_CAP = 10000, RUN_P = 0.82, RUN_Q = 0.85, DEP_X = 0.6,
  -- what our time is worth (12.12.2026, measured on the log of 8-12.12; Rule.lua NS.SlowProfit has the whole of it): a
  -- second of play earns TIME_GOLD copper, a purchase takes BUY_SEC of them and a post POST_SEC. A unit of a key whose
  -- auctions sell to a share takes 1 / (SHARE_Q0 + SHARE_Q1 x share) posts and makes SHARE_R0 + SHARE_R1 x share of
  -- the profit planned.
  -- SLOW_ON: 1 the buy rule of Rule.lua NS.SlowProfit decides, 0 it is logged only (12.12.2026: 0 until tried)
  SLOW_ON = 0,
  TIME_GOLD = 700, BUY_SEC = 2.5, POST_SEC = 2, SHARE_Q0 = 0.48, SHARE_Q1 = 0.72, SHARE_R0 = 0.45, SHARE_R1 = 1,
  -- valueOf: the shared price list (Base.lua, for those without Prices.lua) - W_BASE x (1 + the sales behind it, at most
  -- BASE_MAXN): one with no sale behind it weighs as the suffix model, one with 4 or more as 5 API sales
  W_BASE = 0.5, BASE_MAXN = 4,
  W_FAM = 0.25, FAM_MAXW = 4, -- valueOf: the item's sales with its other suffixes (Prices.lua) - per sale, and at most
  HALF_OWN = 14, HALF_API = 7, HALF_SOLD = 7, HALF_HIST = 3,
  LOW_ROI = 1.5,
  -- the sell model (the private sellmodel.py): the chance an auction sells before it runs out, by the sales seen, the other
  -- copies out, the API's spread, the price against the value and against the cheapest other, the duration and the
  -- market's pace in its hours (3.12.2026: fit on 34 549 single suffix items after a cut, its DEFAULT;
  -- AHDealsPrices.sell, fit again by the private pricing.py as the data grows, comes first)
  SELL_B = { 0.10, 0.82, -0.53, 0.07, -2.22, 0.79, -0.58, -0.02, -1.4, 0.8, 1.0 },
  -- the Sell page's price and duration (NS.BestPost): the most expected - 95 % of the price, less the deposits of the
  -- posts that run out (posted again each time) and SELL_TEMPO of the price per day until it sells (a little lower
  -- for a faster sale); one that ran out goes up again at the next round of posting, SELL_GAP hours on at the soonest
  SELL_TEMPO = 0.1, SELL_GAP = 8,
  -- the price trial (NS.TrialPick): the prices of a first post, x its worth (1: the plain price; { 1 }: off); what a unit
  -- brings when that post runs out, x its worth (tools/selltest.py, Market.lua); at least this share for each price;
  -- the days of the log it learns from; its prior: posts' worth, and how the sold share falls with the price (logit per
  -- log of the price over the worth - 5.12.2026: our own posts, 1.0 / 1.1 / 1.2 x sold 65 / 45 / 33 %)
  SELL_ARMS = { 1, 1.1, 1.2, 1.35 }, SELL_FALL = 0.6, SELL_EXPLORE = 0.05, SELL_WINDOW = 7, SELL_PRIOR_N = 8,
  SELL_SLOPE = 7.5, SELL_QBASE = 0.67,
  -- the first post where nothing cheaper sits close (none out, or the cheapest other 1.3 x its worth and more): at
  -- SELL_LIFT x its worth, under the cheapest (6.12.2026, the price trial's first posts: 1.2 x and 1.35 x brought 0.99 -
  -- 1.01 x the worth against 0.85 at 1.0 x, sold 66-83 %; with the cheapest other 1.1-1.3 x no gain seen). 1: off
  SELL_LIFT = 1.2,
  -- the next post of a key from our last (NS.SellPlan, 14.12.2026 - the owner: "unsold back: lower the price, sold: raise
  -- it next time"): sold -> at least STEP_UP over its price, ran out -> at most STEP_DOWN under it; STEP_MAX x its worth
  -- at most. Measured on 10 872 of our posts (3-13.12), the next post of the same key within 3 days: after a sale, the
  -- same price sold 82 %, 8 % and more over it 81 % (revenue a post 0.83 -> 1.06 x the last price); after a return, the
  -- same price sold 37 %, 8 % and more under it 64 %. The steps settle where q x up = (1 - q) x down: 60 % sold a post.
  -- (STEP_MAX 1.25 since 15.12.2026, was 1.4: a step up from a SELL_LIFT post went to 1.3-1.4 x; posts over 1.23 x
  -- sold 63-67 % and brought 0.86 x the worth a post, against 78 % and 0.93 x at 1.2 x - 137 posts)
  STEP_UP = 0.08, STEP_DOWN = 0.12, STEP_MAX = 1.25,
  -- VALUE_X: the price list x this is what things sell for (the private sellmodel.py fits it on the market's sales against
  -- the price list before them, Prices.lua params - 5.12.2026: 1.12); NS.Value gives it so, db.values keeps it without
  VALUE_X = 1,
  OUT_D = math.log(3), -- valueOf: how far (log) from the rest an observation weighs half
}
-- The shared price list (Base.lua, from the GitHub release - 6.12.2026): the owner's price list and the parameters fitted
-- outside the game, for those without the private tools. Without Prices.lua its parameters stand in for Prices.lua's
-- (the sell model, the pace by hour, VALUE_X by segment, the sweep's scores); its values are a source in valueOf.
if type(AHDealsPrices) ~= "table" and type(AHDealsBase) == "table" then
  local B = AHDealsBase
  AHDealsPrices = { t = B.t, params = B.params, sell = B.sell, hours = B.hours, vx = B.vx, sweep = B.sweep, sfx2 = B.sfx2,
    shared = true }
end
-- set from outside: Market.lua's params (tools/params.py), then Prices.lua's (the private pricing.py: the factors of the
-- price list fitted to what sold - 5.12.2026), then Learned.lua's (the private flipsim.py: what our time is worth, how
-- often a post sells after each round, the deposit - learnt from our own flips at each price-list build, each only
-- when its simulation did no worse than the default - 12.12.2026)
for _, src in ipairs({ AHDealsMarket or false, AHDealsPrices or false, AHDealsLearned or false }) do
  local M = type(src) == "table" and type(src.params) == "table" and src.params or {}
  for k, v in pairs(M) do
    if type(PRM[k]) == "number" and type(v) == "number" then PRM[k] = v end
  end
end
NS.P = PRM
NS.VENDOR_X = PRM.VENDOR_X
local ROWS, ROW_H, WIDTH = 16, 20, 600 -- (600: the Sell page's width; the list kept narrow, 3.12.2026)

local db
local groups, results = nil, {}
local scanAt -- when the scan in groups was made
local state, progress, token, lastDone = "idle", 0, 0, -100
local ahOpen, offset = false, 0
local win, openBtn
local refresh, setStatus
-- The analysis of a scan runs a part each frame (5.12.2026: 5 s of analysis and 0.8 s of saving in one frame froze the
-- game): a coroutine (ana.co) whose loops call step(), which hands the frame back once ana.ms of it are spent.
-- ana.start (below analyze) runs one; outside it step() does nothing.
local ana = { ms = 15, work = 0, frames = 0, clock = 0 }
local function step()
  if ana.co and debugprofilestop() - ana.clock > ana.ms and coroutine.running() == ana.co then coroutine.yield() end
end

local function msg(s) print("|cff33ff99AHDeals:|r " .. s) end

local function money(c)
  c = math.floor(c + 0.5)
  local g, s, k = math.floor(c / 10000), math.floor(c / 100) % 100, c % 100
  if g > 0 then return string.format("|cffffd700%dg|r |cffc7c7cf%02ds|r", g, s) end
  if s > 0 then return string.format("|cffc7c7cf%ds|r |cffeda55f%02dc|r", s, k) end
  return string.format("|cffeda55f%dc|r", k)
end

-- money without the coin colors (the color tells something else there), and the color of how sure a price is
local function moneyPlain(c)
  c = math.floor(c + 0.5)
  local g, s, k = math.floor(c / 10000), math.floor(c / 100) % 100, c % 100
  if g > 0 then return string.format("%dg %02ds", g, s) end
  if s > 0 then return string.format("%ds %02dc", s, k) end
  return string.format("%dc", k)
end

local function realmKey()
  local r = (GetNormalizedRealmName and GetNormalizedRealmName()) or (GetRealmName and GetRealmName()) or ""
  return (r ~= "" and r or "?") .. "-" .. ((UnitFactionGroup and UnitFactionGroup("player")) or "?")
end
NS.RealmKey = realmKey

local function cooldownLeft()
  local last = db.lastScan or 0
  if type(OneForAllDB) == "table" and type(OneForAllDB.ahScanLast) == "number" and OneForAllDB.ahScanLast > last then
    last = OneForAllDB.ahScanLast
  end
  return math.max(0, COOLDOWN - (time() - last))
end

-- one key per variant: item ID + random suffix + bonus IDs
-- item:ID:enchant:gem1:gem2:gem3:gem4:suffix:unique:level:spec:modifiers:context:numBonus:bonus1:...
-- (the links seen last kept with their key: a scan reads 321k auctions of 30k variants, 5.12.2026)
local vkCache, vkN = {}, 0
local function variantKey(link)
  if type(link) ~= "string" then return nil end
  local known = vkCache[link]
  if known ~= nil then return known or nil end
  local s = link:match("item:([%-%d:]+)")
  local key
  if s then
    local f, n = {}, 0
    for v in (s .. ":"):gmatch("([^:]*):") do n = n + 1; f[n] = v end
    if tonumber(f[1]) then
      key = f[1] .. ":" .. (f[7] or "")
      for i = 1, tonumber(f[13]) or 0 do key = key .. ":" .. (f[13 + i] or "") end
    end
  end
  if vkN >= 40000 then vkCache, vkN = {}, 0 end
  vkCache[link], vkN = key or false, vkN + 1
  return key
end
NS.VariantKey = variantKey

-- analysis ----------------------------------------------------------------------------------------------------------
-- The price history: db.hist[realm][key] = { t = day last seen, a = the most auctions seen at once, the usual price of
-- up to 7 earlier scans }. One value per scan (at most one every 4 hours): the price of the unit a quarter up the
-- list - the cheapest quarter (deals, a single low auction) is left out, a single auction counts with its own price.
-- The usual price of earlier scans = the median of those values (the lower one of two), nil when older than 30 days
-- drop: without the last price (the scan itself, when it is looked at again after /reload)
local function histValue(h, today, drop)
  if type(h) ~= "table" or today - (h.t or 0) > HIST_MAX_AGE then return nil end
  local n = #h - (drop and 1 or 0)
  if n == 0 then return nil end
  local s = {}
  for i = 1, n do s[i] = h[i] end
  table.sort(s)
  -- the lower quartile: the median was too high in a fifth of the cases, this in a tenth (30.11.2026). Seldom listed
  -- ones too (from 3.12.2026; the median before): against how 18 961 auctions went after it, the lower quartile ranked
  -- better - their asking prices are one seller's wish (Imposing Vest of the Monkey: 80g and 50g a day, sold at 7g70)
  return s[math.max(1, math.floor((n + 2) / 4))], n, today - h.t
end

local function lowerMedian(t) table.sort(t); return t[math.floor((#t + 1) / 2)] end

-- the random suffix of an item as text ("of the Tiger"), nil for items without one
-- db.sfxNames[suffix ID] = "of the Bandit": learned here, for an item whose name the game has not loaded yet (taken
-- from its link early, 2.12.2026)
local function suffixOf(key, g)
  local variant = key:match("^%d+:(.*)$")
  if not variant or variant == "" or variant == "0" then return nil end
  local sid = key:match("^%d+::(%d+)")
  local names = type(db.sfxNames) == "table" and db.sfxNames or nil
  if type(g.name) ~= "string" or g.name == "" then return sid and names and names[sid] or nil end
  local base = C_Item and C_Item.GetItemNameByID and C_Item.GetItemNameByID(g.id)
  local sfx
  if type(base) == "string" and #base > 0 and #base < #g.name and g.name:sub(1, #base) == base then
    sfx = (g.name:sub(#base + 1):gsub("^%s+", ""))
  else sfx = g.name:match("^.+ (of .+)$") end
  if sfx and sid and names and not names[sid] then names[sid] = sfx end
  return sfx
end

-- What a suffix is worth depends on who can wear the item and where: "of the Bandit" on leather is not "of the Bandit"
-- on cloth, a chest piece is not a bracer, a dagger is not a mace, and mail and plate find other buyers from level 40
-- on. So the suffixes are measured per segment: the kind of the item (cloth, leather, mail, plate, cloak, shield,
-- jewelry; weapons: 1h, 2h, ranged, staff, wand), its slot or weapon type (head, wrist ... ring, trinket ... dagger,
-- mace, bow ...) and its required level in the steps below 20, 20-29, 30-39, 40-49, 50 and up.
local ARMOR = { [1] = "cloth", [2] = "leather", [3] = "mail", [4] = "plate" }
local ARMOR_KIND = { cloth = true, leather = true, mail = true, plate = true }
local SLOT = {
  INVTYPE_HEAD = "head", INVTYPE_SHOULDER = "shoulder", INVTYPE_CHEST = "chest", INVTYPE_ROBE = "chest",
  INVTYPE_WAIST = "waist", INVTYPE_LEGS = "legs", INVTYPE_FEET = "feet", INVTYPE_WRIST = "wrist", INVTYPE_HAND = "hands",
  INVTYPE_NECK = "neck", INVTYPE_FINGER = "ring", INVTYPE_TRINKET = "trinket", INVTYPE_HOLDABLE = "off-hand",
  INVTYPE_BODY = "shirt",
}
local JEWELRY = { neck = true, ring = true, trinket = true, ["off-hand"] = true, shirt = true }
local WEAPON = { [0] = "axe", [1] = "axe", [2] = "bow", [3] = "gun", [4] = "mace", [5] = "mace", [6] = "polearm",
  [7] = "sword", [8] = "sword", [13] = "fist", [15] = "dagger", [16] = "thrown", [18] = "crossbow" }
local RANGED = { INVTYPE_RANGED = true, INVTYPE_RANGEDRIGHT = true, INVTYPE_THROWN = true }
local metaCache = {}
-- the kind of an item, its required level, what a vendor pays for it and its slot (nil for kinds with one slot:
-- cloak, shield, staff, wand), from the game's item data (nil while the game does not know it)
local function itemMeta(id)
  local m = metaCache[id]
  if m then return m[1], m[2], m[3], m[4], m[5] end
  local kind, level, sell, name, slot, quality
  local instant = (C_Item and C_Item.GetItemInfoInstant) or GetItemInfoInstant
  if instant then
    local _, _, _, loc, _, class, sub = instant(id)
    if class == 4 then
      if loc == "INVTYPE_CLOAK" then kind = "cloak"
      elseif loc == "INVTYPE_SHIELD" or sub == 6 then kind = "shield"
      else
        slot = SLOT[loc]
        kind = (slot and JEWELRY[slot] and "jewelry") or ARMOR[sub] or "jewelry"
      end
    elseif class == 2 then
      if sub == 19 then kind = "wand"
      elseif sub == 10 then kind = "staff"
      elseif RANGED[loc] then kind, slot = "ranged", WEAPON[sub]
      else kind, slot = loc == "INVTYPE_2HWEAPON" and "2h" or "1h", WEAPON[sub] end
    end
  end
  local info = (C_Item and C_Item.GetItemInfo) or GetItemInfo
  if info then
    local r = { info(id) }
    name, quality, level, sell = r[1], tonumber(r[3]), tonumber(r[5]), tonumber(r[11])
  end
  if level and level <= 0 then level = nil end
  if name then
    metaCache[id] = { kind, level, sell, slot, quality }
    -- what a vendor pays, kept for the tools (db.vendor[item id] - ahdata.py: the floor under an item's price, 3.12.2026)
    if db and sell and sell > 0 then
      if type(db.vendor) ~= "table" then db.vendor = {} end
      db.vendor[id] = sell
    end
  end
  return kind, level, sell, slot, quality
end
NS.ItemMeta = itemMeta -- Stats.lua: the profit by item type and level
-- the type shown in the list ("Ring", "Plate Head", "1h Sword", "Trade Goods") and its place when sorted by type
local TYPE_ORDER = { neck = 1, ring = 2, trinket = 3, cloak = 4, plate = 5, mail = 6, leather = 7, cloth = 8, shield = 9,
  ["off-hand"] = 10, shirt = 11, ["1h"] = 12, ["2h"] = 13, ranged = 14, staff = 15, wand = 16 }
local TYPE_NAME = { neck = "Amulet", ring = "Ring", trinket = "Trinket", ["off-hand"] = "Off-hand", shirt = "Shirt",
  cloak = "Cloak", shield = "Shield", staff = "Staff", wand = "Wand", ranged = "Ranged" }
local function capital(s) return s and (s:sub(1, 1):upper() .. s:sub(2)) or "" end
local function itemType(g)
  local kind, slot = g.kind, g.slot
  if kind == "jewelry" then return TYPE_NAME[slot] or "Jewelry", TYPE_ORDER[slot] or 11
  elseif ARMOR_KIND[kind] then return capital(kind) .. (slot and (" " .. capital(slot)) or ""), TYPE_ORDER[kind]
  elseif kind == "1h" or kind == "2h" then return kind .. (slot and (" " .. capital(slot)) or ""), TYPE_ORDER[kind]
  elseif kind == "ranged" then return slot and capital(slot) or "Ranged", TYPE_ORDER.ranged
  elseif kind then return TYPE_NAME[kind] or capital(kind), TYPE_ORDER[kind] or 17 end
  local instant = (C_Item and C_Item.GetItemInfoInstant) or GetItemInfoInstant
  local name = instant and select(2, instant(g.id))
  return type(name) == "string" and name or "Other", 18
end
-- the level band of a required level ("50-53"): the same everywhere - the suffix model, Market.lua's segments
-- (Turnover.lua), the price list's calibration (NS.ValueX) - and in the tools (tools/segments.py, keep LEVEL_BANDS the
-- same as its BANDS): a band where gear's price is within 1.6 x (5.12.2026: lvl 40 = 100 -> 50: 182, 53: 254, 56: 359,
-- 57: 518, 58: 968, 60: 1851; before, 1-19 / 20-29 / 30-39 / 40-49 / 50-60 here and 10 levels in Market.lua)
local LEVEL_BANDS = { { 1, 7 }, { 8, 13 }, { 14, 20 }, { 21, 27 }, { 28, 36 }, { 37, 49 }, { 50, 53 }, { 54, 56 },
  { 57, 57 }, { 58, 59 }, { 60, 60 } }
local function levelBand(level)
  level = tonumber(level)
  if not level or level <= 0 then return nil end
  for _, b in ipairs(LEVEL_BANDS) do
    if level <= b[2] then return b[1] .. "-" .. b[2] end
  end
  local b = LEVEL_BANDS[#LEVEL_BANDS]
  return b[1] .. "-" .. b[2]
end
NS.LevelBand = levelBand
-- the segments of an item, the narrowest first: "suffix|kind|slot|level band", leaving out slot, then level, then
-- kind: suffix + kind + slot + level, suffix + kind + slot, suffix + kind + level, suffix + kind, suffix + level, suffix
-- (one list per combination, shared: every caller only reads it - 5.12.2026, ~50k calls a scan)
local segCache = {}
local function segmentsOf(sfx, kind, slot, band)
  local ck = sfx .. "\1" .. tostring(kind) .. "\1" .. tostring(slot) .. "\1" .. tostring(band)
  local seg = segCache[ck]
  if seg then return seg end
  seg = {}
  local function add(k, sl, b) seg[#seg + 1] = sfx .. "|" .. (k or "") .. "|" .. (sl or "") .. "|" .. (b or "") end
  if kind and slot and band then add(kind, slot, band) end
  if kind and slot then add(kind, slot, nil) end
  if kind and band then add(kind, nil, band) end
  if kind then add(kind, nil, nil) end
  if band then add(nil, nil, band) end
  add(nil, nil, nil)
  segCache[ck] = seg
  return seg
end
-- what a kind of item and its slot is pooled by for the base price: kind + slot, else kind (shared lists, read only)
local poolCache = {}
local function poolKeys(kind, slot)
  kind = kind or "?"
  local ck = slot and (kind .. "|" .. slot) or kind
  local p = poolCache[ck]
  if not p then
    p = slot and { kind .. "|" .. slot, kind } or { kind }
    poolCache[ck] = p
  end
  return p
end

-- The base price: what an item of a kind, slot and required level goes for with a plain suffix ("of the Whale", "of
-- Stamina" ...) - the median over the items of that kind and slot within 2 levels (5 when there are fewer than 6;
-- the kind without the slot when there are still too few). A suffix
-- is plain on a kind when its items of that kind are listed at less than 1.15 x the base of all suffixes.
-- The suffix index = the price of an item against the base of its kind and level; per segment the median of that.
-- 1 = a plain suffix, 7 = seven times what the same kind of item at that level goes for with a plain suffix.
-- (29.11.2026: a level 37 cloak "of Healing" was to be sold for 15g because others asked that much; plain cloaks of
-- level 35-39 go for 0.65g, Healing cloaks there are asked at 7.9 x that = 5g.)
local function baseLookup(pool)
  local cache = {}
  return function(kind, level)
    if not level then return nil end
    local ck = kind .. "#" .. level
    local v = cache[ck]
    if v == nil then
      v = false
      local byLevel = pool[kind]
      if byLevel then
        for _, w in ipairs(BASE_WINDOWS) do
          local t = {}
          for l = level - w, level + w do
            local refs = byLevel[l]
            if refs then for _, r in ipairs(refs) do t[#t + 1] = r end end
          end
          if #t >= BASE_MIN then v = lowerMedian(t); break end
        end
      end
      cache[ck] = v
    end
    return v or nil
  end
end

-- sales ---------------------------------------------------------------------------------------------------------------
-- An auction of the last scan that is gone now, although it had more time left than has passed since, was bought
-- or taken down. The scan tells no sellers, so an auction taken down and listed again at another price cannot be
-- told from a sale: as many of the gone auctions as there are new ones of the same item count as listed again (the
-- dearest first - those are the ones undercut). Auctions bought by this character are left out too (db.buys, from
-- the purchase itself or from the mail it came with).
-- Only items sold one at a time with at most 60 auctions are followed (gear, recipes ...).
-- db.track[realm] = { t = time, tl1 = time left counted 1-4, items = { [key] = "kind/slot/level/suffix;0:price:band,..." } }
-- db.sales[realm] = { key = { [key] = list of prices }, seg = { [segment] = list of price / base } }
--   lists: { v = { values }, d = { days } }, the last 40, used for 14 days
--   (the price / base ratios to 4 decimals, 5.12.2026: 16 digits made a third of the saved file's sales)
-- (db.rates, how fast each family sold, was read by nothing since the market model - 5.12.2026: no longer kept; the
-- archived scans have what it was made of)
-- the least time left of each band, the game counting them 1-4 (short, medium, long, very long) or 0-3; auctions run
-- 2, 8 or 24 hours, so very long = more than 8 hours. Only very long auctions count (the others are mostly taken down
-- and listed again: 30.11.2026 the "sales" of all bands went for just what the rest asked)
local MIN_LEFT1 = { [1] = 0, [2] = 1800, [3] = 7200, [4] = 28800 }
local MIN_LEFT0 = { [0] = 0, [1] = 1800, [2] = 7200, [3] = 28800 }

local function addSale(store, k, v, today)
  local l = store[k]
  if not l then l = { v = {}, d = {} }; store[k] = l end
  l.v[#l.v + 1], l.d[#l.d + 1] = v, today
  while #l.v > SOLD_KEEP do table.remove(l.v, 1); table.remove(l.d, 1) end
end
local function saleValues(l, today)
  if type(l) ~= "table" or type(l.v) ~= "table" then return nil end
  local out = {}
  for i = 1, #l.v do
    if today - (l.d[i] or 0) <= SOLD_DAYS then out[#out + 1] = l.v[i] end
  end
  return #out > 0 and out or nil
end

-- the purchases of this character between the two scans: { [key] = { [price] = count } }
-- my own auctions still running, from the log (the scan tells no sellers - 1.12.2026: my own 70s auctions were read as
-- the market price): { [key] = { [price each, rounded] = count } }; one counts until its time is up (24 hours at most)
-- or its sold / expired mail came
local function myAuctions(rk, now)
  local open, out = {}, {}
  for _, e in ipairs(db.log[rk] or {}) do
    local kind, name = e[1], e[4]
    if kind == "P" and name then
      open[name] = open[name] or {}
      table.insert(open[name], e)
    elseif (kind == "S" or kind == "E" or kind == "C") and name and open[name] and #open[name] > 0 then
      table.remove(open[name], 1)
    end
  end
  for _, list in pairs(open) do
    for _, e in ipairs(list) do
      local hours = math.min(24, tonumber(e[7]) or 24)
      if e[3] and (tonumber(e[2]) or 0) + hours * 3600 > now then
        local m = out[e[3]] or {}
        out[e[3]] = m
        local pr = math.floor((tonumber(e[6]) or 0) + 0.5)
        m[pr] = (m[pr] or 0) + 1
      end
    end
  end
  return out
end

-- the same from the auction house itself (db.owned, read while it is open - see "own auctions" below), when it is
-- fresh: exact where the log only guesses (a post made outside AHDeals, two of a kind)
local function ownedAuctions(rk, now)
  local o = type(db.owned) == "table" and db.owned[rk]
  if not (o and type(o.list) == "table" and now - (o.t or 0) <= 1800) then return nil end -- read in the last 30 minutes
  local out = {}
  for _, v in pairs(o.list) do
    local key, qty, each, status = tostring(v):match("^([^|]*)|[^|]*|(%d+)|(%d+)|(%d+)|")
    if key and status == "0" then
      local m = out[key] or {}
      out[key] = m
      local pr = math.floor(tonumber(each) + 0.5)
      m[pr] = (m[pr] or 0) + tonumber(qty)
    end
  end
  return out
end

local function myBuys(rk, from, to)
  local out, fromMail = {}, {}
  local function add(t, key, price)
    t[key] = t[key] or {}
    t[key][price] = (t[key][price] or 0) + 1
  end
  for _, b in ipairs(db.buys[rk] or {}) do
    if b[3] >= from - 300 and b[3] <= to + 60 then add(out, b[1], math.floor(b[2] + 0.5)) end
  end
  -- a won auction comes by mail with 30 days to run; the mail log tells the price of all of it
  for _, e in ipairs(db.log[rk] or {}) do
    if e[1] == "B" and e[3] and e[9] and (e[5] or 1) == 1 then
      local at = e[9] - 30 * 86400
      if at >= from - 3600 and at <= to + 3600 then add(fromMail, e[3], math.floor((e[6] or 0) + 0.5)) end
    end
  end
  for key, prices in pairs(fromMail) do
    for price, n in pairs(prices) do
      out[key] = out[key] or {}
      out[key][price] = math.max(out[key][price] or 0, n)
    end
  end
  return out
end

-- compares the scan with the one before it: what was bought, and how long the auctions could be watched.
-- base(kind, slot, level) for the price ratios
local function detectSales(rk, base, now, today)
  local prev = db.track[rk]
  if type(prev) ~= "table" or type(prev.items) ~= "table" or not prev.t then return nil end
  local gap = now - prev.t
  if gap <= 0 or gap > TRACK_MAX then return nil end
  local minLeft = prev.tl1 == false and MIN_LEFT0 or MIN_LEFT1
  local veryLong = prev.tl1 == false and 3 or 4
  local buys = myBuys(rk, prev.t, now)
  db.sales[rk] = db.sales[rk] or { key = {}, seg = {} }
  local sales, found = db.sales[rk], 0
  for key, str in pairs(prev.items) do
    step()
    local head, list = str:match("^([^;]*);(.*)$")
    if head then
      local g = groups[key]
      local now_, new = {}, 0
      if g then
        for i = 1, #g.p do
          local k = math.floor(g.p[i] + 0.5)
          now_[k] = (now_[k] or 0) + 1
        end
      end
      local gone = {}
      for _, price, band in list:gmatch("(%d+):(%d+):(%-?%d*)") do
        price, band = tonumber(price), tonumber(band)
        local seen = band == veryLong and gap < minLeft[band]
        if (now_[price] or 0) > 0 then now_[price] = now_[price] - 1
        else gone[#gone + 1] = { price, seen } end
      end
      for _, n in pairs(now_) do new = new + n end
      local mine, sold = buys[key], {}
      for _, a in ipairs(gone) do
        if mine and (mine[a[1]] or 0) > 0 then mine[a[1]] = mine[a[1]] - 1 -- bought by me
        elseif a[2] then sold[#sold + 1] = a[1] end
      end
      table.sort(sold, function(x, y) return x > y end)
      for _ = 1, math.min(new, #sold) do table.remove(sold, 1) end -- listed again
      local kind, slot, level, sfx = head:match("^([^/]*)/([^/]*)/([^/]*)/(.*)$")
      kind, slot, level = kind ~= "" and kind or nil, slot ~= "" and slot or nil, tonumber(level)
      if sfx == "" then sfx = nil end
      local band = levelBand(level)
      local b = sfx and base(kind, slot, level)
      for _, price in ipairs(sold) do
        found = found + 1
        addSale(sales.key, key, price, today)
        if b then
          local ratio = math.floor(price / b * 10000 + 0.5) / 10000
          for _, seg in ipairs(segmentsOf(sfx, kind, slot, band)) do addSale(sales.seg, seg, ratio, today) end
        end
      end
    end
  end
  return found, gap
end

-- the auctions of this scan, for the next one
local function saveTrack(rk, now)
  local items, sawZero = {}, false
  for key, g in pairs(groups) do
    step()
    local n, single = #g.p, true
    if n <= TRACK_N then
      for i = 1, n do if g.c[i] ~= 1 then single = false; break end end
      if single then
        local parts = {}
        for i = 1, n do
          local tl = g.tl and g.tl[i]
          if tl == 0 then sawZero = true end
          parts[i] = "0:" .. math.floor(g.p[i] + 0.5) .. ":" .. (tl or "")
        end
        items[key] = (g.kind or "") .. "/" .. (g.slot or "") .. "/" .. (g.reqLevel or "") .. "/" .. (g.sfx or "") .. ";" .. table.concat(parts, ",")
      end
    end
  end
  db.track[rk] = { t = now, tl1 = not sawZero, items = items }
end

-- how fast things sell ------------------------------------------------------------------------------------------------
-- The chance that a deal sells within 24 hours, posted 8 hours at a time:
--   1. per 8 hour auction from its price against the cheapest other auction of the item: at or under it, up to 25 %
--      over it, more, or no other auction - learned from the own auctions posted from the Sell page (the log keeps
--      that ratio, field 11), on top of a start worth 10 auctions per bin (CURVE_PRIOR)
--   2. the odds of that times the demand of the item (Demand.lua, shared over the auctions of its family)
--   3. three auctions of 8 hours: 1 - (1 - chance)^3; an item posted by me that ran out twice since its last sale: half
-- (30.11.2026: the chance from the sales seen between scans told nothing - 35-47 % of the own auctions sold whatever it
-- said - and the price against the market told a lot.) Several units: the expected number sold.

-- the item as Demand.lua sees it
local function demandItem(kind, slot, level, quality, sfx)
  if not kind then return nil end
  local weapon = kind == "1h" or kind == "2h" or kind == "ranged" or kind == "staff" or kind == "wand"
  return { kind = kind, slot = slot, level = level or 30, quality = quality or 2, sfx = sfx,
    melee = sfx and NS.Demand.MELEE[sfx] or false, weapon = weapon }
end
local function familyKey(item) return item.kind .. "|" .. (item.slot or "") .. "|" .. (levelBand(item.level) or "") end
-- the buyers of the item's family shared out over its auctions by how much each is wanted: buyers x users of this
-- one / users of all of them, against what an average auction gets; times the rules
local function demandOf(item, rk)
  local users = NS.Demand.Users(item)
  local fam, norm, f = db.family[rk] and db.family[rk][familyKey(item)], db.demandNorm[rk], nil
  if fam and fam[2] > 0 and norm and norm > 0 then f = fam[1] * users / fam[2] / norm
  else
    local mean = db.meanUsers[rk]
    f = (mean and mean > 0) and users / mean or 1
  end
  local rf, why = NS.Demand.Rules(item)
  return math.max(0.05, math.min(5, f * rf)), why, f
end

local CURVE_PRIOR, CURVE_WEIGHT = { under = 0.5, near = 0.22, over = 0.12, none = 0.35 }, 10
local BINS = { "under", "near", "over", "none" }
local BIN_TEXT = { under = "at or under the cheapest other auction", near = "up to 25% over the cheapest other auction",
  over = "more than 25% over the cheapest other auction", none = "with no other auction of it" }
local function ratioBin(ratio)
  if not ratio or ratio <= 0 then return "none" end
  return ratio <= 1.0001 and "under" or ratio <= 1.25 and "near" or "over"
end

-- the share sold per 8 hour auction in each bin: { [bin] = chance }, { [bin] = { auctions, sold, 8-hour auctions } }
-- (an auction is matched with the first sold or expired mail of the same item after it)
local curveCache
local function sellCurve(rk)
  local log = db.log[rk] or {}
  local c = curveCache
  if c and c.rk == rk and c.n == #log and c.last == log[#log] then return c.curve, c.stats end
  local open, stats, curve = {}, {}, {}
  for _, b in ipairs(BINS) do stats[b] = { 0, 0, 0 } end
  for _, e in ipairs(log) do
    local kind, name = e[1], e[4]
    if kind == "P" and name then
      open[name] = open[name] or {}
      table.insert(open[name], e)
    elseif (kind == "S" or kind == "E") and name and open[name] and #open[name] > 0 then
      local pe = table.remove(open[name], 1)
      if type(pe[11]) == "number" then
        local st = stats[ratioBin(pe[11])]
        st[1], st[3] = st[1] + 1, st[3] + math.max(0.25, (tonumber(pe[7]) or POST_HOURS) / POST_HOURS)
        if kind == "S" then st[2] = st[2] + 1 end
      end
    end
  end
  for _, b in ipairs(BINS) do
    local st = stats[b]
    curve[b] = math.max(0.02, math.min(0.95, (st[2] + CURVE_PRIOR[b] * CURVE_WEIGHT) / (st[3] + CURVE_WEIGHT)))
  end
  curveCache = { rk = rk, n = #log, last = log[#log], curve = curve, stats = stats }
  return curve, stats
end

-- what the own auctions of each item (by name) did: { P = posted, S = sold, E = expired, since = expired since the last
-- sale, lastPrice = the price each of the last one posted }
local postCache
local function postIndex(rk)
  local log = db.log[rk] or {}
  local c = postCache
  if c and c.rk == rk and c.n == #log and c.last == log[#log] then return c.map end
  local map = {}
  for _, e in ipairs(log) do
    local k, name = e[1], e[4]
    if name and (k == "P" or k == "S" or k == "E") then
      local h = map[name]
      if not h then h = { P = 0, S = 0, E = 0, since = 0 }; map[name] = h end
      h[k] = h[k] + 1
      if k == "P" then h.lastPrice = tonumber(e[6]) elseif k == "S" then h.since = 0 else h.since = h.since + 1 end
    end
  end
  postCache = { rk = rk, n = #log, last = log[#log], map = map }
  return map
end

-- our own sales and returns by key, for the price list (valueOf): { [key] = { { price each, time, "S" sold / "E" came
-- back unsold }, ... } } - each mail matched with the first open post of the same name (FIFO), a return at the post's
-- price
local ownCache
local function ownSales(rk)
  local log = db.log[rk] or {}
  local c = ownCache
  if c and c.rk == rk and c.n == #log and c.last == log[#log] then return c.map end
  local open, map = {}, {}
  for _, e in ipairs(log) do
    local kind, name = e[1], e[4]
    if kind == "P" and name then
      open[name] = open[name] or {}
      table.insert(open[name], e)
    elseif (kind == "S" or kind == "E") and name and open[name] and #open[name] > 0 then
      local pe = table.remove(open[name], 1)
      local key = e[3] or pe[3]
      local qty = math.max(1, tonumber(e[5]) or 1)
      local price = kind == "S" and (tonumber(e[6]) or 0) / qty or tonumber(pe[6]) or 0
      if key and price > 0 then
        map[key] = map[key] or {}
        table.insert(map[key], { price, tonumber(e[2]) or 0, kind })
      end
    end
  end
  ownCache = { rk = rk, n = #log, last = log[#log], map = map }
  return map
end
-- ours of a key that ran out in a row: the newest back to its last sale, HALF_OWN days at most. Returns the rounds (the
-- times they came back - mails within an hour are one round: copies posted together say it once), the lowest price of
-- them and the copies. A price that did not sell is a ceiling, not a price: valueOf and NS.SellPlan use it so
-- (12.12.2026: Scaled Leather Belt of the Champion, 4 copies, ran out 16 times at 51-68s - each went into the value
-- as one more "55s", it stood at 50-63s for a week and the Sell page asked for a 17th post; it sells for 17-18s)
NS.OwnRun = function(key, rk, now)
  local own = key and ownSales(rk or realmKey())[key]
  local rounds, low, n, newer = 0, nil, 0, nil
  if not own then return 0, nil, 0 end
  now = now or time()
  for i = #own, 1, -1 do
    local o = own[i]
    if o[3] ~= "E" or now - o[2] > PRM.HALF_OWN * 86400 then break end
    n = n + 1
    if not low or o[1] < low then low = o[1] end
    if not newer or newer - o[2] > 3600 then rounds = rounds + 1 end
    newer = o[2]
  end
  return rounds, low, n
end
-- our last post of a key with an outcome, HALF_OWN days at most: its price each (a sale: what it brought) and "S" sold
-- or "E" came back (NS.SellPlan's step, 14.12.2026); nil without one
NS.OwnLast = function(key, rk, now)
  local own = key and ownSales(rk or realmKey())[key]
  local o = own and own[#own]
  if not o or (now or time()) - o[2] > PRM.HALF_OWN * 86400 then return nil end
  return o[1], o[3]
end
local SRC_LETTER = { own = "o", api = "a", sold = "s", hist = "h", prior = "x", unsold = "u", alt = "c", fam = "f", base = "b" }

-- item: as Demand.lua sees it (nil: not gear, no demand known); ratio: the price against the cheapest other auction.
-- The market's pace when Market.lua has it (NS.MarketRate: the item's or its segment's, scaled to our sales - 1.12.2026:
-- on our posts it said 74 % where 74 % sold, 87 % where 84 %); else the curve of our own posts x demand. how = "item",
-- "its segment" or nil (our curve).
local function sellChance(item, rk, hours, ratio, curve, key)
  local demand, why = 1, nil
  if item then demand, why = demandOf(item, rk) end
  -- (NS.MarketRate is in Turnover.lua: a file new in the .toc loads only after the game is restarted, not on /reload)
  local lam, how
  if NS.MarketRate then lam, how = NS.MarketRate(key, item, ratio) end
  if lam then
    return 1 - math.exp(-lam * (hours or SELL_HOURS)), lam * (hours or SELL_HOURS), demand, why or {}, ratioBin(ratio), how
  end
  curve = curve or sellCurve(rk)
  local bin = ratioBin(ratio)
  local p8 = curve[bin]
  local odds = p8 / (1 - p8) * math.max(0.25, math.min(4, demand))
  p8 = odds / (1 + odds)
  local p = 1 - (1 - p8) ^ ((hours or SELL_HOURS) / POST_HOURS)
  return p, -math.log(math.max(1e-6, 1 - p)), demand, why or {}, bin
end

-- the expected units sold of q, buyers coming at lambda: E[min(N, q)] with N Poisson
local function expectedSold(lambda, q)
  q = math.max(1, math.floor(q))
  local pk, cdf, e = math.exp(-lambda), 0, 0
  for k = 1, q do
    cdf = cdf + pk
    e = e + (1 - cdf)
    if 1 - cdf < 1e-4 then break end
    pk = pk * lambda / k
  end
  return e
end

-- cheap substitutes ---------------------------------------------------------------------------------------------------
-- Items without a random suffix sold cheap by the hundred (often crafted: 300 Barbaric Shoulders at 26s, 345 Hillman's
-- Shoulders at 12s) pull down what the suffix items of the same kind and slot within 2 levels go for. 30.11.2026, one
-- scan: good suffixes hardly (Tiger, Agility, Power, Monkey, Bear, Strength: x0.97-1.1), middling ones by a sixth, poor
-- ones by a third (60-70 % of them were listed under 3 x the cheap item); leather does it to mail below 40 too (x0.7-0.8:
-- hunters and shamans wear leather), mail not to leather. 3 levels and more away: nothing.
-- For a deal sold at P, the substitutes are the units at P / c or less: c = 2 for a poor suffix (index 1.2 and less), 6
-- for a middling one, leather for mail x 1.5; good suffixes (index 2 and up) are left alone.
--   none: nothing changes;   1-5 units: buy them too when they cost no more than the profit (then the deal sells at its
--   price), else only a warning;   more: sell at c x the 6th cheapest unit at most - the deal is dropped when the profit
--   is then too small.
-- subIndex["kind|slot|level"] = the groups of this scan without a suffix, green and better (made in learnScan)
local subIndex = {}
-- altIndex["kind|slot|level"] = the gear groups of this scan, green and better, each with g.users (Demand.lua)
local altIndex = {}
-- what the game says an item gives, in budget points (Demand.lua D.Points); false: nothing known
local getStats = (C_Item and C_Item.GetItemStats) or GetItemStats
local ARMORISH = { cloth = true, leather = true, mail = true, plate = true, cloak = true, jewelry = true, shield = true }
local itemInfo = (C_Item and C_Item.GetItemInfo) or GetItemInfo
local statMiss = 0 -- items without stats because the game did not know them yet (since the last scan)
local function pointsOf(g)
  if g.points == nil then
    -- saved before: the game knows only part of the items after /reload (1.12.2026: Gaea's Slippers of Magic bought
    -- at 5g88 next to 101 Black Mageweave Boots at 1g99 - the boots had no stats yet)
    local saved = g.key and db.stats and db.stats[g.key]
    if saved then
      local pts = {}
      for k, v in saved:gmatch("(%w+)=([%d.]+)") do pts[k] = tonumber(v) end
      g.points = next(pts) and pts or false
      return g.points or nil
    end
    local ok, t = false, nil
    if getStats and g.link then ok, t = pcall(getStats, g.link) end
    -- not known yet: asked for, tried again the next time (else it would count as an item without stats)
    if ok and t == nil and itemInfo and g.link and not itemInfo(g.link) then
      statMiss = statMiss + 1
      if g.id and C_Item and C_Item.RequestLoadItemDataByID then C_Item.RequestLoadItemDataByID(g.id) end
      return nil
    end
    g.points = ok and NS.Demand.Points(t) or false
    if g.key and db.stats and not db.stats[g.key] and ARMORISH[g.kind] then
      local parts = {}
      for k, v in pairs(g.points or {}) do parts[#parts + 1] = k .. "=" .. string.format("%.2f", v) end
      table.sort(parts)
      db.stats[g.key] = #parts > 0 and table.concat(parts, ",") or "-"
    end
  end
  return g.points or nil
end

-- the stats of an item we posted or bought, kept right away (it may not be in a scan while we have it)
function NS.SaveStats(key, link)
  if not (key and link and db and type(db.stats) == "table") or db.stats[key] then return end
  local id = tonumber(tostring(key):match("^(%d+)"))
  local kind = id and itemMeta(id)
  if ARMORISH[kind] then pointsOf({ key = key, link = link, kind = kind, id = id }) end
end

-- The stats of the gear in queue, 400 items a tenth of a second; the ones the game did not know yet are asked for and
-- tried again (3 times, 3 s apart) - then the deals are worked out again, as those items were no alternatives till then
-- (1.12.2026: after /reload 4256 of 18193 gear items had no stats)
local statTicker, statList
local function statQueue(queue)
  if #queue == 0 or not (C_Timer and C_Timer.NewTicker) then return end
  if statTicker then -- one running: these join it
    for _, g in ipairs(queue) do statList[#statList + 1] = g end
    return
  end
  statList = queue
  local i, retry, idle, rounds, wait, found, lastAgain = 1, {}, 0, 0, 0, 0, GetTime()
  statTicker = C_Timer.NewTicker(0.1, function()
    if wait > 0 then wait = wait - 1; return end
    local queue = statList
    local last = math.min(#queue, i + 399)
    for k = i, last do
      local g = queue[k]
      if pointsOf(g) or g.points ~= nil then
        if not g.wanted then found = found + 1 end -- (the wanted list: not in the scan, the deals stay as they are)
      else retry[#retry + 1] = g end
    end
    i = last + 1
    if i <= #queue then return end
    rounds = rounds + 1
    idle = #retry < #queue and 0 or idle + 1
    local stop = #retry == 0 or idle >= 3 or rounds >= 30
    NS.statState = { rounds = rounds, left = #retry, done = stop or nil }
    if found > 0 and NS.analyzeAgain and (stop or GetTime() - lastAgain >= 15) then
      NS.analyzeAgain()
      found, lastAgain = 0, GetTime()
    end
    if stop then statTicker:Cancel(); statTicker = nil; return end
    statList, retry, i, wait = retry, {}, 1, 50
  end)
end
-- AHDealsWanted["key"] = "name|kind|item:..." (Wanted.lua): gear of earlier scans without saved stats - asked for a
-- while after login, so the database has the stats of everything we bought and of the scans before stats were kept
local function loadWanted()
  if type(AHDealsWanted) ~= "table" or type(db.stats) ~= "table" then return end
  local queue = {}
  for key, v in pairs(AHDealsWanted) do
    local name, kind, payload = tostring(v):match("^(.-)|([^|]*)|(item:.*)$")
    if payload and not db.stats[key] and ARMORISH[kind] then
      queue[#queue + 1] = { key = key, kind = kind, id = tonumber(key:match("^(%d+)")), wanted = true,
        link = "|cff1eff00|H" .. payload .. "|h[" .. name .. "]|h|r" }
    end
  end
  statQueue(queue)
end
NS.LoadWanted = function() loadWanted() end

-- the game's item data for the gear of the last scan, asked for after login: a scan then finds it loaded instead of
-- waiting for it (2.12.2026: after every login and /reload 61k gear auctions waited 11.6 s; their links are not there
-- before the item is). 300 items every 0.2 s.
NS.WarmItems = function()
  local s = db and db.snapshot
  local instant = (C_Item and C_Item.GetItemInfoInstant) or GetItemInfoInstant
  if type(s) ~= "table" or not (C_Item and C_Item.RequestLoadItemDataByID and C_Timer) then return end
  -- the scan's keys, or once it is archived its item IDs (trimForDisk)
  local from = {}
  if type(s.items) == "table" then for key in pairs(s.items) do from[#from + 1] = key end
  elseif type(s.ids) == "string" then for id in s.ids:gmatch("%d+") do from[#from + 1] = id end
  else return end
  local ids, seen = {}, {}
  for _, key in ipairs(from) do
    local id = tonumber(tostring(key):match("^(%d+)"))
    if id and not seen[id] then
      seen[id] = true
      local classID = instant and select(6, instant(id))
      if classID == 2 or classID == 4 then ids[#ids + 1] = id end
    end
  end
  local i, cached = 0, C_Item.IsItemDataCachedByID
  local ticker
  ticker = C_Timer.NewTicker(0.2, function()
    for _ = 1, 300 do
      i = i + 1
      local id = ids[i]
      if not id then ticker:Cancel(); return end
      if not (cached and cached(id)) then C_Item.RequestLoadItemDataByID(id) end
    end
  end)
end
local function subUnits(kind, slot, level, quality, limit, mult, out)
  for l = level - PRM.SUB_LEVELS, level + PRM.SUB_LEVELS do
    for _, g in ipairs(subIndex[kind .. "|" .. (slot or "") .. "|" .. l] or {}) do
      if (g.quality or 2) >= quality then
        for i = 1, #g.p do
          if g.p[i] * mult <= limit then out[#out + 1] = { g.p[i] * mult, g.c[i], g, g.p[i] } end
        end
      end
    end
  end
end
-- r.subs = { n = units, cost = what the first 5 cost, buy = worth buying them, cap = the highest sell price, from = the
-- sell price before it was lowered, list }; false: the deal is no deal any more
-- Other items of the same kind and slot that give as much for the money: buyers take those first. Each is worth a
-- share of ours - its stats (the game's, with or without a suffix) to the classes that would buy ours (each by its
-- share, how much it wears it and what ours is worth to it); from 80 % on it competes, at its price / that share (13
-- Glyphed Mitts at 23s worth 87 % of Sentinel Gloves of the Bandit: as 26s for ours). From 5 levels lower (worn by the
-- same players) to 2 higher. Without stats: a suffix about as wanted (Demand.lua), within 2 levels.
-- (1.12.2026: Sentinel Gloves of the Bandit bought for 22s, posted at 79s, expired - 13 Glyphed Mitts, +8 strength
-- +7 agility, at 23s, 13 Archer's Gloves of the Bandit at 46s around it; Fortified Spaulders of Agility, level 21,
-- posted at 40s next to 17 Rough Bronze Shoulders, level 17, at 15s and 9 Battleforge of Agility at 30s - both went
-- to a vendor.) With EQ_K or more under the sell price: sell at the EQ_K-th cheapest of them at most, and drop the
-- deal when the profit is then too small. r.alts = { n, cap, from, list = { { price for ours, group, price } } }
-- how alike two stat mixes are: 1 = the same mix (whatever the size), 0 = nothing in common (cosine of the points)
local function profileLike(x, y)
  local xy, xx, yy = 0, 0, 0
  for k, v in pairs(x) do xx = xx + v * v; if y[k] then xy = xy + v * y[k] end end
  for _, v in pairs(y) do yy = yy + v * v end
  return (xx > 0 and yy > 0) and xy / math.sqrt(xx * yy) or 0
end

local function equivalents(r, minProfit, minRoi)
  local g = r.g
  if not (g.kind and g.reqLevel) or r.kind == "vendor" then return true end
  local P, q, L = r.sell, g.quality or 2, g.reqLevel
  local D = NS.Demand
  local mine = ARMORISH[g.kind] and pointsOf(g)
  r.unknown = ARMORISH[g.kind] and g.points == nil or nil
  local item = demandItem(g.kind, g.slot, L, q, g.sfx)
  local wts, base = {}, 0
  if mine and item then
    for class, share in pairs(D.CLASSES) do
      local w = share * D.Wears(class, item)
      if w > 0 then
        local v = D.Value(class, mine, L)
        wts[class] = w * v
        base = base + w * v * v
      end
    end
  end
  local units = {}
  for l = L - PRM.SUB_DOWN, L + PRM.SUB_LEVELS do
    for _, a in ipairs(altIndex[g.kind .. "|" .. (g.slot or "") .. "|" .. l] or {}) do
      -- only an item with 3 auctions and more out: one or two cheap ones are deals of their own, bought soon - a cheap
      -- Bandit and a cheap Beast do not stop each other, both are worth buying (1.12.2026)
      if a ~= g and (a.quality or 2) >= q and (a.total or #a.p) >= PRM.MIN_NORMAL then
        local share = 0
        local theirs = base > 0 and pointsOf(a)
        local like = theirs and profileLike(mine, theirs) or 0
        if theirs and like >= PRM.PROFILE_BETTER then
          local v = 0
          for class, w in pairs(wts) do v = v + w * D.Value(class, theirs, L) end
          share = v / base
          -- a different mix competes only when it is clearly better for our buyers (1.12.2026: Chromite Girdle, +9
          -- strength +9 stamina, 7 at 41s, worth 1.2 x Gothic Plate Girdle of Strength to warriors and paladins - mix 0.71)
          if like < PRM.PROFILE and share < PRM.BETTER then share = 0 end
        elseif not theirs and base == 0 and l >= L - PRM.SUB_LEVELS and g.sfx and a.sfx == g.sfx and (g.users or 0) > 0 then
          share = (a.users or 0) / g.users
        end
        if share >= PRM.LIKE then
          share = math.min(share, 1.5)
          -- only an auction at that item's own normal price: one far under it is a deal itself, soon bought (1.12.2026:
          -- counting those too left out 61 of 101 deals)
          local normal = math.max(a.ref or 0, a.h or 0) * PRM.OUTLIER
          for i = 1, #a.p do
            local asOurs = a.p[i] >= normal and a.p[i] / share or math.huge
            if asOurs < P then units[#units + 1] = { asOurs, a, a.p[i] } end
          end
        end
      end
    end
  end
  if #units < PRM.EQ_K then return true end
  table.sort(units, function(x, y) return x[1] < y[1] end)
  local cap = units[PRM.EQ_K][1]
  r.alts = { n = #units, cap = cap, list = units }
  local profit = r.qty * cap * (1 - AH_CUT) - r.cost
  if profit < minProfit or profit < minRoi * r.cost then return false end
  r.alts.from = P
  r.sell, r.profit, r.roi = cap, profit, profit / r.cost
  return true
end

local function substitutes(r, minProfit, minRoi)
  local g = r.g
  -- gear: compared by its stats in equivalents (1.12.2026: Hillman's Shoulders, +5 stamina +3 spirit, stopped Superior
  -- Shoulders of the Bandit here - to its buyers they are worth 0.55 of it)
  if not (g.sfx and g.kind and g.reqLevel) or r.kind == "vendor" or ARMORISH[g.kind] then return true end
  local ix = g.ix or 1.5
  if ix >= 2 then return true end
  local c = ix <= 1.2 and 2 or 6
  local P, units = r.sell, {}
  subUnits(g.kind, g.slot, g.reqLevel, g.quality or 2, P / c, 1, units)
  if g.kind == "mail" and g.reqLevel <= 39 then subUnits("leather", g.slot, g.reqLevel, g.quality or 2, P / c, 1.5, units) end
  if #units == 0 then return true end
  table.sort(units, function(a, b) return a[1] < b[1] end)
  local n, cost, sixth = 0, 0, nil
  for _, u in ipairs(units) do
    for _ = 1, u[2] do
      n = n + 1
      if n <= PRM.SUB_MAX then cost = cost + u[4] elseif not sixth then sixth = u[1] end
    end
  end
  if n <= PRM.SUB_MAX then
    r.subs = { n = n, cost = cost, buy = cost <= r.profit, list = units }
    return true
  end
  local cap = c * sixth
  r.subs = { n = n, cap = cap, list = units }
  if cap >= P then return true end
  local profit = r.qty * cap * (1 - AH_CUT) - r.cost
  if profit < minProfit or profit < minRoi * r.cost then return false end
  r.subs.from = P
  r.sell, r.profit, r.roi = cap, profit, profit / r.cost
  return true
end

-- learning from a scan ------------------------------------------------------------------------------------------------
-- Once after every scan: sorts each item's auctions, adds the scan to the price history, works out the base prices
-- and suffix indexes, finds what was bought since the last scan and keeps this scan for the next one.
-- db.suffix[realm]["of the Bandit|leather|3"] = the index of a segment with at least 8 items, evened out over scans.
-- restore: the scan saved before /reload, looked at again - nothing is learned from it a second time; drop: the
-- history has it already
local lastSales, lastGap, lastDrops, allCount, lastBase
local function learnScan(rk, learnHist, today, restore, drop)
  local hist = db.hist[rk]
  local now = time()
  local function push(t, k, v)
    local l = t[k]
    if not l then l = {}; t[k] = l end
    l[#l + 1] = v
  end
  local withSfx, subs = {}, {}
  -- the short band (under 30 minutes left): 1, or 0 when the client counts the bands from 0 (as the tracking does)
  local short = 1
  for _, g in pairs(groups) do
    step()
    local tl = g.tl
    if tl then for i = 1, #g.p do if tl[i] == 0 then short = 0; break end end end
    if short == 0 then break end
  end
  for key, g in pairs(groups) do
    step()
    g.key = key
    local p, c = g.p, g.c
    local n = #p
    local idx, total = {}, 0
    for i = 1, n do idx[i] = i; total = total + c[i] end
    if n > 1 then table.sort(idx, function(a, b) return p[a] < p[b] end) end
    g.idx, g.total = idx, total
    -- the price a quarter up - not counting the auctions with under 30 minutes left (unless that leaves none): those
    -- were mostly asked too much (3.12.2026: 1.32 x what the same key sold for, the API's auctions)
    local tl, long = g.tl, 0
    if tl then for i = 1, n do if tl[i] ~= short then long = long + c[i] end end end
    local skip = long > 0 and long < total
    local at, acc, ref = math.floor((skip and long or total) / 4) + 1, 0, p[idx[n]]
    for k = 1, n do
      local i = idx[k]
      if not (skip and tl[i] == short) then
        acc = acc + c[i]
        if acc >= at then ref = p[i]; break end
      end
    end
    g.ref = ref
    g.h, g.hn, g.hAge = histValue(hist[key], today, drop)
    -- thin: the earlier scans never saw 3 auctions of it - the "usual price" is one or two asking prices
    g.hThin = not (type(hist[key]) == "table" and (hist[key].a or 0) >= PRM.MIN_NORMAL)
    if learnHist then
      local h = hist[key]
      if type(h) ~= "table" or today - (h.t or 0) > HIST_MAX_AGE then h = {}; hist[key] = h end
      h[#h + 1] = math.max(1, math.floor(ref + 0.5))
      if #h > HIST_KEEP then table.remove(h, 1) end
      h.t, h.a = today, math.max(h.a or 0, n)
    end
    local kind, level, vendor, slot = itemMeta(g.id)
    -- the game does not know the item yet: the level the scan tells, and the item data asked for (next scan)
    if not level then
      local l = tonumber(g.level)
      level = l and l > 0 and l or nil
      if C_Item and C_Item.RequestLoadItemDataByID then C_Item.RequestLoadItemDataByID(g.id) end
    end
    g.kind, g.slot, g.reqLevel, g.vendor = kind, slot, level, vendor
    g.sfx = suffixOf(key, g)
    if not g.sfx and kind and level and (g.quality or 0) >= 2 then
      local sk = kind .. "|" .. (slot or "") .. "|" .. level
      subs[sk] = subs[sk] or {}
      table.insert(subs[sk], g)
    end
    g.base, g.ratio, g.itemF, g.segments, g.band = nil, nil, nil, nil, nil
    if g.sfx then
      g.band = levelBand(level)
      g.segments = segmentsOf(g.sfx, kind, slot, g.band)
      withSfx[#withSfx + 1] = g
    end
  end

  subIndex = subs
  local alts = {}
  for _, g in pairs(groups) do
    step()
    if g.kind and g.reqLevel and (g.quality or 0) >= 2 then
      local ak = g.kind .. "|" .. (g.slot or "") .. "|" .. g.reqLevel
      alts[ak] = alts[ak] or {}
      table.insert(alts[ak], g)
    end
  end
  altIndex = alts

  -- the cheapest auction of items listed far below their usual price: since when it is there at that price (a deal
  -- still there after STALE_AFTER is none - 30.11.2026: deals were gone by the next scan 92 % of the time)
  db.low[rk] = db.low[rk] or {}
  local low, fresh = db.low[rk], {}
  for key, g in pairs(groups) do
    step()
    local lp = math.floor(g.p[g.idx[1]] + 0.5)
    local usual = g.h or (#g.p >= PRM.MIN_NORMAL and g.ref) or nil
    if usual and lp <= usual * 0.6 then
      local o = low[key]
      g.lowPrice, g.lowSince = lp, (type(o) == "table" and o[1] == lp) and o[2] or now
      fresh[key] = { lp, g.lowSince }
    else g.lowPrice, g.lowSince = nil, nil end
  end
  if not restore then db.low[rk] = fresh end

  -- the families of this scan for the demand (kind, slot, level band): the buyers of the family and the users of
  -- all its auctions together; and what an average auction gets (see demandOf)
  local fam, sum, cnt, auctions = {}, 0, 0, 0
  for _, g in pairs(groups) do
    step()
    local item = demandItem(g.kind, g.slot, g.reqLevel, g.quality, g.sfx)
    if item then
      local n, users = #g.p, NS.Demand.Users(item)
      g.users = users
      local f = familyKey(item)
      local t = fam[f]
      if not t then t = { NS.Demand.Users(item, true), 0 }; fam[f] = t end
      t[2] = t[2] + users * n
      sum, cnt, auctions = sum + users, cnt + 1, auctions + n
    end
  end
  if cnt > 0 then
    local buyers = 0
    for _, t in pairs(fam) do buyers = buyers + t[1] end
    db.meanUsers[rk], db.family[rk], db.demandNorm[rk] = sum / cnt, fam, buyers / auctions
  end

  -- base prices: first of all suffixes, then of the plain ones only
  local function addTo(t, g)
    if not g.reqLevel then return end
    for _, k in ipairs(poolKeys(g.kind, g.slot)) do
      t[k] = t[k] or {}
      push(t[k], g.reqLevel, g.ref)
    end
  end
  local function lookup(t)
    local look = baseLookup(t)
    return function(kind, slot, level)
      for _, k in ipairs(poolKeys(kind, slot)) do
        local v = look(k, level)
        if v then return v end
      end
    end
  end
  local pool = {}
  for _, g in ipairs(withSfx) do addTo(pool, g) end
  local base0 = lookup(pool)
  local bySfxKind = {}
  for _, g in ipairs(withSfx) do
    step()
    local b = base0(g.kind, g.slot, g.reqLevel)
    if b then push(bySfxKind, g.sfx .. "|" .. (g.kind or "?"), g.ref / b); push(bySfxKind, g.sfx, g.ref / b) end
  end
  local function plain(g)
    local l = bySfxKind[g.sfx .. "|" .. (g.kind or "?")]
    if not (l and #l >= SFX_ITEMS) then l = bySfxKind[g.sfx] end
    return l and #l >= SFX_ITEMS and lowerMedian(l) < PLAIN_MAX
  end
  local plainPool = {}
  for _, g in ipairs(withSfx) do
    step()
    g.plain = plain(g)
    if g.plain then addTo(plainPool, g) end
  end
  local basePlain = lookup(plainPool)
  local function base(kind, slot, level) return basePlain(kind, slot, level) or base0(kind, slot, level) end
  lastBase = base

  -- the index per segment; per base item how it goes against its kind (a better item of the same level)
  local cur, plainByItem = {}, {}
  for _, g in ipairs(withSfx) do
    step()
    g.base = base(g.kind, g.slot, g.reqLevel)
    if g.base then
      g.ratio = g.ref / g.base
      for _, k in ipairs(g.segments) do push(cur, k, g.ratio) end
      if g.plain then push(plainByItem, g.id, g.ratio) end
    end
  end
  for _, g in ipairs(withSfx) do
    step()
    local l = plainByItem[g.id]
    if l and #l >= 2 then g.itemF = math.max(ITEM_F[1], math.min(ITEM_F[2], math.sqrt(lowerMedian(l)))) end
  end
  -- db.stats[key] = "str=9,sta=9" (Demand.lua D.Points), "-": none - each gear item once, to run the rules outside the game
  statMiss = 0
  local queue = {}
  for key, g in pairs(groups) do
    step()
    if not db.stats[key] and g.kind and ARMORISH[g.kind] and (g.quality or 0) >= 2 then queue[#queue + 1] = g end
  end
  statQueue(queue)
  if restore then return end
  db.suffix[rk] = db.suffix[rk] or {}
  local store = db.suffix[rk]
  for k, l in pairs(cur) do
    step()
    if #l >= SFX_ITEMS and (learnHist or not store[k]) then
      local v = lowerMedian(l)
      store[k] = store[k] and (store[k] + v) / 2 or v
    end
  end

  -- the stats of each suffix as the game tells them, one item per suffix, kind and slot (to check Demand.lua's D.SFX_STATS
  -- outside the game): db.sfxStats["of the Tiger|leather|head"] = "required level:STRENGTH=5,AGILITY=5,..."
  local getStats = (C_Item and C_Item.GetItemStats) or GetItemStats
  if getStats then
    local known, asked = db.sfxStats, 0
    for _, g in ipairs(withSfx) do
      local k = g.sfx .. "|" .. (g.kind or "?") .. "|" .. (g.slot or "")
      if not known[k] and g.link and asked < 300 then
        asked = asked + 1
        local ok, t = pcall(getStats, g.link)
        if ok and type(t) == "table" and next(t) then
          local parts = {}
          for stat, val in pairs(t) do
            local name = tostring(stat):gsub("^ITEM_MOD_", "")
            parts[#parts + 1] = name:gsub("_SHORT$", "") .. "=" .. tostring(val)
          end
          table.sort(parts)
          known[k] = (g.reqLevel or "") .. ":" .. table.concat(parts, ",")
        end
      end
    end
  end

  -- what was bought since the last scan, then this scan for the next one
  lastSales, lastGap = detectSales(rk, base, now, today)
  saveTrack(rk, now)
  local buys = db.buys[rk]
  if buys then
    for i = #buys, 1, -1 do
      if now - buys[i][3] > 3 * 86400 then table.remove(buys, i) end
    end
  end
end

-- learn = true right after a scan: compares with the history before this scan, then adds the scan to it;
-- restore = true / "drop": a scan read again (not the history's new one)
-- the best deal among the auctions of one key (nil: none) - analyze, for every key of a scan
-- ctx: the settings and the stores of the realm (minRoi, minProfit, minSfx, suffixes, sales, today)
-- the base price of a kind, slot and level (what a plain item of it goes for): the last scan's, else the one saved
-- after the last analysis (db.bases[realm]["kind|slot|level"]) - no scan is loaded at the start any more
local function baseOf(kind, slot, level)
  local b = lastBase and lastBase(kind, slot, level)
  if b then return b end
  local t = type(db.bases) == "table" and db.bases[realmKey()]
  return t and t[kind .. "|" .. (slot or "") .. "|" .. level] or nil
end
NS.ScanBaseOf = baseOf -- (the tools: the base from the scans against the one from sales)

-- what suffix gear sells for by the suffix model from sales (AHDealsPrices.sfx2 - the private sfxmodel.py, 8.12.2026):
-- exp(mu + the effects of the item and of its kind/slot/level and suffix groups; a group not in it = 0). On keys with no
-- history of their own it missed by a median 28 % (the index from the scans' asking prices: 50 %, and 1.33 x too high).
local function sfx2Of(key, g)
  local M = AHDealsPrices and AHDealsPrices.sfx2
  if not (M and M.mu and g.sfx and g.kind) then return nil end
  local kind, slot, nm, lvl = g.kind, g.slot or "", g.sfx, tonumber(g.reqLevel) or 0
  local band = levelBand(lvl)
  local function e(b, k)
    local t = M[b]
    return k and t and t[k] or 0
  end
  local ks, nk = kind .. "|" .. slot, nm .. "|" .. kind
  local s = M.mu + e("ks", ks) + e("kb", band and kind .. "|" .. band) + e("ksb", band and ks .. "|" .. band)
    + e("lvl", lvl > 0 and lvl or nil) + e("kl", lvl > 0 and kind .. "|" .. lvl or nil)
    + e("item", tonumber(key:match("^(%d+)"))) + e("n", nm) + e("nk", nk) + e("nb", band and nm .. "|" .. band)
    + e("nks", nk .. "|" .. slot) + e("nkb", band and nk .. "|" .. band)
  return math.floor(math.exp(s) + 0.5)
end

-- what an item is worth by the model - sets g.ix, g.ixBy, g.expected, g.model2, g.worth, g.worthBy, g.soldN, g.soldBy
-- ctx: suffixes (db.suffix of the realm), sales, today
local function worthOf(key, g, ctx)
  local suffixes, sales, today = ctx.suffixes, ctx.sales, ctx.today
  -- ix = the index of the narrowest segment that has one; expected = base x index (x how this item goes against
  -- others of its kind) - what it is asked for
  local ix, ixBy
  if g.segments then
    for i = 1, #g.segments do
      local v = suffixes[g.segments[i]]
      if v then ix, ixBy = v, g.segments[i]; break end
    end
  end
  local expected = ix and g.base and g.base * ix * (g.itemF or 1) or nil
  -- worth = what it is bought for: the sales of this item (2 and more), else the suffix model from sales (sfx2Of),
  -- else the sales of its segment (4 and more, as price / base), else the asking prices (expected)
  local worth, worthBy, soldN, soldBy
  local model2 = sfx2Of(key, g)
  local v = saleValues(sales.key[key], today)
  if v and #v >= 2 then worth, worthBy, soldN, soldBy = lowerMedian(v), "sold", #v, "item" end
  if not worth and model2 then worth, worthBy = model2, "model" end
  if not worth and g.segments and g.base then
    for _, seg in ipairs(g.segments) do
      v = saleValues(sales.seg[seg], today)
      if v and #v >= SOLD_MIN then worth, worthBy, soldN, soldBy = g.base * lowerMedian(v) * (g.itemF or 1), "sold", #v, seg; break end
    end
  end
  if not worth and expected then worth, worthBy = expected, "asks" end
  g.ix, g.ixBy, g.expected, g.worth, g.worthBy, g.soldN, g.soldBy = ix, ixBy, expected, worth, worthBy, soldN, soldBy
  g.model2 = model2
end

-- The price list: what an item sells for within one posting, from every source there is, weighed (the private PLAN.md "Säljpris
-- och säkerhet", 3.12.2026). Each source says a price, times a factor that makes it what the item goes for (asking
-- prices are over it - the factors are the old safety margins), with a weight per observation that halves every HALF
-- days; the value is the weighted mean in log scale:
--   own   our own sales (the mail): just what we got                            W_OWN 1, HALF_OWN 14 days
--         our own that came back unsold: the price was too high                x F_OWNE 0.85, W_OWNE 0.5 (only
--         pulls it down, as the unsold - 8.12.2026)
--   api   the market's sales in Blizzard's snapshots (Prices.lua, the private pricing.py)  x F_API 0.95 (gone is not sold),
--         W_API 0.5 per sale, HALF_API 7
--   sold  the market's sales seen in our scans - only from before the API's first snapshot (the same sales after it)
--         x SFX_SAFE_SOLD, W_SOLD 0.3, HALF_SOLD 7
--   hist  the usual price of earlier scans (asks)                              x SELL_Q, W_HIST 0.2 per scan (7 at
--         most), HALF_HIST 3
--   unsold the market's lowest auction that ran out or had under 30 minutes left (Prices.lua) - a price it did not
--         sell at (the scans' asks count up to it, no more):
--         x F_UNSOLD 0.85 (3.12.2026: those were asked 1.16-1.25 x what the same key sold for), W_UNSOLD 0.3 each;
--         only pulls it down (or stands alone when nothing else knows the key)
--   fam   the item's sales with its other suffixes (Prices.lua: each moved by how its suffix sells against the others)
--         x F_API, W_FAM 0.25 per sale (FAM_MAXW sales' worth at most), HALF_API; not counted as the key's own sales;
--         left out when the prior is the suffix model from sales (it has the item's effect)
--   prior the suffix model from sales (Prices.lua sfx2, x F_API), else the scans' (base x index x SFX_SAFE) or the
--         sales of its segment (x SFX_SAFE_SOLD) - W_PRIOR 0.5, not
--         counted as evidence
--   alt   what other gear of its kind sells it down to (Prices.lua cap: the private pricing.py, the alternatives rule on today's
--         market, crafted gear too) x F_ALT 1.5 (3.12.2026: 10 539 suffix keys sold for a median 1.48 x it, p25 1.02,
--         p75 2.29 - a pull, not a ceiling), W_ALT 0.5, not counted as evidence, only pulls it down (3.12.2026: with
--         it in, auctions at the value sold as often far over the alternatives as near them)
-- How sure: by the sales seen (ours, the API's, the scans' before it): "high" 2 and more, "mid" 1, "low" none (the
-- search asks LOW_ROI x Min ROI of those, and buys at most 1 + QTY_PER_SALE x sales copies). n = the weight of the
-- evidence (the prior left out) and spread = its weighted mean distance from the value are shown, not used. Without a sale of any kind: at most what the model says it is worth (WORTH_CAP), and
-- not known for a suffix item or a thin history without one (as before).
-- Returns the value, how (the source that weighs the most: o own, a api, s sold, h hist, u unsold, x prior, c alt, f the other suffixes)
-- and the info "how|index|conf|n|spread|own sold/own unsold/api/sold/scans/api unsold/other suffixes|latest|cap|alternatives|cap by|
-- api spread" (latest: the time of the newest evidence; api spread: how far the API's sales were from their median).
local function valueOf(g, key)
  local rk, now = realmKey(), time()
  local sw, slw, obs, by = 0, 0, {}, {}
  local cnt, latest = { 0, 0, 0, 0, 0, 0, 0, 0 }, 0
  local function add(src, price, w)
    if not price or price <= 0 or not w or w <= 0 then return end
    local lp = math.log(price)
    obs[#obs + 1] = { lp, w, src }
    sw, slw, by[src] = sw + w, slw + w * lp, (by[src] or 0) + w
  end
  local function decay(age, half) return 0.5 ^ (math.max(0, age) / (half * 86400)) end
  local ownE = {}
  for _, o in ipairs(key and ownSales(rk)[key] or {}) do
    local d = decay(now - o[2], PRM.HALF_OWN)
    if o[3] == "S" then add("own", o[1], PRM.W_OWN * d); cnt[1] = cnt[1] + 1
    else ownE[#ownE + 1] = { o[1] * PRM.F_OWNE, PRM.W_OWNE * d }; cnt[2] = cnt[2] + 1 end
    if o[2] > latest then latest = o[2] end
  end
  local P = type(AHDealsPrices) == "table" and type(AHDealsPrices.keys) == "table" and AHDealsPrices or nil
  local apiSpread, apiW, cap, capN, capBy, unsoldP, unsoldW, unsoldLo
  local a = P and key and P.keys[key]
  if a then
    -- "sold price|weight|spread|count|newest|lowest unsold|weight|count|cap|alternatives|cap set by" (the private pricing.py)
    local f = {}
    for x in (tostring(a) .. "|"):gmatch("([^|]*)|") do f[#f + 1] = x end
    local age = decay(now - (P.t or now), PRM.HALF_API)
    local price, w = tonumber(f[1]), tonumber(f[2])
    if price and w then
      apiW = PRM.W_API * w * age
      apiSpread = tonumber(f[3])
      add("api", price * PRM.F_API, apiW)
      cnt[3] = tonumber(f[4]) or 0
      if (tonumber(f[5]) or 0) > latest then latest = tonumber(f[5]) end
    end
    local up, uw = tonumber(f[6]), tonumber(f[7])
    if up and uw then
      unsoldLo, unsoldP, unsoldW = up, up * PRM.F_UNSOLD, PRM.W_UNSOLD * uw * age
      cnt[6] = tonumber(f[8]) or 0
    end
    cap, capN, capBy = tonumber(f[9]), tonumber(f[10]), f[11] ~= "" and f[11] or nil
    -- the item's sales with its other suffixes, each moved by how its suffix sells against the others (the private
    -- pricing.py families - 5.12.2026: one 150g "sale" made 26g of an item that sold for 1g30-4g60 with every other suffix)
    local fp, fw = tonumber(f[12]), tonumber(f[13])
    if fp and fw then
      -- (not beside the suffix model from sales: it has the item's effect already - 8.12.2026 vfacit, keys with 3-8 ended
      -- auctions: median miss 0.184 -> 0.152, 1-2 sold 0.276 -> 0.258; W_PRIOR 0.5 measured best of 0.25-4)
      if not g.model2 then add("fam", fp * PRM.F_API, PRM.W_FAM * math.min(fw, PRM.FAM_MAXW) * age) end
      cnt[7] = tonumber(f[14]) or 0
    end
  end
  -- the shared price list (Base.lua) when there is no Prices.lua: "value|the sales behind it|their spread" - the owner's
  -- price list (all its sources weighed already, before VALUE_X), as one source next to our own sales and scans
  local B = not P and type(AHDealsBase) == "table" and type(AHDealsBase.keys) == "table" and AHDealsBase or nil
  local b = B and key and B.keys[key]
  local baseSold, baseV
  if b then
    local bv, bn, bs = tostring(b):match("^(%d+)|?(%d*)|?([%d.]*)")
    bv, bn = tonumber(bv), tonumber(bn) or 0
    if bv then
      apiW = PRM.W_BASE * (1 + math.min(bn, PRM.BASE_MAXN)) * decay(now - (B.t or now), PRM.HALF_API)
      apiSpread = tonumber(bs)
      add("base", bv, apiW)
      cnt[8], baseSold, baseV = bn, bn > 0, bv
      if (B.t or 0) > latest then latest = B.t end
    end
  end
  local sales = key and db.sales[rk] and db.sales[rk].key and db.sales[rk].key[key]
  if type(sales) == "table" and type(sales.v) == "table" then
    local since = P and P.since and math.floor(P.since / 86400) or math.huge
    for i = 1, #sales.v do
      local d = tonumber(sales.d[i]) or 0
      if d < since then
        add("sold", sales.v[i] * PRM.SFX_SAFE_SOLD, PRM.W_SOLD * decay(now - d * 86400, PRM.HALF_SOLD))
        cnt[4] = cnt[4] + 1
        if d * 86400 > latest then latest = d * 86400 end
      end
    end
  end
  local histSpread, histW
  if g.h then
    local n = math.min(7, g.hn or 1)
    histW = PRM.W_HIST * n * decay((g.hAge or 0) * 86400, PRM.HALF_HIST)
    -- asking more than it went unsold at is no sign of what it sells for: no more than that
    add("hist", math.min(g.h, unsoldLo or g.h) * PRM.SELL_Q, histW)
    cnt[5] = n
    -- how far the scans' prices were from their usual one (one source alone has no spread against the value)
    local hl = key and db.hist[rk] and db.hist[rk][key]
    if type(hl) == "table" and #hl > 1 then
      local d = 0
      for i = 1, #hl do d = d + math.abs(math.log(math.max(1, hl[i]) / g.h)) end
      histSpread = d / #hl
    end
    local t = now - (g.hAge or 0) * 86400
    if t > latest then latest = t end
  end
  local prior
  if g.model2 then prior = g.model2 * PRM.F_API -- (fit on the API's sales: like them)
  elseif g.worth and g.worthBy == "sold" and g.soldBy ~= "item" then prior = g.worth * PRM.SFX_SAFE_SOLD
  elseif g.expected then prior = g.expected * PRM.SFX_SAFE end
  if prior then add("prior", prior, PRM.W_PRIOR) end
  -- ours that ran out: a price it did not sell at - only pulls it down, as the unsold do (8.12.2026: one posted at
  -- SELL_LIFT 1.2 x its worth that ran out put 1.02 x its worth in and raised it)
  for _, o in ipairs(ownE) do
    if sw <= 0 or slw / sw > math.log(o[1]) then add("own", o[1], o[2]) end
  end
  -- the unsold and the alternatives only pull it down (a price it did not sell at, a cheaper choice for the buyer):
  -- weighed in when the rest says more than they do; the unsold stand in for it when nothing else knows the key
  if unsoldP and (sw <= 0 or slw / sw > math.log(unsoldP)) then add("unsold", unsoldP, unsoldW) end
  if cap and sw > 0 and slw / sw > math.log(cap * PRM.F_ALT) then add("alt", cap * PRM.F_ALT, PRM.W_ALT) end
  if sw <= 0 then return nil end
  -- one far from the rest weighs less: x 1 / (1 + (its distance from the weighted median / OUT_D)^2) - 2 x off 0.7, 3 x
  -- off 0.5, 25 x off 0.1 (5.12.2026: an API "sale" at 150g - a listing seen in one snapshot, likely taken back -
  -- against 1-5g for the item with every other suffix and its own unsold at 3g50 made it 26g)
  if #obs > 1 then
    table.sort(obs, function(x, y) return x[1] < y[1] end)
    local half, acc, med = sw / 2, 0, obs[#obs][1]
    for _, o in ipairs(obs) do
      acc = acc + o[2]
      if acc >= half then med = o[1]; break end
    end
    sw, slw, by = 0, 0, {}
    for _, o in ipairs(obs) do
      o[2] = o[2] / (1 + ((o[1] - med) / PRM.OUT_D) ^ 2)
      sw, slw, by[o[3]] = sw + o[2], slw + o[2] * o[1], (by[o[3]] or 0) + o[2]
    end
  end
  local lv = slw / sw
  local n = sw - (by.prior or 0) - (by.alt or 0)
  local dev = 0
  for _, o in ipairs(obs) do
    if o[3] ~= "prior" and o[3] ~= "alt" then dev = dev + o[2] * math.abs(o[1] - lv) end
  end
  if apiSpread and apiW then dev = dev + apiW * apiSpread end
  if histSpread and histW then dev = dev + histW * histSpread end
  local spread = n > 0 and (math.exp(dev / n) - 1) or 1
  -- how sure it sells at the value: by the sales seen (3.12.2026, 18 961 suffix auctions after a cut against the price
  -- list before it - at 0.8-1.25 x the value sold: no sale seen 37 %, one 46 %, two or three 54 %, four and more 69 %;
  -- the spread and how far over the alternatives it is said nothing: 42-47 % and 37-47 % in every band of them)
  local sales = cnt[1] + cnt[3] + cnt[4] + cnt[8]
  local conf = sales >= 2 and "high" or sales == 1 and "mid" or "low"
  -- without a sale of any kind it is asks only: no more than what it is worth by the model (the old WORTH_CAP - one
  -- seldom listed has one asking price per scan, often one that does not sell), and never sure
  local sold = (by.own or 0) + (by.api or 0) + (by.sold or 0) + (by.fam or 0) + (baseSold and by.base or 0) > 0
  if not sold then
    -- (the shared list's value stands in for the model's worth when there is none: the owner's was held to it already)
    local worth = g.worth or baseV
    if worth and lv > math.log(worth * PRM.WORTH_CAP) then lv = math.log(worth * PRM.WORTH_CAP) end
    if conf == "high" then conf = "mid" end
    if (g.hThin or g.sfx) and not worth then return nil end -- as before: not known
  end
  -- ours that ran out OWN_RUN rounds and more in a row (NS.OwnRun), under OWN_CAP: it sells for F_OWNE x the lowest of
  -- them at most - what it sells for is the list x VALUE_X, so the list is held under that / x. Each post that runs out
  -- after it was made at the lowered price, so the ceiling falls with every round until it sells
  local rounds, low = NS.OwnRun(key, rk, now)
  if rounds >= PRM.OWN_RUN and low and low < PRM.OWN_CAP then
    local ceil = math.log(low * PRM.F_OWNE / (NS.ValueX and NS.ValueX(key, g.id) or PRM.VALUE_X))
    if lv > ceil then lv = ceil end
  end
  local top, how = 0, "x"
  for src, w in pairs(by) do
    if w > top then top, how = w, SRC_LETTER[src] end
  end
  local info = string.format("%s|%s|%s|%.1f|%.2f|%d/%d/%d/%d/%d/%d/%d/%d|%d|%s|%s|%s|%s", how,
    g.ix and string.format("%.2f", g.ix) or "", conf, n, spread, cnt[1], cnt[2], cnt[3], cnt[4], cnt[5], cnt[6], cnt[7], cnt[8],
    latest,
    cap and tostring(math.floor(cap + 0.5)) or "", capN or "", capBy or "", apiSpread and string.format("%.2f", apiSpread) or "")
  return math.exp(lv), how, info, obs -- (obs: { log price, weight, source } - what the tooltip shows it is made of)
end

-- a group for a key the scan did not have (from a search): what the game and the history know of it, no auctions
local function ghostGroup(key, id, name, quality, tex, today, hist)
  local g = { id = id, key = key, name = name, quality = quality, tex = tex, p = {}, c = {}, o = {}, tl = {} }
  local kind, level, vendor, slot = itemMeta(id)
  g.kind, g.slot, g.reqLevel, g.vendor = kind, slot, level, vendor
  g.sfx = suffixOf(key, g)
  if g.sfx then
    g.band = levelBand(level)
    g.segments = segmentsOf(g.sfx, kind, slot, g.band)
    g.base = kind and level and baseOf(kind, slot, level) or nil
  end
  g.h, g.hn, g.hAge = histValue(hist[key], today)
  g.hThin = not (type(hist[key]) == "table" and (hist[key].a or 0) >= PRM.MIN_NORMAL)
  return g
end

local function judgeKey(key, g, ctx)
  local minRoi, minProfit, minSfx = ctx.minRoi, ctx.minProfit, ctx.minSfx
  local p, c, o, idx, total = g.p, g.c, g.o, g.idx, g.total
  local n = #p
  local H = g.h
  worthOf(key, g, ctx)
  local ix, worth, worthBy = g.ix, g.worth, g.worthBy

  -- "vendor": the auctions below what a vendor pays for the item - sure money without the auction house's cut, so
  -- "Min ROI" and "Min suffix" do not count for it, only "Min profit"
  local best, vendorDeal
  local vp = g.vendor
  if vp and vp > 0 and p[idx[1]] < vp then
    local Qv, Cv, hi = 0, 0, nil
    for k = 1, n do
      local pk = p[idx[k]]
      if pk >= vp then break end
      Qv, Cv, hi = Qv + c[idx[k]], Cv + pk * c[idx[k]], pk
    end
    local profit = Qv * vp - Cv
    if profit >= minProfit and profit >= PRM.VENDOR_ROI * Cv then
      vendorDeal = { g = g, key = key, kind = "vendor", qty = Qv, cost = Cv, profit = profit, roi = profit / Cv,
        lo = p[idx[1]], hi = hi, sell = vp, support = 0, supportN = 0 }
    end
  end

  if not (ix and ix < minSfx) then
    -- every cut k: Q units for C bought, sold again at the price s
    --   "market":  s = just under the next price, when that price is carried by what is listed now.
    --              j = the last auction within BAND x the next price, U = the units up to j (both only grow with k)
    --   "history": s = the usual price of earlier scans (or the next price when that is lower) - for the few
    --              cheapest auctions only, when nothing listed now carries a price
    --   "suffix":  s = 70 % of what it is worth (85 % when that comes from sales) - a wanted suffix (index 1.5
    --              and up) listed with fewer than 3 auctions and no history
    -- a market price is cut at 1.25 x what it is worth, a price of earlier scans at what it is worth
    -- A thin history whose price is still asked now is no proof: that auction has not sold since the earlier scan
    -- (29.11.2026: Tattered Explorer's Cuffs, one old auction at 15g99s, "sell at 15g99s" - the others went for 4-9g)
    local stillAsked = H and g.hThin and p[idx[n]] >= H * PRM.HIST_STILL
    -- and a thin history, or one of an item with a suffix, only counts when there is a worth to cut it at
    -- (29.11.2026: Sardonyx Knuckle of Nature Protection, a plain suffix, "sell at 9g33s" from one old asking price)
    local useH = H and not stillAsked and (worth or not (g.hThin or g.sfx))
    local bySuffix = worth and ix and ix >= PRM.SFX_POP and n < PRM.MIN_NORMAL and not H
    local Q, C, j, U = 0, 0, 0, 0
    for k = 1, n do
      local pk, ck = p[idx[k]], c[idx[k]]
      Q, C = Q + ck, C + pk * ck
      local deep = Q * (1 + PRM.DEPTH) <= total
      if not deep and (k > PRM.HIST_LISTINGS or not (useH or bySuffix)) then break end
      local nextPrice = k < n and p[idx[k + 1]] or nil
      if not nextPrice or nextPrice > pk then
        local sell, kind, capped = nil, nil, nil
        if nextPrice and deep and k <= n - PRM.MIN_NORMAL then
          if j < k then j, U = k, Q end
          while j < n and p[idx[j + 1]] <= nextPrice * PRM.BAND do j = j + 1; U = U + c[idx[j]] end
          if j - k >= PRM.MIN_NORMAL and U - Q >= PRM.DEPTH * Q then
            sell, kind = nextPrice, "market"
            if H and sell > H * PRM.HIST_CAP then sell, capped = H * PRM.HIST_CAP, "history" end
          end
        end
        if not sell and k <= PRM.HIST_LISTINGS then
          if useH then sell, kind = H * PRM.SELL_Q, "history"
          elseif bySuffix then
            sell, kind = worth * (worthBy == "sold" and PRM.SFX_SAFE_SOLD or worthBy == "model" and PRM.F_API or PRM.SFX_SAFE),
              "suffix"
          end
          if sell and nextPrice and nextPrice < sell then sell = nextPrice end
        end
        if sell and worth and kind ~= "suffix" then
          local limit = kind == "market" and worth * PRM.WORTH_CAP or worth
          if sell > limit then sell, capped = limit, "worth" end
        end
        if sell then
          local profit = Q * sell * (1 - AH_CUT) - C
          if profit >= minProfit and profit >= minRoi * C and (not best or profit > best.profit) then
            -- market: more than one seller around the sell price (an unknown seller counts as another one)
            local ok = kind ~= "market"
            if not ok then
              local first
              for i = k + 1, j do
                local w = o[idx[i]]
                if not w then ok = true; break end
                if not first then first = w elseif w ~= first then ok = true; break end
              end
            end
            if ok then
              best = { g = g, key = key, kind = kind, qty = Q, cost = C, profit = profit, roi = profit / C, lo = p[idx[1]], hi = pk,
                sell = sell, nextPrice = nextPrice, capped = capped, support = U - Q, supportN = j - k }
            end
          end
        end
      end
    end
  end
  if vendorDeal and (not best or vendorDeal.profit >= best.profit) then best = vendorDeal end
  return best
end

-- why a deal is left out (nil: kept): it sat unsold, cheap substitutes or cheaper alternatives (those two may lower it
-- instead), or a vendor pays nearly as much
local function leftWhy(r, minProfit, minRoi, now0)
  local g = r.g
  if r.kind ~= "vendor" and g.lowSince and math.floor(r.lo + 0.5) == g.lowPrice and now0 - g.lowSince >= PRM.STALE_AFTER then
    return "stale"
  end
  -- two or more of the key held that already ran out (10.12.2026, Rule.lua)
  if r.kind ~= "vendor" and NS.BuyBlocked and NS.BuyBlocked(g.key) then return "held" end
  if not substitutes(r, minProfit, minRoi) then return "subs" end
  if not equivalents(r, minProfit, minRoi) then return "alts" end
  -- not worth the auction house next to what a vendor pays
  if r.kind ~= "vendor" and g.vendor and g.vendor > 0 and r.sell * (1 - AH_CUT) < PRM.VENDOR_X * g.vendor then return "vendor" end
end

-- the deposits our posts pay against the vendor price, for 8 h. (12.12.2026: read from our 8 h posts only - none is
-- left among the log's last lines since 6.12, "always 24 h", so it was nil and NS.BestPost counted every deposit as 0:
-- 394 g a week the purchases of 8-11.12 were judged without.) From the 24 h posts, a third of theirs; else the 8 h
-- ones; with neither DEP_X, what a 24 h post pays (0.600 x the vendor price on each of 164 posts)
local function depositFactor(rk)
  if NS.DepositFactor then
    local L = db.log[rk] or {}
    local function vendorOf(k)
      local id = tonumber(tostring(k):match("^(%d+)"))
      return id and select(3, itemMeta(id))
    end
    local f = NS.DepositFactor(L, vendorOf, SELL_HOURS)
    if f then return f * POST_HOURS / SELL_HOURS end
    f = NS.DepositFactor(L, vendorOf, POST_HOURS)
    if f then return f end
  end
  return PRM.DEP_X * POST_HOURS / SELL_HOURS
end

-- how fast a deal sells (the chance within 24 hours, the units expected sold), the deposits it may lose, its score
-- fin: rk, curve (sellCurve), posts (postIndex), depF (depositFactor)
local function finishDeal(r, fin)
  local rk, curve, posts, depF = fin.rk, fin.curve, fin.posts, fin.depF
  local g = r.g
  if r.kind == "vendor" then r.p, r.sold = 1, r.qty
  else
    local item = demandItem(g.kind, g.slot, g.reqLevel, g.quality, g.sfx)
    local ratio = r.nextPrice and r.nextPrice > 0 and r.sell / r.nextPrice or nil
    local p, lambda, demand, why, bin, how = sellChance(item, rk, SELL_HOURS, ratio, curve, r.key)
    local name = (g.link and g.link:match("%[(.-)%]")) or g.name
    if name == "" then name = g.name end
    local ph = name and posts[name]
    if ph and ph.since >= 2 then p = p * 0.5; lambda = -math.log(1 - p) end
    r.p, r.demand, r.why, r.bin, r.posted, r.unknown, r.how = p, demand, why, bin, ph, not item, how
    r.sold = expectedSold(lambda, r.qty)
  end
  -- the deposit of the post that does not sell: one 24 h post a day (the Sell page posts 24 h always, 6.12.2026 - before:
  -- up to 3 posts of 8 hours, each failing at q), 3 x an 8 hour post's, lost at 1 - p (p: the chance within the day) - a
  -- cost of the slow ones; an 8 hour deposit = our posts' share of the vendor price (1.12.2026: 13.3g paid in a day, 5.9g back)
  r.depLoss = 0
  if r.kind ~= "vendor" and depF and g.vendor and g.vendor > 0 then
    r.depLoss = 3 * depF * g.vendor * (1 - math.min(r.p or 0, 0.999)) * r.qty
  end
  r.score = r.profit * r.sold / r.qty - r.depLoss
  r.typeName, r.typeOrder = itemType(g)
end

local function analyze(learn, restore, again)
  results = {}
  if not groups then return end
  local minRoi, minProfit, minSfx = db.minRoi / 100, db.minProfit, db.minSuffix
  local rk = realmKey()
  local today = math.floor(time() / 86400)
  db.hist[rk] = db.hist[rk] or {}
  if learn then
    local learnHist = (time() - (db.histT[rk] or 0)) >= HIST_EVERY
    if learnHist then db.histT[rk] = time() end
    learnScan(rk, learnHist, today)
  elseif restore then
    learnScan(rk, false, today, true, restore == "drop")
  end
  local missBefore = statMiss
  local suffixes = db.suffix[rk] or {}
  local sales = db.sales[rk] or { key = {}, seg = {} }
  local curve = sellCurve(rk)
  local posts = postIndex(rk)

  local ctx = { minRoi = minRoi, minProfit = minProfit, minSfx = minSfx, suffixes = suffixes, sales = sales, today = today }
  for key, g in pairs(groups) do
    step()
    local best = judgeKey(key, g, ctx)
    if best then results[#results + 1] = best end
  end
  -- the price list of the scan's keys (others are added when a search shows them): db.values[realm][key] = copper
  -- (false: not known), db.valueInfo[realm][key] = "how|index" - for NS.Value (the search), and to hold against the API's sales
  -- Not again (analyzeAgain - 5.12.2026: a second 30k valueOf in one frame, to the same values: only the stats of
  -- the alternatives came since, and the price list does not use them)
  db.values = type(db.values) == "table" and db.values or {}
  db.valueInfo = type(db.valueInfo) == "table" and db.valueInfo or {}
  if not again then
    local vals, vinfo = {}, {}
    for key, g in pairs(groups) do
      step()
      local v, _, info = valueOf(g, key)
      if v then vals[key], vinfo[key] = math.floor(v + 0.5), info end
    end
    db.values[rk], db.valueInfo[rk] = vals, vinfo
  end
  -- the base prices of the scan's kinds, slots and levels: for keys the price list does not have yet (NS.Value)
  if lastBase and not again then
    local bases = {}
    for _, g in pairs(groups) do
      if g.kind and g.reqLevel then
        local k = g.kind .. "|" .. (g.slot or "") .. "|" .. g.reqLevel
        if bases[k] == nil then bases[k] = lastBase(g.kind, g.slot, g.reqLevel) or false end
      end
    end
    for k, v in pairs(bases) do bases[k] = v and math.floor(v + 0.5) or nil end
    db.bases = type(db.bases) == "table" and db.bases or {}
    db.bases[rk] = bases
  end
  if not again then NS.keyIndex = nil; NS.ScanGen = (NS.ScanGen or 0) + 1 end -- (ScanGen: Search.lua's suffix menu)
  -- cheap auctions that sat unsold, cheap substitutes, then how fast each deal sells: the chance within 24 hours, the
  -- units expected sold, the profit expected
  -- how many each rule left out (shown under the list; db.lastDrops for a look outside the game)
  local kept, now0 = {}, time()
  local drops = { found = #results, stale = 0, subs = 0, alts = 0, vendor = 0, held = 0 }
  local leftOut = {}
  for _, r in ipairs(results) do
    step()
    local why = leftWhy(r, minProfit, minRoi, now0)
    if not why then kept[#kept + 1] = r else drops[why] = drops[why] + 1; r.left = why; leftOut[#leftOut + 1] = r end
  end
  results, lastDrops = kept, drops
  -- (the sibling tag - priced like another suffix of the same item - was read by nothing: gone 5.12.2026)
  if learn or restore or again then
    db.lastDrops = drops
    -- db.leftDiag: what the rules left out or lowered - "reason|name|kind/slot|level|bought for|sell|price allowed|n|alternatives"
    local ex = {}
    local function line(r, why)
      local parts, seen, allowed, n = {}, {}, nil, 0
      local list = r.alts and r.alts.list or r.subs and r.subs.list or {}
      for _, u in ipairs(list) do
        if #parts >= 5 then break end
        local ag = r.alts and u[2] or u[3]
        if ag and not seen[ag] then
          seen[ag] = true
          parts[#parts + 1] = string.format("%s=%d", ag.name or "?", math.floor((r.alts and u[3] or u[4] or 0) + 0.5))
        end
      end
      if r.alts then allowed, n = r.alts.cap, r.alts.n elseif r.subs then allowed, n = r.subs.cap, r.subs.n end
      return string.format("%s|%s|%s/%s|%d|%d|%d|%s|%d|%s|%s", why .. (r.unknown and "?" or ""), r.g.name or "?", r.g.kind or "?", r.g.slot or "", r.g.reqLevel or 0,
        math.floor(r.cost / r.qty + 0.5), math.floor((r.alts and r.alts.from or r.subs and r.subs.from or r.sell) + 0.5),
        allowed and tostring(math.floor(allowed + 0.5)) or "-", n, table.concat(parts, ";"), r.key or "?")
    end
    for _, r in ipairs(leftOut) do if #ex < 80 then ex[#ex + 1] = line(r, r.left) end end
    for _, r in ipairs(kept) do
      if #ex < 300 then
        ex[#ex + 1] = line(r, r.alts and r.alts.from and "lowered-alts" or r.subs and r.subs.from and "lowered-subs"
          or r.subs and r.subs.n and "subs-warning" or "kept")
      end
    end
    db.leftDiag, db.leftDiagAt = ex, scanAt
    if type(db.snapshot) == "table" and db.snapshot.t == scanAt then db.snapshot.deals = ex end
    local gear, none = 0, 0
    for _, list in pairs(altIndex) do
      for _, a in ipairs(list) do
        if ARMORISH[a.kind] then gear = gear + 1; if a.points == false then none = none + 1 end end
      end
    end
    local st = NS.statState or {}
    db.statDiag = { gear = gear, none = none, unknown = statMiss - missBefore, saved = 0, again = again and true or nil,
      rounds = st.rounds, left = st.left, done = st.done, at = date("%H:%M:%S") }
    for _ in pairs(db.stats) do db.statDiag.saved = db.statDiag.saved + 1 end
  end
  local fin = { rk = rk, curve = curve, posts = posts, depF = depositFactor(rk) }
  for _, r in ipairs(results) do
    step()
    finishDeal(r, fin)
  end

  -- the sell prices for the Sell page, kept for a day (a deal that was bought is gone from the next scan)
  db.targets[rk] = db.targets[rk] or {}
  local targets, now = db.targets[rk], time()
  if learn then
    for key, t in pairs(targets) do
      if now - t[2] > TARGET_AGE then targets[key] = nil end
    end
  end
  for _, r in ipairs(results) do
    if r.kind ~= "vendor" then targets[r.key] = { math.floor(r.sell), now } end -- those go to a vendor, not the AH
  end
  -- db.plan[key] = "when|scan|sell|path|units|cost|chance|alternatives|price they allow": what the deal promised - the
  -- log adds it to the purchase (B) when the mail comes, to compare with what it sold for. Kept 2 days.
  if learn or restore or again then
    db.plan = type(db.plan) == "table" and db.plan or {}
    for k, v in pairs(db.plan) do
      if type(v) ~= "string" or now0 - (tonumber(v:match("^(%d+)")) or 0) > 2 * 86400 then db.plan[k] = nil end
    end
    for _, r in ipairs(results) do
      if not r.left then
        db.plan[r.key] = string.format("%d|%d|%d|%s|%d|%d|%.2f|%d|%d", now0, scanAt or 0, math.floor(r.sell + 0.5),
          r.kind or "?", r.qty or 0, math.floor(r.cost + 0.5), r.p or 0, r.alts and r.alts.n or 0,
          r.alts and math.floor(r.alts.cap + 0.5) or 0)
      end
    end
  end
end
-- the deals again once the items the game did not know have their stats (statQueue)
NS.analyzeAgain = function()
  ana.start(function() statMiss = 0; analyze(false, nil, true) end)
end

-- the analysis as a coroutine, a part each frame (step); one asked for while one runs waits for it - a scan's (first)
-- before an again, as it does all an again does
ana.frame = CreateFrame("Frame")
ana.frame:Hide()
ana.start = function(job, first)
  if ana.co then
    if first or not ana.queue then ana.queue = job end
    return
  end
  ana.co, ana.work, ana.frames = coroutine.create(job), 0, 0
  ana.frame:Show()
  if setStatus then setStatus() end
end
ana.cpu = function() return ana.work + debugprofilestop() - ana.clock end -- ms of work so far (inside the coroutine)
ana.frame:SetScript("OnUpdate", function(self)
  local co = ana.co
  ana.clock = debugprofilestop()
  local ok, err = coroutine.resume(co)
  ana.work, ana.frames = ana.work + debugprofilestop() - ana.clock, ana.frames + 1
  if ok and coroutine.status(co) ~= "dead" then return end
  ana.co = nil
  if not ok then geterrorhandler()(err) end
  local nxt = ana.queue
  ana.queue = nil
  if nxt then ana.start(nxt) else self:Hide() end
  refresh(); setStatus()
end)

-- The price list for the search (Search.lua): what a key sells for - db.values (the scan's keys, after each
-- analysis), else worked out by the model now and kept (noCache: not kept - a key made up from the suffix name, to see
-- whether a row is worth a look-up). Returns copper, how (valueOf: o own sales, a the API's, s the scans', h earlier
-- scans, x the suffix model), how sure ("high", "mid", "low") and the info (valueOf); nil when the model does not know it.
NS.Value = function(key, id, name, quality, tex, noCache)
  local rk = realmKey()
  db.values = type(db.values) == "table" and db.values or {}
  db.valueInfo = type(db.valueInfo) == "table" and db.valueInfo or {}
  db.values[rk], db.valueInfo[rk] = db.values[rk] or {}, db.valueInfo[rk] or {}
  local vals, vinfo = db.values[rk], db.valueInfo[rk]
  local v, info = vals[key], vinfo[key]
  -- worked out (again): not known yet, or forgotten (ForgetValue: "?" before the info - a sale of ours, a new
  -- Prices.lua); when the model cannot work it out now (no base prices before the next scan), the one there stays
  local forgot = type(info) == "string" and info:sub(1, 1) == "?"
  if v == nil or forgot then
    local today = math.floor(time() / 86400)
    local g = ghostGroup(key, id, name, quality, tex, today, db.hist[rk] or {})
    worthOf(key, g, { suffixes = db.suffix[rk] or {}, sales = db.sales[rk] or { key = {}, seg = {} }, today = today })
    local val, _, inf = valueOf(g, key)
    if val then v, info = math.floor(val + 0.5), inf
    elseif forgot and v then info = info:sub(2)
    else v, info = false, nil end
    if not noCache then vals[key], vinfo[key] = v, info end
  end
  if not v then return nil end
  info = tostring(info or "")
  local x = NS.ValueX(key, id)
  v = math.floor(v * x + 0.5) -- (what it sells for - see VALUE_X)
  -- before 3.12.2026 the info was "how|index": made by the old rules, which kept only what they were fairly sure of
  return v, info:match("^(%a*)"), info:match("^%a*|[^|]*|(%a+)") or "mid", info, x
end
-- what a key's value is made of, for the tooltip (8.12.2026): worked out again (not kept) - by source (valueOf's: own,
-- api, sold, hist, prior, unsold, alt, fam, base) { share = of the weight, price = what it says }; nil when not known
NS.ValueSources = function(key, id, name, quality)
  local rk = realmKey()
  local today = math.floor(time() / 86400)
  local g = ghostGroup(key, id, name, quality, nil, today, db.hist[rk] or {})
  worthOf(key, g, { suffixes = db.suffix[rk] or {}, sales = db.sales[rk] or { key = {}, seg = {} }, today = today })
  local _, _, _, obs = valueOf(g, key)
  if type(obs) ~= "table" or #obs == 0 then return nil end
  local tot, w, s, out = 0, {}, {}, {}
  for _, o in ipairs(obs) do
    tot, w[o[3]], s[o[3]] = tot + o[2], (w[o[3]] or 0) + o[2], (s[o[3]] or 0) + o[2] * o[1]
  end
  if tot <= 0 then return nil end
  for src, ww in pairs(w) do
    if ww > 0 then out[src] = { share = ww / tot, price = math.exp(s[src] / ww) } end
  end
  return out
end
-- what the price list is multiplied by for a key (VALUE_X): its segment's (Prices.lua vx - the narrowest of kind|slot|
-- level band, kind|band, band), else all of it (PRM.VALUE_X); kept by key
local vxCache = {}
NS.ValueX = function(key, id)
  local V = type(AHDealsPrices) == "table" and type(AHDealsPrices.vx) == "table" and AHDealsPrices.vx or nil
  if not V then return PRM.VALUE_X end
  local x = key and vxCache[key]
  if x then return x end
  id = id or (key and tonumber(tostring(key):match("^(%d+)")))
  local kind, level, _, slot
  if id then kind, level, _, slot = itemMeta(id) end
  local b = levelBand(level)
  x = b and ((kind and slot and V[kind .. "|" .. slot .. "|" .. b]) or (kind and V[kind .. "|" .. b]) or V[b]) or nil
  if not x then return PRM.VALUE_X end -- (not cached: the item may not be known to the game yet)
  if key then vxCache[key] = x end
  return x
end
-- a key's value is worked out again at the next look (a sale or an expiry of ours came)
-- (the value stays until then: the search finds keys by it - NS.KeyFor)
-- (only a key with a value: one without is worked out at its next look anyway - 5.12.2026: 13k "?" for nothing)
NS.ForgetValue = function(key, rk)
  rk = rk or realmKey()
  local vi = type(db.valueInfo) == "table" and db.valueInfo[rk]
  local vals = type(db.values) == "table" and db.values[rk]
  local info = vi and vi[key]
  if vi and type(info) == "string" and info:sub(1, 1) ~= "?" then vi[key] = "?" .. info
  elseif vi and info == nil and vals and vals[key] ~= nil then vi[key] = "?" end
end

-- a deal the search found: its sell price for the Sell page (db.targets) and what it promised, for the log (db.plan);
-- with what was left out once it is bought (the cheapest other, false: none; how many) - the Sell page starts from it
-- (NS.BoughtListing) instead of the scan's
NS.NoteDeal = function(key, sell, qty, cost, nextLow, others)
  local rk, now = realmKey(), time()
  db.targets[rk] = db.targets[rk] or {}
  db.targets[rk][key] = { math.floor(sell), now, nextLow and math.floor(nextLow) or false, others or false }
  db.plan = type(db.plan) == "table" and db.plan or {}
  db.plan[key] = string.format("%d|%d|%d|%s|%d|%d|%.2f|%d|%d", now, now, math.floor(sell + 0.5), "value", qty or 0,
    math.floor((cost or 0) + 0.5), 0, 0, 0)
end

-- the type ("Plate Hands") and the required level of an item, for the list
NS.ItemInfo = function(id) -- the type, the required level, the type's order (1 Amulet, 2 Ring ...)
  local kind, level, _, slot = itemMeta(id)
  local name, order = itemType({ id = id, kind = kind, slot = slot })
  return name, level, order
end

-- the key of an item with a suffix, by the suffix's name ("of the Elder"), from the scan and the history: an item has
-- one suffix number per name (2.12.2026: none of 1612 items had two), a name has up to four (of the Elder: 12746,
-- 12907, 12908) - nil when neither has seen the item with it
NS.KeyFor = function(id, sfx)
  if not (id and sfx) then return nil end
  if not NS.keyIndex then
    local idx, names = {}, type(db.sfxNames) == "table" and db.sfxNames or {}
    local function add(key)
      local i, b = tostring(key):match("^(%d+)::(%d+)$")
      if b and names[b] then idx[i .. "|" .. names[b]] = key end
    end
    for key in pairs(groups or {}) do add(key) end
    for key in pairs(db.hist[realmKey()] or {}) do add(key) end
    for key in pairs(type(db.values) == "table" and db.values[realmKey()] or {}) do add(key) end
    NS.keyIndex = idx
  end
  return NS.keyIndex[id .. "|" .. sfx]
end
-- the suffix name of a key ("of the Elder"), and all the names known
NS.SuffixName = function(key)
  local b = type(key) == "string" and key:match("^%d+::(%d+)$")
  return b and type(db.sfxNames) == "table" and db.sfxNames[b] or nil
end
NS.SuffixNames = function() return type(db.sfxNames) == "table" and db.sfxNames or {} end

NS.SuffixIndex = function() return db.suffix[realmKey()] or {} end -- "suffix|kind|slot|band" -> index
NS.Refresh = function() refresh() end

-- the cheapest price steps of an item as the scan saw them: { price, units }
local function ladder(g, max)
  local p, c, idx = g.p, g.c, {}
  for i = 1, #p do idx[i] = i end
  table.sort(idx, function(a, b) return p[a] < p[b] end)
  local steps = {}
  for _, i in ipairs(idx) do
    local s = steps[#steps]
    if s and s[1] == p[i] then s[2] = s[2] + c[i]
    elseif #steps >= max then break
    else steps[#steps + 1] = { p[i], c[i] } end
  end
  return steps
end

-- The whole scan into the saved variables, by itself after every scan. db.snapshot = the last scan (also brought back after /reload); db.pending = the scans before it
-- that may not be in the archive yet. The game writes the file only at /reload and logout; tools/archive.py (run by
-- Windows in the background, seconds after each write) copies each scan into a file of its own outside the game. w = when the scan was first read
-- back from disk; ARCHIVE_GRACE later the archive has it, and the next write leaves it out (PLAYER_LOGOUT).
local function saveSnapshot(quiet)
  if not groups then
    if not quiet then msg("No scan to save yet.") end
    return
  end
  local items, n = {}, 0
  local own, bid = NS.ownScan or {}, NS.bidScan or {}
  local function tail(key)
    local o, b = own[key] and table.concat(own[key].p, ",") or "", bid[key] and table.concat(bid[key].p, ",") or ""
    if b ~= "" then return "|" .. o .. "|" .. b end
    return o ~= "" and ("|" .. o) or ""
  end
  -- the sellers: each auction's by its number in one list (the private lifecycle.py: a seller who takes an auction back and
  -- posts it again cheaper is not a sale)
  local sellerIx, sellerList = {}, {}
  for key, g in pairs(groups) do
    step()
    local parts, sellers, known = {}, 0, {}
    for i = 1, #g.p do
      local tl = g.tl and g.tl[i]
      local w = g.o and g.o[i]
      local sx = ""
      if w then
        local k = sellerIx[w]
        if not k then k = #sellerList + 1; sellerList[k] = w; sellerIx[w] = k end
        sx = "@" .. k
        if not known[w] then known[w] = true; sellers = sellers + 1 end
      end
      parts[i] = g.p[i] .. "x" .. g.c[i] .. (tl and ("~" .. tl) or "") .. sx -- ~ time left 1-4, @ the seller
    end
    -- name | sellers | kind/slot/required level/level in the scan | prices | quality | link ("item:...", for /reload)
    local kind, level, _, slot = itemMeta(g.id)
    items[key] = (g.name or "?") .. "|" .. sellers .. "|" .. (kind or "") .. "/" .. (slot or "") .. "/" .. (level or "") .. "/" .. (g.level or "")
      .. "|" .. table.concat(parts, ",") .. "|" .. (g.quality or "") .. "|" .. (g.link and g.link:match("|H(.-)|h") or "")
      .. tail(key)
    n = n + 1
  end
  -- items of which only we have auctions out, or only auctions worth a bid (no prices: left out on /reload)
  for _, set in ipairs({ own, bid }) do
    for key, o in pairs(set) do
      if not items[key] then
        local kind, level, _, slot = itemMeta(o.id)
        items[key] = (o.name or "?") .. "|0|" .. (kind or "") .. "/" .. (slot or "") .. "/" .. (level or "") .. "/" .. (o.level or "")
          .. "||" .. (o.quality or "") .. "|" .. (o.link and o.link:match("|H(.-)|h") or "") .. tail(key)
      end
    end
  end
  local t, old = scanAt or time(), db.snapshot
  if type(old) == "table" and type(old.items) == "table" and (old.fmt or 0) >= 4 and old.t ~= t
    and not (old.w and time() - old.w > ARCHIVE_GRACE) then
    db.pending = type(db.pending) == "table" and db.pending or {}
    table.insert(db.pending, old)
    if #db.pending > PENDING_MAX then
      table.remove(db.pending, 1)
      if not NS.warnedPending then NS.warnedPending = true; msg("More than " .. PENDING_MAX .. " scans since the last /reload - the oldest is not archived. /reload writes them to disk.") end
    end
  end
  db.snapshot = { t = t, realm = realmKey(), unit = true, fmt = 6, sellers = table.concat(sellerList, ","), items = items } -- unit: prices are per unit
  -- deals: what the rules made of it (analyze, db.leftDiag) - for the archive
  if db.leftDiagAt == t then db.snapshot.deals = db.leftDiag end
  if not quiet then msg(n .. " items saved - /reload writes the file.") end
end

-- After /reload the last scan comes back from the snapshot (made after every scan, fmt 4 or later), up to a day old,
-- until the next scan. Nothing is learned from it again.
-- reading the scan --------------------------------------------------------------------------------------------------
local itemEv = CreateFrame("Frame")
local function stopLoading() itemEv:UnregisterEvent("GET_ITEM_INFO_RECEIVED"); itemEv:SetScript("OnEvent", nil) end

-- the full scan the client holds, in short: its size and four of its auctions (item, count, buyout) - the same list
-- read again gives the same, a new scan another
local function fingerprint()
  local A = C_AuctionHouse
  local n = A and A.GetNumReplicateItems and A.GetNumReplicateItems() or 0
  if n == 0 or not A.GetReplicateItemInfo then return "0" end
  local parts = { n }
  for _, i in ipairs({ 0, math.floor(n / 3), math.floor(n * 2 / 3), n - 1 }) do
    local ok, _, _, count, _, _, _, _, _, _, buyout, _, _, _, _, _, _, id = pcall(A.GetReplicateItemInfo, i)
    parts[#parts + 1] = ok and (tostring(id) .. "x" .. tostring(count) .. "@" .. tostring(buyout)) or "?"
  end
  return table.concat(parts, ",")
end

local function readScan()
  local A = C_AuctionHouse
  if not (A and A.GetNumReplicateItems and A.GetReplicateItemInfo and A.GetReplicateItemLink) then return end
  db.lastPrint = fingerprint()
  local mine = ownedAuctions(realmKey(), time()) or myAuctions(realmKey(), time())
  token = token + 1
  local my, total = token, A.GetNumReplicateItems() or 0
  local data, pending, own, bids = {}, {}, {}, {}
  local started, readDone, waited, asked, earlyKeys = nil, nil, nil, {}, 0
  local instantInfo = (C_Item and C_Item.GetItemInfoInstant) or GetItemInfoInstant
  local me = UnitName("player")
  -- the scan gives the buyout of the whole auction (seen 28.11.2026: 2 crystals at 3s85c each came as 7s70c)
  local perUnit = false
  -- the time left of each auction (a band: short, medium, long, very long), for the sales between two scans
  local timeLeft = A.GetReplicateItemTimeLeft
  if timeLeft and not pcall(timeLeft, 0) then timeLeft = nil end
  state, progress = "reading", 0; setStatus()

  -- true = done with this auction (taken or of no use), false + item ID = its link is not loaded yet
  local function take(i)
    local name, tex, count, quality, _, level, _, minBid, _, buyout, bidAmount, highBidder, _, owner, _, _, id, hasAll =
      A.GetReplicateItemInfo(i)
    if not id then return true end
    -- mine (when the seller's name is loaded): kept in own below, never a deal or a bid (2.12.2026: skipping them here
    -- left 39 of 53 own auctions out of own)
    local isMe = owner and owner == me
    buyout, minBid, bidAmount = tonumber(buyout) or 0, tonumber(minBid) or 0, tonumber(bidAmount) or 0
    -- worth a look for a bid (the only order that works while we are away): bid only, a minimum bid under 0.6 x the
    -- buyout, or bid on already - kept for the archive (8th field), not for the deals
    local bidLook = not isMe and ((minBid > 0 and (buyout <= 0 or minBid < buyout * 0.6)) or bidAmount > 0)
    if buyout <= 0 and not bidLook then return true end
    local key = hasAll and variantKey(A.GetReplicateItemLink(i))
    if not key then
      -- the link may be there before the name: taken when it carries a suffix (a link without one may not be complete
      -- yet - that gear waits) (2.12.2026: 61k gear auctions waited 11.6 s for their links)
      local early = variantKey(A.GetReplicateItemLink(i))
      if early and early:find("::%d") then key = early; earlyKeys = earlyKeys + 1 end
    end
    if not key then
      -- not loaded yet: what is no weapon or armor has no suffix, its key needs no link (2.12.2026: after a restart
      -- 100k of 272k auctions waited for their links - 9.9 s)
      local classID = instantInfo and select(6, instantInfo(id))
      if classID and classID ~= 2 and classID ~= 4 then key = id .. ":" else return false, id end
      name = name or (C_Item and C_Item.GetItemNameByID and C_Item.GetItemNameByID(id)) or nil
    end
    count = (count and count > 0) and count or 1
    if bidLook then
      local b = bids[key]
      if not b then
        b = { name = name, link = A.GetReplicateItemLink(i), quality = quality, id = id, level = level, p = {} }
        bids[key] = b
      end
      local per = perUnit and 1 or count
      local tl = timeLeft and timeLeft(i)
      b.p[#b.p + 1] = string.format("%d:%d:%d:%s%s", math.floor(buyout / per + 0.5), math.floor(minBid / per + 0.5),
        math.floor(bidAmount / per + 0.5), tl and tostring(tl) or "", highBidder and "*" or "")
    end
    if buyout <= 0 then return true end
    local unit = perUnit and buyout or buyout / count
    local m = mine[key]
    if m then
      local pr = math.floor(unit + 0.5)
      if (m[pr] or 0) > 0 then -- my own auction: not in the analysis, kept apart for the archive (NS.ownScan)
        m[pr] = m[pr] - 1
        local o = own[key]
        if not o then
          o = { name = name, link = A.GetReplicateItemLink(i), quality = quality, id = id, level = level, p = {} }
          own[key] = o
        end
        local tl = timeLeft and timeLeft(i)
        o.p[#o.p + 1] = unit .. "x" .. count .. (tl and ("~" .. tl) or "")
        return true
      end
    end
    if isMe then return true end -- ours but not in the list of ours (posted since it was read): still no deal
    local g = data[key]
    if not g then
      g = { id = id, link = A.GetReplicateItemLink(i), name = name, tex = tex, quality = quality, level = level, p = {}, c = {}, o = {}, tl = {},
        ri = not hasAll and i or nil } -- (taken before its name was loaded: looked at again before the analysis)
      data[key] = g
    end
    local n = #g.p + 1
    g.p[n], g.c[n], g.o[n] = unit, count, owner or false
    g.tl[n] = timeLeft and timeLeft(i) or false
    return true
  end

  local function finish()
    if my ~= token then return end
    if total > 0 then
      -- the names of the groups taken early, now that more are loaded
      for _, g in pairs(data) do
        if g.ri then
          local n = A.GetReplicateItemInfo(g.ri)
          if n and n ~= "" then g.name, g.link = n, A.GetReplicateItemLink(g.ri) or g.link end
          g.ri = nil
        end
      end
      -- how long each part took (seconds); analyze and save: the work itself, over `frames` frames, in `took` seconds
      -- (the scan becomes groups when its analysis starts: one still running goes on with the one it has)
      local t0, at = GetTime(), time()
      local diag = { at = date("%H:%M:%S"), auctions = total, read = readDone and readDone - started or nil,
        wait = readDone and t0 - readDone or nil, waited = waited, left = #pending, early = earlyKeys }
      ana.start(function()
        groups, scanAt, NS.ownScan, NS.bidScan = data, at, own, bids
        analyze(true)
        local a = ana.cpu()
        saveSnapshot(true)
        diag.analyze, diag.save, diag.frames, diag.took = a / 1000, (ana.cpu() - a) / 1000, ana.frames + 1, GetTime() - t0
        db.scanDiag = diag
      end, true)
    end
    state, lastDone = "idle", GetTime(); setStatus(); refresh()
  end

  local deadline, queued, lastNew, ticking
  local function resolve()
    if my ~= token or state ~= "loading" then return end
    local left = {}
    for _, i in ipairs(pending) do
      if not take(i) then left[#left + 1] = i end
    end
    if #left < #pending then lastNew = GetTime() end
    pending, progress = left, #left
    -- done: all there, the time is up, or nothing new for 3 s (the rest may never come; 2.12.2026: 20 s each time)
    if #pending == 0 or GetTime() >= deadline or GetTime() - lastNew >= 3 then stopLoading(); finish()
    else
      setStatus()
      if not ticking then ticking = true; C_Timer.After(1, function() ticking = false; resolve() end) end
    end
  end
  local function startLoading()
    state, progress, deadline, lastNew = "loading", #pending, GetTime() + LOAD_MAX, GetTime()
    setStatus()
    itemEv:RegisterEvent("GET_ITEM_INFO_RECEIVED")
    itemEv:SetScript("OnEvent", function() -- comes in bursts: one look at most every 0.3 s
      if queued then return end
      queued = true
      C_Timer.After(0.3, function() queued = false; resolve() end)
    end)
    C_Timer.After(0.5, resolve)
    C_Timer.After(LOAD_MAX + 0.05, resolve)
  end

  -- as many auctions a frame as fit in 80 ms (2.12.2026: a fixed 1000 a frame made the reading slow - 11.7 s with 40 ms)
  local clock = debugprofilestop
  local function part(first)
    if my ~= token then return end
    local stop, i = clock and clock() + 80, first
    while i < total do
      local done, id = take(i)
      if not done then
        pending[#pending + 1] = i
        if id and not asked[id] and C_Item and C_Item.RequestLoadItemDataByID then -- once an item, not once an auction
          asked[id] = true
          C_Item.RequestLoadItemDataByID(id)
        end
      end
      i = i + 1
      if stop then
        if i % 100 == 0 and clock() >= stop then break end
      elseif i - first >= BATCH then break end
    end
    local last = i - 1
    progress = total > 0 and math.floor((last + 1) / total * 100) or 100; setStatus()
    if last + 1 < total then C_Timer.After(0, function() part(last + 1) end)
    else
      readDone, waited = GetTime(), #pending
      if #pending > 0 then startLoading() else finish() end
    end
  end
  started = GetTime()
  part(0)
end

local function startScan()
  if state ~= "idle" or ana.co or not ahOpen or cooldownLeft() > 0 then return end
  if not (C_AuctionHouse and C_AuctionHouse.ReplicateItems) then msg("This client has no full scan."); return end
  db.lastScan = time()
  state = "waiting"; setStatus()
  if NS.AHTag then NS.AHTag("scan") end
  C_AuctionHouse.ReplicateItems()
  local my = token
  C_Timer.After(WAIT, function()
    if state ~= "waiting" or my ~= token then return end
    -- no answer: another addon's scan of the last 15 minutes may be there to read - unless it is the one read last
    if (C_AuctionHouse.GetNumReplicateItems() or 0) > 0 and fingerprint() ~= db.lastPrint then readScan()
    else
      state = "idle"; setStatus()
      msg("The auction house did not answer - another addon may have scanned in the last 15 minutes.")
    end
  end)
end

-- window ------------------------------------------------------------------------------------------------------------
local COLS = { -- title, justify, x, width
  { "Lvl", "RIGHT", 24, 22 }, { "Type", "LEFT", 52, 86 }, { "Item", "LEFT", 142, 118 }, { "Price", "RIGHT", 262, 76 },
  { "Sell price", "RIGHT", 340, 76 }, { "ROI", "RIGHT", 420, 46 },
}
local BUY_X, BUY_W = 474, 112 -- the Buy button of a row (the Sweep button stands above it)
-- The list's order (6.12.2026, the owner: "sort the deals list on every column"): a click on a column's title sorts by
-- it, a second click the other way, a third back to the order found (db.dealSort = { col = i, desc = true/false }).
-- First click: level, type, name and price up; sell price and ROI down. Equal ones keep the order found.
local SORT_KEY = {
  function(r) return tonumber(r.g.reqLevel) or 0 end,
  function(r) return r.typeName or "" end,
  function(r) return (r.g.link and r.g.link:match("%[(.-)%]")) or r.g.name or "" end,
  function(r) return r.lo or 0 end,
  function(r) return r.sell or 0 end,
  function(r) return r.roi or 0 end,
}
local SORT_DESC = { false, false, false, false, true, true }
local function sortedDeals(list)
  local s = type(db) == "table" and type(db.dealSort) == "table" and db.dealSort or nil
  local key = s and SORT_KEY[s.col]
  if not key then return list end
  local out, at, k = {}, {}, {}
  for i, r in ipairs(list) do out[i], at[r], k[r] = r, i, key(r) end
  table.sort(out, function(a, b)
    local x, y = k[a], k[b]
    if x ~= y then if s.desc then return x > y else return x < y end end
    return at[a] < at[b]
  end)
  return out
end
NS.SortedDeals = function() return sortedDeals(NS.Deals and NS.Deals() or {}) end -- (for tests)

local function dealName(r)
  local id = r.g.id
  local n = r.g.link and r.g.link:match("%[(.-)%]")
  if not n or n == "" then n = r.g.name or (C_Item and C_Item.GetItemNameByID and C_Item.GetItemNameByID(r.g.id)) end
  return n
    or (C_Item and C_Item.GetItemNameByID and C_Item.GetItemNameByID(id)) or (GetItemInfo and GetItemInfo(id))
end

-- the name in the list: the suffix alone ("Gorilla", "Shadow Wrath" - kind, slot and level have their own columns),
-- the item's name without one; in the color of its quality
local function listName(r)
  local sfx = NS.SuffixName and NS.SuffixName(r.key)
  local name = sfx and (sfx:gsub("^of the ", ""):gsub("^of ", "")) or nil
  if not name or name == "" then name = dealName(r) or "?" end
  local q = r.g.quality and ITEM_QUALITY_COLORS and ITEM_QUALITY_COLORS[r.g.quality]
  return q and q.hex and (q.hex .. name .. "|r") or name
end

-- the name as listed, with its random bonus ("Conjurer's Hood of Frozen Wrath"); the plain item name only without one
local lastSearch -- the deal clicked last: a purchase soon after it is of that item
-- the purchases of this character, so that they do not count as sales of other players
local function hookBuys()
  local A = C_AuctionHouse
  if not (A and A.PlaceBid and hooksecurefunc) then return end
  hooksecurefunc(A, "PlaceBid", function(auctionID, amount)
    if not db then return end
    local key
    local ok, info = pcall(A.GetAuctionInfoByID, auctionID)
    if ok and type(info) == "table" and info.itemLink then key = variantKey(info.itemLink) end
    if not key and lastSearch and GetTime() - lastSearch.t < 300 then key = lastSearch.key end
    if not key then return end
    local rk = realmKey()
    db.buys[rk] = db.buys[rk] or {}
    table.insert(db.buys[rk], { key, tonumber(amount) or 0, time() })
  end)
end

-- buying from the list -------------------------------------------------------------------------------------------------
-- The Buy button of a row shows the price of the cheapest auction the search found for the deal; a click buys that
-- auction and no other (the game wants a click for every purchase) - by its auctionID at its price, nothing else.
-- Whether it was bought: the money (it goes down by the price) or the auction house's error (6.12.2026: no look-up
-- after each purchase any more - one query less each; the next click buys the next auction the search found). Only
-- when neither comes within BUY_CONFIRM s, the auctions are looked up again.
-- Stacked goods (commodities): a click asks the price of the units under the limit, a second click buys them - only
-- if the price is no more than the button showed.
local buying -- { key, r, name, step, t, left, bought, list, cands, ci, found, itemKey, commodity, n, expect, total,
--              pending, err, cheapest, why }
local BUY_WAIT = 8 -- seconds to wait for an answer of the auction house
NS.BUY_CONFIRM = 2.5 -- seconds for the money or an error to say whether a purchase went through
NS.BUY_LATE = 1.5 -- seconds the money still counts a purchase the auction house said no to (8.12.2026)
-- each purchase tried and how it went (6.12.2026, "many purchases fail"): db.buyLog, the last 500 - "time|key|auctionID|
-- price|outcome|ms to it|the deal's age (s)|the throttle ready at the click (1/0)|error"; outcome: money (bought - the
-- money went down), error (the auction house said no), look-bought / look-not (neither: looked up again - gone / still
-- there), no answer; tools/ahdata.py keeps them (blog), tools/timing.py sums them up
-- 8.12.2026: busy (a click the throttle turned away: nothing sent), money-late (bought after all, the money came after
-- the auction house's error), and a 10th field: the page of the search list its row came on (1, 2.. - RequestMore)
-- 9.12.2026 (the owner: "we must find out why so many buys fail - it was not like that before last night"): since
-- 8.12 ~22:00 the auction house's answers keep auctions already sold - our own purchases came back in 65-75 % of the
-- later answers, up to 995 s after (before: 0 of ~125) - and a click on one is error 4 (Blizzard's own Buy too). An
-- auction known to be gone - bought by us, or error 4 - is left out for GONE_FOR s: of the look-ups (Search.lua
-- readItem), the Buy list and Sell's prices (8.12-9.12 evenings: 30 of 92 failed clicks). db.gone[auctionID] = time()
-- (kept over a /reload)
NS.GONE_FOR = 7200
NS.GONE_BY = { money = true, ["money-late"] = true, ["look-bought"] = true } -- and error 4 (item not found)
NS.IsGone = function(id)
  local g = id and db and type(db.gone) == "table" and db.gone[id]
  if not g then return false end
  if time() - g < NS.GONE_FOR then return true end
  db.gone[id] = nil
  return false
end
NS.BuyLog = function(b, outcome, a)
  a = a or b.pending
  if not (db and a) then return end
  if a.id and (NS.GONE_BY[outcome] or outcome == "error" and tostring(b.err):find("(4)", 1, true)) then
    if type(db.gone) ~= "table" then db.gone = {} end
    local now = time()
    for id, t in pairs(db.gone) do if now - t >= NS.GONE_FOR then db.gone[id] = nil end end
    db.gone[a.id] = now
    if NS.GONE_BY[outcome] and NS.ExpLog then pcall(NS.ExpLog, b, a) end
  end
  if type(db.buyLog) ~= "table" then db.buyLog = {} end
  local L = db.buyLog
  L[#L + 1] = string.format("%d|%s|%s|%d|%s|%d|%d|%d|%s|%s", time(), b.key or "?", tostring(a.id), a.price or 0, outcome,
    math.floor(1000 * (GetTime() - (b.clickT or GetTime())) + 0.5), b.age or -1, b.thr and 1 or 0,
    (tostring(b.err or ""):gsub("|", "/")), tostring(b.r and b.r.page or ""))
  if #L > 550 then
    local drop = #L - 500
    for i = 1, #L - drop do L[i] = L[i + drop] end
    for i = #L, #L - drop + 1, -1 do L[i] = nil end
  end
end
-- 14.12.2026 (the owner: "we must compare what the model expected with what we got"): what each unit bought was
-- expected to bring, written the moment it is known bought (money, money-late, look-bought). db.plan says it per key
-- and its chance has been 0 since 4.12; this is per auction. db.expLog, the last EXP_KEEP lines (Pack.lua joins them,
-- tools/ahdata.py keeps them, table elog):
--   "time|key|auctionID|unit price|units|value|value capped|usual cheapest|sell price|hours|chance a post|each brings|
--    min profit|min ROI|sure|auctions of the key|left after ours|held/failed|k7|vendor|price from|where"
--   each brings: SellPlan's expected money a unit (after the cut, deposits and waiting); where: B the Buy list, F the
--   Sell page's buy first; held/failed: our units of the key before it (Rule.lua NS.Held)
NS.EXP_KEEP = 4000
NS.ExpLog = function(b, a)
  local r = b and b.r
  if not (db and r and a and a.id) then return end
  local x, key = r.exp or {}, r.key or b.key
  local v = x.v or r.worth
  local capped = v and NS.CapWorth and NS.CapWorth(key, v) or v
  local fair = NS.MarketFair and NS.MarketFair(key)
  local k7 = NS.Key7 and select(6, NS.Key7(key)) or ""
  local n0 = function(z) return z and string.format("%.0f", z) or "" end
  local line = table.concat({ time(), key or "?", tostring(a.id), n0(a.unit or a.price), a.q or 1, n0(v), n0(capped),
    n0(fair), n0(r.sell), r.hours or "", r.odds and string.format("%.3f", r.odds) or "", n0(x.each), n0(x.mp),
    x.mr and string.format("%.3f", x.mr) or "", tostring(r.conf or ""):sub(1, 1), x.n or "", r.others or "",
    (x.held or 0) .. "/" .. (x.failed or 0), k7, n0(x.vendor), x.src or "", r.buyFirst and "F" or "B" }, "|")
  if type(db.expLog) ~= "table" then db.expLog = {} end
  local L = db.expLog
  L[#L + 1] = line:gsub("~", "-")
  if #L > NS.EXP_KEEP + 500 then
    local drop = #L - NS.EXP_KEEP
    for i = 1, #L - drop do L[i] = L[i + drop] end
    for i = #L, #L - drop + 1, -1 do L[i] = nil end
  end
end
local BUY_BUSY = { search = true, pricing = true, buying = true }
local notBought
-- a message of the Buy button: in the window's status line (Search.lua), else in the chat
local function note(s) if NS.SetStatus then NS.SetStatus(s) else msg(s) end end

local function moneyShort(c)
  c = math.floor((c or 0) + 0.5)
  local g, s, k, t = math.floor(c / 10000), math.floor(c / 100) % 100, c % 100, {}
  if g > 0 then t[#t + 1] = g .. "g" end
  if s > 0 then t[#t + 1] = s .. "s" end
  if k > 0 or #t == 0 then t[#t + 1] = k .. "c" end
  return table.concat(t, " ")
end

-- the limit as the list shows it ("Buy up to" leaves out the copper from 1 gold on - rounded up, so the deal's own
-- auction is in it; 1.12.2026: rounded down, 1g 17s left out the 1g 17s xx c auction shown): nothing above that is bought
local function buyLimit(r)
  local c = math.floor(r.hi + 0.5)
  if c >= 10000 and c % 100 > 0 then c = c - c % 100 + 100 end
  return c
end

-- a look-up for the player (a purchase, a row shown): the moment the game's throttle is free, before the sweep's
-- queries (Send.lua), 5 s later regardless
local function whenReady(fn, id)
  NS.WhenFree(id or "buy", NS.PRIO.buy, fn, nil, 5)
end

local function waitFor(b, step)
  b.step, b.t = step, GetTime()
  local t = b.t
  C_Timer.After(BUY_WAIT, function()
    if buying == b and b.t == t and b.step == step then
      if b.pending then NS.BuyLog(b, "no answer") end
      b.step, b.why = "fail", b.pending and "no answer - look in your mail whether it was bought" or "no answer from the auction house"
      b.pending = nil
      note(b.why)
      refresh()
    end
  end)
end

local function searchKey(b)
  local c = b.cands and b.cands[b.ci]
  if not c then b.step, b.why = "fail", "not found on the auction house"; refresh(); return end
  local A = C_AuctionHouse
  b.itemKey = c.itemKey
  if b.commodity == nil then
    local ok, info = pcall(A.GetItemKeyInfo, c.itemKey)
    if ok and type(info) == "table" and info.isCommodity ~= nil then b.commodity = info.isCommodity and true or false end
  end
  waitFor(b, "search")
  whenReady(function()
    if buying ~= b or b.step ~= "search" then return end
    local order = Enum and Enum.AuctionHouseSortOrder
    local price, buyout = { sortOrder = order and order.Price or 0, reverseSort = false }, { sortOrder = order and order.Buyout or 4, reverseSort = false }
    local sorts = b.commodity == true and { price } or b.commodity == false and { buyout } or { price, buyout }
    if NS.AHTag then NS.AHTag("buylook") end
    if not pcall(A.SendSearchQuery, b.itemKey, sorts, true) then
      b.step, b.why = "fail", "the search failed"; refresh()
    end
  end)
end

-- the auctions of this variant at most the limit, cheapest first; how many of the variant there are at all, the
-- cheapest unit of it, and whether the auction just bought is still there
local function takeItems(b)
  local A, key = C_AuctionHouse, b.key
  local plain = key:match("^%d+:$") ~= nil
  local list, seen, cheapest, still = {}, 0, nil, false
  for i = 1, A.GetNumItemSearchResults(b.itemKey) or 0 do
    local a = A.GetItemSearchResultInfo(b.itemKey, i)
    if a and b.pending and a.auctionID == b.pending.id then still = true end
    if a and a.buyoutAmount and a.buyoutAmount > 0 and not a.containsOwnerItem and not NS.IsGone(a.auctionID) then
      local same
      if a.itemLink then same = variantKey(a.itemLink) == key else same = plain end
      if same then
        seen = seen + 1
        local q = (a.quantity and a.quantity > 0) and a.quantity or 1
        local unit = a.buyoutAmount / q
        if not cheapest or unit < cheapest then cheapest = unit end
        if unit <= buyLimit(b.r) then list[#list + 1] = { id = a.auctionID, price = a.buyoutAmount, q = q, unit = unit } end
      end
    end
  end
  table.sort(list, function(x, y) return x.unit < y.unit end)
  return list, seen, cheapest, still
end

local function gotItems(b)
  local ok, list, seen, cheapest, still = pcall(takeItems, b)
  if not ok then b.step, b.why = "fail", "could not read the auctions"; return end
  -- another key of the same item (another suffix): try the next
  if seen == 0 and not b.found and b.cands and b.ci < #b.cands then b.ci = b.ci + 1; searchKey(b); return end
  b.found = b.found or seen > 0
  if b.pending then
    NS.BuyLog(b, still and "look-not" or "look-bought")
    if not b.err and not still then b.bought, b.left = b.bought + b.pending.q, b.left - b.pending.q
    else note("Not bought" .. (b.err and (": " .. b.err) or "") .. ".") end
    b.pending, b.err = nil, nil
  end
  b.commodity, b.list, b.cheapest, b.why, b.gen = false, list, cheapest, nil, NS.BrowseGen or 0
  b.r.gen = b.gen -- its auctions as the game holds them now (another deal's click in between keeps them)
  if b.left <= 0 then b.step = "done"
  elseif #list > 0 then
    b.step = "ready"
    -- looked up for a click: the sweep waits for the next one (Search.lua busy - 8.12.2026, Sweep all: its next look-up
    -- took the throttle or its next suffix search let the auctions go before the click; 3-4 clicks a purchase)
    NS.buyReadyT = GetTime()
  elseif b.bought > 0 then b.step = "done"
  else
    b.step = "none"
    note((seen == 0 and "None of this suffix is up now" or ("None at " .. money(buyLimit(b.r)) .. " or less now"))
      .. (cheapest and (" - the cheapest is " .. money(cheapest)) or "") .. ".")
  end
  -- the deal's row: what is left of it
  b.r.list, b.r.bought, b.r.left = list, b.bought > 0 and b.bought or b.r.bought, b.left
end

-- stacked goods: the units at most the limit (as many as are still to buy) and what they cost together
local function takeCommodity(b)
  local A, id = C_AuctionHouse, b.r.g.id
  local n, cost, cheapest = 0, 0, nil
  for i = 1, A.GetNumCommoditySearchResults(id) or 0 do
    local a = A.GetCommoditySearchResultInfo(id, i)
    if a and a.unitPrice and a.unitPrice > 0 and not a.containsOwnerItem then
      if not cheapest or a.unitPrice < cheapest then cheapest = a.unitPrice end
      if a.unitPrice > buyLimit(b.r) or n >= b.left then break end
      local q = math.min(a.quantity or 0, b.left - n)
      n, cost = n + q, cost + q * a.unitPrice
    end
  end
  return n, cost, cheapest
end

local function gotCommodity(b)
  local ok, n, cost, cheapest = pcall(takeCommodity, b)
  if not ok then b.step, b.why = "fail", "could not read the auctions"; return end
  b.commodity, b.n, b.expect, b.cheapest, b.why = true, n, cost, cheapest, nil
  if b.left <= 0 then b.step = "done"
  elseif n > 0 then b.step = "ready"
  elseif b.bought > 0 then b.step = "done"
  else b.step = "none" end
end

local function startBuy(r)
  local old = buying
  if old and (old.step == "pricing" or old.step == "confirm") then pcall(C_AuctionHouse.CancelCommoditiesPurchase) end
  local b = { key = r.key, r = r, name = dealName(r), left = r.left or r.qty, bought = r.bought or 0, cands = { { itemKey = r.itemKey } }, ci = 1 }
  buying = b
  searchKey(b)
  refresh()
end

-- a purchase went through (the money went down by its price): off the list, the next one ready
local function boughtOne(b)
  local a = b.pending
  NS.BuyLog(b, "money")
  b.bought, b.left, b.pending, b.err = b.bought + a.q, b.left - a.q, nil, nil
  for i, x in ipairs(b.list or {}) do if x.id == a.id then table.remove(b.list, i); break end end
  b.step = (b.left > 0 and b.list and #b.list > 0) and "ready" or "done"
  b.r.list, b.r.bought, b.r.left = b.list, b.bought, b.left
  refresh()
end
-- it did not (the auction house said no - gone, bought by someone else): off the list, the next one ready
notBought = function(b)
  local a = b.pending
  NS.BuyLog(b, "error")
  note("Not bought" .. (b.err and (": " .. b.err) or "") .. ".")
  -- the money may still say it went through (PLAYER_MONEY, NS.BUY_LATE s): then it counts after all
  b.late = a and b.money0 and { a = a, money0 = b.money0, t = GetTime() } or nil
  b.pending, b.err = nil, nil
  for i, x in ipairs(b.list or {}) do if a and x.id == a.id then table.remove(b.list, i); break end end
  b.step = (b.left > 0 and b.list and #b.list > 0) and "ready" or (b.bought > 0 and "done" or "none")
  b.r.list = b.list
  refresh()
end

local function buyClick(r)
  local A = C_AuctionHouse
  if not (ahOpen and A and A.SendSearchQuery and A.PlaceBid) then note("Open the auction house first."); return end
  -- every click, also one that only looks the auctions up again: the sweep's queries wait BUY_HOLD s (Search.lua busy)
  NS.lastBuyClick = GetTime()
  local b = buying
  if not b or b.key ~= r.key or not (BUY_BUSY[b.step] or b.step == "ready" or b.step == "confirm") then
    if not (r.list and r.list[1] and (r.left or r.qty) > 0) then startBuy(r); return end
    -- the auctions the search found: the first click buys the cheapest at once
    if b and (b.step == "pricing" or b.step == "confirm") then pcall(A.CancelCommoditiesPurchase) end
    b = { key = r.key, r = r, name = dealName(r), left = r.left or r.qty, bought = r.bought or 0, itemKey = r.itemKey,
      cands = { { itemKey = r.itemKey } }, ci = 1, commodity = false, list = r.list, found = true, step = "ready", gen = r.gen }
    buying = b
  end
  -- its auctions looked up before the last suffix search: the game let them go, a purchase would fail without a word
  -- (6.12.2026: 6 of 6) - look them up again, the next click buys
  if b.step == "ready" and not b.commodity and (b.gen or 0) ~= (NS.BrowseGen or 0) then startBuy(r); return end
  if BUY_BUSY[b.step] then return end -- waiting for the auction house (the button shows "...")
  if b.step == "ready" and b.commodity then
    if GetMoney() < b.expect then note("Not enough gold."); return end
    if NS.AHTag then NS.AHTag("cbuy") end
    if pcall(A.StartCommoditiesPurchase, r.g.id, b.n) then waitFor(b, "pricing") else b.step, b.why = "fail", "the purchase failed" end
  elseif b.step == "ready" then
    local a = b.list[1]
    if not a or a.unit > buyLimit(r) then startBuy(r); return end
    if GetMoney() < a.price then note("Not enough gold."); return end
    -- (the auction house still busy with the last query: this click would be dropped - click again in a moment)
    local thr = not A.IsThrottledMessageSystemReady or A.IsThrottledMessageSystemReady()
    if not thr then
      -- (logged since 8.12.2026: such clicks were not counted)
      b.clickT, b.thr, b.age = GetTime(), false, time() - (r.at or time())
      NS.BuyLog(b, "busy", a)
      note("The auction house is busy - click again.")
      return
    end
    lastSearch = { key = b.key, t = GetTime() }
    b.pending, b.err, b.money0, b.clickT, b.thr, b.age, b.late = a, nil, GetMoney(), GetTime(), thr, time() - (r.at or time()), nil
    waitFor(b, "buying")
    if NS.AHTag then NS.AHTag("bid") end
    pcall(A.PlaceBid, a.id, a.price) -- this auction at this price, nothing else
    -- neither the money nor an error said it: look again - whether it was bought, and what is left
    C_Timer.After(NS.BUY_CONFIRM, function()
      if buying ~= b or b.step ~= "buying" or b.pending ~= a then return end
      if b.err then notBought(b) else searchKey(b) end
    end)
  elseif b.step == "confirm" then
    if GetMoney() < b.total then note("Not enough gold."); return end
    waitFor(b, "buying")
    if NS.AHTag then NS.AHTag("cconfirm") end
    if not pcall(A.ConfirmCommoditiesPurchase, r.g.id, b.n) then b.step, b.why = "fail", "the purchase failed" end
  end
  refresh()
end

-- the Sell page (8.12.2026): a cheaper auction of a key we sell, bought before ours goes up - r as a deal of the list
-- (key, itemKey, list, qty, hi, gen, g), one purchase a click
NS.BuyClick = function(r) buyClick(r) end
NS.BuyingRow = function() return buying and buying.r, buying and buying.step end

-- whether a click on a deal's Buy button buys at once (8.12.2026, the owner: "show on each Buy button whether its look-up
-- is done"): a green tick - the game holds its auctions (looked up after the last suffix search); a yellow ? - a suffix
-- search let them go, the first click looks them up again, the next buys. Stacked goods: nothing (looked up each time).
NS.ReadyMark = function(r)
  local b, gen = buying, nil
  if b and b.key == r.key and b.step == "ready" and not b.commodity then gen = b.gen
  elseif r.list and r.list[1] and not (r.g and r.g.commodity) and not (b and b.key == r.key and b.commodity) then gen = r.gen
  else return "" end
  return (gen or 0) == (NS.BrowseGen or 0) and "|TInterface\\RaidFrame\\ReadyCheck-Ready:11:11|t "
    or "|TInterface\\RaidFrame\\ReadyCheck-Waiting:11:11|t "
end

local function buyLabel(r)
  local b = buying
  if not (b and b.key == r.key) then
    if r.list and r.list[1] and (r.left or r.qty) > 0 then return NS.ReadyMark(r) .. "Buy " .. moneyShort(r.list[1].price) end
    return (r.bought or 0) > 0 and ("|cff40ff40Bought " .. r.bought .. "|r") or "|cffff5050None|r"
  end
  if BUY_BUSY[b.step] then return "..." end
  if b.step == "ready" then return NS.ReadyMark(r) .. "Buy " .. moneyShort(b.commodity and b.expect or b.list[1].price) end
  if b.step == "confirm" then return "OK " .. moneyShort(b.total) end
  if b.step == "done" then return "|cff40ff40Bought " .. b.bought .. "|r" end
  if b.step == "none" then return "|cffff5050None|r" end
  return "Retry"
end

local buyEv = CreateFrame("Frame")
for _, e in ipairs({ "ITEM_SEARCH_RESULTS_UPDATED",
  "COMMODITY_SEARCH_RESULTS_UPDATED", "COMMODITY_PRICE_UPDATED", "COMMODITY_PRICE_UNAVAILABLE", "COMMODITY_PURCHASE_SUCCEEDED",
  "COMMODITY_PURCHASE_FAILED", "AUCTION_HOUSE_SHOW_ERROR", "UI_ERROR_MESSAGE", "AUCTION_HOUSE_CLOSED", "PLAYER_MONEY",
  "AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED" }) do
  pcall(buyEv.RegisterEvent, buyEv, e) -- an event this client does not know must not stop the rest
end
buyEv:SetScript("OnEvent", function(_, e, a1, a2)
  local b = buying
  if e == "AUCTION_HOUSE_CLOSED" then buying = nil; C_Timer.After(0, refresh); return end
  if not b then return end
  if e == "ITEM_SEARCH_RESULTS_UPDATED" then
    local k = b.itemKey
    -- by the item alone: the answer may carry another item level or suffix than asked - read under the key it has
    if b.step ~= "search" or not k or type(a1) ~= "table" or a1.itemID ~= k.itemID then return end
    b.itemKey = a1
    gotItems(b); refresh()
  elseif e == "COMMODITY_SEARCH_RESULTS_UPDATED" then
    if b.step ~= "search" or a1 ~= b.r.g.id then return end
    gotCommodity(b); refresh()
  elseif e == "COMMODITY_PRICE_UPDATED" then
    if b.step ~= "pricing" then return end
    if a2 and a2 <= b.expect then b.total, b.step = a2, "confirm"
    else
      pcall(C_AuctionHouse.CancelCommoditiesPurchase)
      note("The price went up to " .. money(a2 or 0) .. " - nothing bought.")
      searchKey(b) -- shows the new price
    end
    refresh()
  elseif e == "COMMODITY_PRICE_UNAVAILABLE" or e == "COMMODITY_PURCHASE_FAILED" then
    if b.step == "pricing" or b.step == "buying" then b.step, b.why = "fail", "the purchase failed"; refresh() end
  elseif e == "COMMODITY_PURCHASE_SUCCEEDED" then
    if b.step == "buying" and b.commodity then
      b.bought, b.left = b.bought + b.n, b.left - b.n
      searchKey(b) -- what is left
      refresh()
    end
  elseif e == "AUCTION_HOUSE_SHOW_ERROR" then
    -- not bought, at once (8.12.2026: before, after BUY_CONFIRM - 2.5 s; 23 of 24 such auctions were never seen again,
    -- gone to someone else); its code in the buy log. (The money still counts it for NS.BUY_LATE s - PLAYER_MONEY.)
    if b.step == "buying" and b.pending then
      b.err = "the auction house said no (" .. tostring(a1) .. ")"
      notBought(b)
    end
  elseif e == "UI_ERROR_MESSAGE" then
    if b.step == "buying" and b.pending then b.err = type(a2) == "string" and a2 or "the auction house said no" end
  elseif e == "AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED" then
    if b.step == "buying" and b.pending then b.err = "dropped by the auction house's throttle" end
  elseif e == "PLAYER_MONEY" then
    if b.step == "buying" and b.pending and b.money0 and not b.commodity and GetMoney() <= b.money0 - b.pending.price then
      boughtOne(b)
    elseif b.late and b.step ~= "buying" and GetTime() - b.late.t < NS.BUY_LATE and GetMoney() <= b.late.money0 - b.late.a.price then
      -- bought after all: the error was not this purchase's
      local L = b.late
      b.late = nil
      b.bought, b.left = b.bought + L.a.q, b.left - L.a.q
      b.r.bought, b.r.left = b.bought, b.left
      if b.left <= 0 then b.step = "done" end
      NS.BuyLog(b, "money-late", L.a)
      refresh()
    end
  end
end)
NS.IsBuying = function() -- searching or buying now (not done, failed or waiting for a click)
  local st = buying and buying.step
  return st == "search" or st == "buying" or st == "pricing" or st == "confirm"
end

-- The sweep's last step (8.12.2026, the owner: "after Sweep all nearly every purchase takes two clicks - Sweep always
-- buys at the first"): each suffix search lets the game forget the auctions looked up before it (r.gen), so the deals
-- of every suffix but the last were looked up again by their first click. Now, when a sweep ends or is stopped, those
-- deals are looked up again, one query each, the most profit first - look-ups of other items keep them (6.12.2026) -
-- and the first click buys. It waits while a search runs or the player buys (NS.SweepBusy, Search.lua), and stops at a
-- suffix search. A deal its look-up does not find stays as it was: its click looks it up as before.
do
  local R -- { list = deals left, job = { r, itemKey, t, gen } }
  local ticker
  local function stale(r)
    local a = r.list and r.list[1]
    return a and (r.left or r.qty) > 0 and r.itemKey and not (r.g and r.g.commodity)
      and (r.gen or 0) ~= (NS.BrowseGen or 0) and time() - (r.at or 0) <= NS.BUY_FRESH and a.price <= GetMoney()
  end
  local function stop() R = nil; if ticker then ticker:Cancel(); ticker = nil end end
  local function answer(key)
    local j = R and R.job
    if not (j and type(key) == "table" and key.itemID == j.itemKey.itemID) then return end
    R.job = nil
    if (NS.BrowseGen or 0) ~= j.gen then return end -- a suffix search in between: let go again
    local r = j.r
    local ok, list = pcall(takeItems, { key = r.key, itemKey = key, r = r })
    if ok and type(list) == "table" and #list > 0 then r.list, r.gen = list, j.gen; refresh() end
  end
  local function pump()
    if not R then return stop() end
    local A = C_AuctionHouse
    if not (ahOpen and A and A.SendSearchQuery) then return stop() end
    if R.job then
      if GetTime() - R.job.t < 1 then return end
      local n = A.GetNumItemSearchResults and A.GetNumItemSearchResults(R.job.itemKey) or 0
      if n > 0 then answer(R.job.itemKey) end -- (a list may come without an event - Search.lua POLL)
      if R.job and GetTime() - R.job.t < 3 then return end
      R.job = nil
    end
    if NS.SweepBusy and NS.SweepBusy() or buying and BUY_BUSY[buying.step] then return end
    if not NS.Free() then return end -- (the throttle, and nothing of the game's queued - Send.lua)
    local r
    while R.list[1] and not r do
      local x = table.remove(R.list, 1)
      if stale(x) and not (buying and buying.r == x) then r = x end
    end
    if not r then return stop() end
    R.job = { r = r, itemKey = r.itemKey, t = GetTime(), gen = NS.BrowseGen or 0 }
    local order = Enum and Enum.AuctionHouseSortOrder
    if NS.AHTag then NS.AHTag("relook") end
    if not pcall(A.SendSearchQuery, r.itemKey, { { sortOrder = order and order.Buyout or 4, reverseSort = false } }, true) then R.job = nil end
  end
  local f = CreateFrame("Frame")
  f:RegisterEvent("ITEM_SEARCH_RESULTS_UPDATED")
  f:SetScript("OnEvent", function(_, _, key) answer(key) end)
  NS.RefreshDeals = function()
    local list = {}
    for _, r in ipairs(NS.Deals and NS.Deals() or {}) do
      if stale(r) then
        list[#list + 1] = r
        r.relook = ((r.profit or 0) + (r.cost or 0)) / math.max(1, r.qty or 1) - r.list[1].unit
      end
    end
    if #list == 0 then return end
    table.sort(list, function(x, y) return x.relook > y.relook end)
    R = { list = list }
    if not ticker then ticker = C_Timer.NewTicker(0.2, pump) end
  end
  NS.StopRefresh = stop
end

-- The one button (6.12.2026, the owner: "one button to sweep and buy - I buy everything we find"; Search.lua's Sweep
-- button): a deal ready to buy -> its cheapest auction, as the row's Buy button would (a click a purchase); else a sweep.
-- The deal: of those found in the last NS.BUY_FRESH s with an auction left, the most profit on its next auction (what a
-- unit brings - the sell analysis - less its price) first.
NS.BUY_FRESH = 1800 -- (6.12.2026: 600 -> 1800 with Sweep all - deals bought later; one gone shows at its look-up)
NS.NextDeal = function()
  local best, bp, n, now = nil, nil, 0, time()
  for _, r in ipairs(NS.Deals and NS.Deals() or {}) do
    local a = r.list and r.list[1]
    if a and (r.left or r.qty) > 0 and now - (r.at or 0) <= NS.BUY_FRESH and not r.g.commodity and a.price <= GetMoney()
      and not (buying and buying.r == r and (buying.step == "none" or buying.step == "fail")) then
      n = n + 1
      local p = ((r.profit or 0) + (r.cost or 0)) / math.max(1, r.qty or 1) - a.unit
      -- the deal just looked up again for a click first: another one now would be looked up again too (8.12.2026)
      if buying and buying.r == r and buying.step == "ready" then p = math.huge end
      if not best or p > bp then best, bp = r, p end
    end
  end
  return best, n
end
NS.MainClick = function()
  if not ahOpen or NS.IsBuying() and not (buying and buying.step == "confirm") then return end
  if buying and buying.step == "confirm" then buyClick(buying.r); return end
  local r = NS.NextDeal()
  if r then buyClick(r) elseif NS.StartSweep and not (NS.Sweeping and NS.Sweeping()) then NS.StartSweep() end
end
-- its text and whether it can be clicked (sweeping: a sweep runs; canSweep: one could start); nil: Search.lua decides
NS.MainLabel = function(sweeping, canSweep)
  if not ahOpen then return "Sweep", false end
  if buying and buying.step == "confirm" then return "OK " .. moneyShort(buying.total), true end
  if NS.IsBuying() then return "...", false end
  local r, n = NS.NextDeal()
  if r then
    local c = r.list[1].price
    local p = c >= 10000 and string.format("%dg%02d", math.floor(c / 10000), math.floor(c / 100) % 100)
      or c >= 100 and (math.floor(c / 100) .. "s") or (c .. "c")
    -- grey while the game's throttle is busy - a click then would be turned away (8.12.2026; Record.lua tells the
    -- button when it goes free)
    local A = C_AuctionHouse
    local free = not (A and A.IsThrottledMessageSystemReady) or A.IsThrottledMessageSystemReady()
    return NS.ReadyMark(r) .. "Buy " .. p .. (n > 1 and (" (" .. n .. ")") or ""), free and true or false
  end
  if sweeping then return "Sweeping...", false end
  return "Sweep", canSweep and true or false
end

-- a click on a row: the auctions of that very item (and suffix) in the auction house - to see the prices around it
local function showItem(r)
  local ah = AuctionHouseFrame
  -- the key of the search list's row, as a click there gives it (the key an answer comes with may carry another item
  -- level or suffix - the auction house's page then stays empty, 3.12.2026)
  local key = r.rowKey or r.itemKey
  if not (ahOpen and ah and ah:IsShown() and key) then note("Open the auction house first."); return end
  local ok = pcall(function()
    local info = C_AuctionHouse.GetItemKeyInfo(key)
    if info and ah.SelectBrowseResult then ah:SelectBrowseResult({ itemKey = key, minPrice = r.lo })
    else
      ah:SetDisplayMode(AuctionHouseFrameDisplayMode.ItemBuy)
      ah.ItemBuyFrame:SetItemKey(key)
    end
  end)
  if not ok then note("Could not show the item in the auction house."); return end
  -- the item's page does not ask for its auctions by itself (3.12.2026: the page came, its list stayed empty)
  whenReady(function()
    local order = Enum and Enum.AuctionHouseSortOrder
    if NS.AHTag then NS.AHTag("show") end
    pcall(C_AuctionHouse.SendSearchQuery, key, { { sortOrder = order and order.Buyout or 4, reverseSort = false } }, true)
  end, "show")
end
-- the auctions of an item key in the auction house's own list (the Sell page's rows, 5.12.2026); lo: a price for the
-- commodity page (nil: none)
NS.ShowItem = function(itemKey, lo) showItem({ itemKey = itemKey, lo = lo or 0 }) end

-- How sure the price list is, and how fast it sells: the chance an auction sells before it runs out (the sell model,
-- PRM.SELL_B / AHDealsPrices.sell, the private sellmodel.py). info: valueOf's (the sales seen, the API's spread); o: copies
-- (the others out; nil: not known - taken as 2, 0: none), price and worth (none: at the worth), cheapest (the cheapest
-- other), hours (2, 8 or 24; nil: 24), at (when posted; nil: now). Returns the chance and the sales seen.
-- (3.12.2026: how far from the value things sold was about 20 % whatever was known of the key - the price cannot be
-- known better than that; whether it sells can: 11 % to 90 %)
local paceCache = {}
local function paceTerm(hours, at)
  local H = type(AHDealsPrices) == "table" and type(AHDealsPrices.hours) == "table" and #AHDealsPrices.hours == 24
    and AHDealsPrices.hours or nil
  if not H then return 0 end
  local h0 = tonumber(date("%H", at)) or 0
  local ck = h0 * 100 + hours
  if paceCache.H ~= H then paceCache = { H = H } end
  if not paceCache[ck] then
    local s, n = 0, math.max(1, math.floor(hours))
    for k = 0, n - 1 do s = s + (tonumber(H[(h0 + k) % 24 + 1]) or 1) end
    paceCache[ck] = math.log(s / n)
  end
  return paceCache[ck]
end
-- The sell model's second form (the private sellmodel2.py, 7.12.2026 - facit.py, the API's suffix auctions: log loss
-- 0.475 against 0.511 for the form below; our posts 0.563 against 0.611): its 11 and what they lacked - the key's
-- auctions that ended in the last 48 h (AHDealsPrices.recent: "sold|ran out|the run that ran out since the last
-- sale|sold prices|ran-out prices", the newest 10 each), its item's with any suffix (AHDealsPrices.ritems: "sold|ran
-- out"), our own mails of the key in the last 72 h (NS.OurMails) and the copies out under or at the price. sell2: 26
-- coefficients in the order of sellmodel2.NAMES. Suffix keys only (what it was fit on); o.key tells the key.
do -- (a block of its own: the file's main chunk is at Lua's 200 locals)
local recentCache, mailCache = {}, {}
local function recentOf(P, key)
  if recentCache.P ~= P then recentCache = { P = P } end
  local r = recentCache[key]
  if r == nil then
    r = false
    local s = type(P.recent) == "table" and P.recent[key]
    local ns, ne, fail, sp, ep = tostring(s or ""):match("^(%d+)|(%d+)|(%d+)|([%d,]*)|([%d,]*)$")
    if ns then
      r = { ns = tonumber(ns), ne = tonumber(ne), fail = tonumber(fail), sold = {}, exp = {} }
      for x in sp:gmatch("%d+") do r.sold[#r.sold + 1] = tonumber(x) end
      for x in ep:gmatch("%d+") do r.exp[#r.exp + 1] = tonumber(x) end
      table.sort(r.sold)
    end
    recentCache[key] = r
  end
  return r or nil
end
-- what a unit of a key has come to so far (8.12.2026, "do we lose money on reposts?"): paid = what the newest one we
-- bought cost each, fails = ours that ran out since, lost = their deposits (24 h each: 3 x NS.Deposit8), net = 95 % of
-- price less both, dep = one more deposit. nil when we did not buy it. (A median sold flip of ours cleared 7 deposits;
-- after 3+ failures 24 % of them lost money.)
local flipCache = {}
function NS.FlipSoFar(key, price, vendor)
  local L = type(db.log) == "table" and db.log[realmKey()]
  if type(L) ~= "table" or not key then return nil end
  if flipCache.n ~= #L or flipCache.last ~= L[#L] then
    local map = {}
    for _, e in ipairs(L) do
      local k = e[3]
      if k and e[1] == "B" then map[k] = { (tonumber(e[6]) or 0) / math.max(1, tonumber(e[5]) or 1), 0 }
      elseif k and e[1] == "E" and map[k] then map[k][2] = map[k][2] + 1 end
    end
    flipCache = { n = #L, last = L[#L], map = map }
  end
  local f = flipCache.map[key]
  if not f or f[1] <= 0 then return nil end
  local d8 = NS.Deposit8(vendor)
  local dep = d8 and 3 * d8 or 0
  local lost = f[2] * dep
  return { paid = f[1], fails = f[2], lost = lost, dep = dep, net = price and (0.95 * price - f[1] - lost) or nil }
end

-- our mails of a key, as sellmodel2 counts them (mail_events, Hist.mails): expired (E) since our last sale of it (7 days
-- at most), and sold in the last 72 h - X, or a mail S with no X of the key in the 3 h before it (sold while the auction
-- house was closed). Returns expired, sold.
function NS.OurMails(key, now)
  now = now or time()
  local L = type(db.log) == "table" and db.log[realmKey()]
  if type(L) ~= "table" or not key then return 0, 0 end
  local ck = #L .. ":" .. math.floor(now / 60)
  if mailCache.ck ~= ck then
    mailCache = { ck = ck }
    -- E: the run since our last sale of it, 7 days back at most (8.12.2026 - sellmodel2 OWN_RUN; before: the E in the
    -- last 72 h, which forgot a run's start: a 10th failure looked like a 3rd); X/S: the sales in the last 72 h
    local i = #L
    while i > 1 and (tonumber(L[i - 1][2]) or 0) >= now - 7 * 86400 - 3 * 3600 do i = i - 1 end
    local lastX = {}
    for j = i, #L do
      local e = L[j]
      local kind, t, k = e[1], tonumber(e[2]) or 0, e[3]
      if k and t < now then
        local inWin = t >= now - 72 * 3600
        local c = mailCache[k] or { 0, 0 }
        if kind == "E" then
          if t >= now - 7 * 86400 then c[1] = c[1] + 1 end
        elseif kind == "X" then
          lastX[k] = t
          c[1] = 0
          if inWin then c[2] = c[2] + 1 end
        elseif kind == "S" and not (lastX[k] and t - lastX[k] <= 3 * 3600) then
          c[1] = 0
          if inWin then c[2] = c[2] + 1 end
        end
        mailCache[k] = c
      end
    end
  end
  local c = mailCache[key]
  if c then return c[1], c[2] end
  return 0, 0
end
local function hasSell2(P, key)
  return type(P.sell2) == "table" and #P.sell2 == 26 and type(key) == "string" and key:find("::%d") ~= nil
end
NS.HasSell2 = function(key) return hasSell2(type(AHDealsPrices) == "table" and AHDealsPrices or {}, key) end
local function sellOdds2(P, o, sales, apiN, spread)
  local B, key = P.sell2, o.key
  local x = o.x or PRM.VALUE_X
  local price = (o.price and o.price > 0) and o.price or o.worth
  local value = o.worth / x -- (the model is fit on the price list before VALUE_X)
  local ratio = math.log(price / value)
  local copies, c = o.copies or 2, o.cheapest
  local hours = o.hours or 24
  local r = recentOf(P, key) or { ns = 0, ne = 0, fail = 0, sold = {}, exp = {} }
  local sge, ele = 0, 0
  for _, p in ipairs(r.sold) do if p >= price * 0.98 then sge = sge + 1 end end
  for _, p in ipairs(r.exp) do if p <= price * 1.02 then ele = ele + 1 end end
  local rel = #r.sold > 0 and math.log(price / r.sold[math.floor(#r.sold / 2) + 1]) or 0
  local item = tonumber(key:match("^(%d+)"))
  local si, ei = tostring(type(P.ritems) == "table" and P.ritems[item] or ""):match("^(%d+)|(%d+)$")
  local ourE, ourX = NS.OurMails(key, o.at)
  -- the copies out: only the cheapest and how many are known here - one under or at the price when the cheapest is
  local cheaper = (c and copies > 0 and c < price) and 1 or 0
  local same = (c and copies > 0 and c >= price * 0.99 and c <= price * 1.01) and 1 or 0
  local f = { 1, math.log(1 + sales), math.log(1 + math.max(0, copies)),
    (apiN >= 2 and spread and spread > 0.3) and 1 or 0, ratio, math.max(0, ratio),
    (c and c > 0 and copies > 0) and math.max(0, math.log(price / c)) or 0, copies == 0 and 1 or 0,
    hours == 2 and 1 or 0, hours == 24 and 1 or 0, paceTerm(hours, o.at or time()),
    math.log(1 + ourE), math.log(1 + ourX), math.log(1 + r.ns), math.log(1 + r.ne), math.log(1 + sge),
    math.log(1 + ele), rel, math.log(1 + r.fail), math.log(1 + cheaper), math.min(0, ratio + 0.3),
    math.max(0, ratio - 0.3), math.max(0, ratio - 0.7), math.log(1 + same), math.log(1 + (tonumber(si) or 0)),
    math.log(1 + (tonumber(ei) or 0)) }
  local z = 0
  for i = 1, 26 do z = z + (tonumber(B[i]) or 0) * f[i] end
  return 1 / (1 + math.exp(-math.max(-30, math.min(30, z))))
end
NS.SellOdds2 = sellOdds2
end

function NS.SellOdds(info, o)
  o = o or {}
  local c = {}
  for x in (tostring(info or ""):match("^[^|]*|[^|]*|[^|]*|[^|]*|[^|]*|([%d/]+)") or ""):gmatch("%d+") do c[#c + 1] = tonumber(x) end
  if #c == 0 then return nil end
  local sales, apiN = (c[1] or 0) + (c[3] or 0) + (c[4] or 0), c[3] or 0
  local spread = tonumber(tostring(info):match("|([%d.]*)$") or "")
  local P = type(AHDealsPrices) == "table" and AHDealsPrices or {}
  if NS.HasSell2(o.key) and o.worth and o.worth > 0 then return NS.SellOdds2(P, o, sales, apiN, spread), sales end
  local B = type(P.sell) == "table" and #P.sell == 11 and P.sell or PRM.SELL_B
  -- (the model is fit on the price list before VALUE_X: the worth without it)
  local ratio = (o.price and o.worth and o.worth > 0 and o.price > 0) and math.log(o.price * (o.x or PRM.VALUE_X) / o.worth) or 0
  local over = (o.price and o.cheapest and o.cheapest > 0 and o.price > 0) and math.max(0, math.log(o.price / o.cheapest)) or 0
  local hours = o.hours or 24
  local z = B[1] + B[2] * math.log(1 + sales) + B[3] * math.log(1 + math.max(0, o.copies or 2))
    + B[4] * ((apiN >= 2 and spread and spread > 0.3) and 1 or 0) + B[5] * ratio + B[6] * math.max(0, ratio) + B[7] * over
    + B[8] * (o.copies == 0 and 1 or 0) + B[9] * (hours == 2 and 1 or 0) + B[10] * (hours == 24 and 1 or 0)
    + B[11] * paceTerm(hours, o.at or time())
  return 1 / (1 + math.exp(-z)), sales
end
-- The Sell page's post: of the prices (o.prices) and durations (durs, hours) the one with the most expected (PRM
-- SELL_TEMPO): 95 % of the price - the deposits of the posts that run out (dep8: an 8 hour post's; 2 h a quarter,
-- 24 h 3 x) - SELL_TEMPO x the price per day until it sells (each post that runs out: its hours, at least SELL_GAP -
-- the next round of posting). o: as NS.SellOdds. Returns { price, hours, odds } or nil.
function NS.BestPost(info, o, durs, dep8)
  local best
  for _, h in ipairs(durs) do
    local dep = (dep8 or 0) * (h == 2 and 0.25 or h == 24 and 3 or 1)
    for _, p in ipairs(o.prices or {}) do
      local q = NS.SellOdds(info, { copies = o.copies, price = p, worth = o.worth, cheapest = o.cheapest, hours = h, x = o.x,
        key = o.key })
      if q and q > 0.01 then
        -- (in the post that sells: a quarter of its hours - sales come early, 3.12.2026: of the 24 h posts 35 % sold by
        -- 8 h, 44 % by 12 h)
        local days = ((1 / q - 1) * math.max(h, PRM.SELL_GAP) + h / 4) / 24
        local e = 0.95 * p - dep * (1 - q) / q - PRM.SELL_TEMPO * p * days
        if not best or e > best.e then best = { e = e, price = p, hours = h, odds = q } end
      end
    end
  end
  return best
end
-- what an 8 hour post costs: our posts' share of the vendor price x its vendor price (nil: not known)
function NS.Deposit8(vendor)
  local f = depositFactor(realmKey())
  return f and vendor and vendor > 0 and f * vendor or nil
end

-- 24 h always (6.12.2026, "always 24 h"): an 8 h post of ours sold 17-29 % when posted 23-02, 36-73 % by day - the
-- buyers come 17-23 (1.5-2 x the mean), hardly 02-06 (0.1-0.3 x); fit on our 1586 posts, a 24 h post sells about 71 %
-- whenever it goes up, an 8 h one 27-57 %, and the deposit is 3.7 % of the price (24 h: 3 x): 24 h pays more at every
-- hour, the night most. (Before, NS.BestPost's waiting, SELL_TEMPO, chose 8 h; the log's 24 h posts of 29-30.11 ran 8 h.)
-- The one sell analysis, for the Buy and the Sell page alike (5.12.2026: the Buy page judged by "its worth, or just under
-- the next auction", the Sell page by NS.BestPost - two answers to one question): what a unit brings if posted now,
-- against what else is out.
-- The worth: NS.Value's, at most the usual cheapest when over FAIR_CAP x that (Market.lua's fair - NS.CapWorth).
-- The price: the cheapest other (no undercut - 1.12.2026), at most the worth; then of that and down to 80 % of the
-- worth, the price and duration with the most expected (NS.BestPost).
-- cheapest: the cheapest other out (nil: none, or not known); copies: the others out (nil: not known); vendor: what a
-- vendor pays (nil: db.vendor[id]); durs: the durations (nil: 24 h - 6.12.2026, see below). Returns nil without a worth, else
-- { worth, capped, top (the price to start from), price, hours, odds, e (what a unit brings, expected: after the cut,
-- the deposits of the posts that run out and the waiting), status "ready" / "guard" (the cheapest far under the worth:
-- a deal, soon bought - wait for it to go) / "vendor" (a vendor pays about as much), src "lowest" / "worth" / "none" /
-- "faster" (under the cheapest, to sell sooner) / "test" (the price trial's higher price) / "lift" (SELL_LIFT: the first post, nothing cheaper close), arm (the price trial's:
-- "near:1.2" - the case and the price x the worth; nil: not in it), trial (NS.TrialPick's) }
-- first: the first post of it since its last sale (none of ours ran out since - the Sell page; nil: the Buy page,
-- never in the trial: a deal is judged at the plain price)
--
-- The price trial (5.12.2026, measured and adjusted with each mail): a first post where nothing cheaper sits close -
-- none out ("none"), the cheapest other 1.1 - 1.3 x its worth ("near"), 1.3 x and more ("far") - goes at one of
-- SELL_ARMS x its worth (1: the plain price; never over the cheapest). What each brings: of its posts in the log (the
-- last SELL_WINDOW days; our posts from before too, by their price against their value) the share sold, x 95 % of the
-- price, and what is left x SELL_FALL (what a unit brought after its first post ran out). The price is drawn by how
-- likely it is the best (at least SELL_EXPLORE each, to keep measuring as the market moves), the same for an item
-- within the hour. (5.12.2026: first posts at the worth sold 67 %, and a unit whose first post ran out brought 0.72 x
-- the worth in the end; over all the worth brought the most - with the cheapest other far over ours it was not known)
function NS.TrialCase(worth, cheapest)
  if not cheapest then return "none" end
  local g = cheapest / worth
  if g >= 1.3 then return "far" elseif g >= 1.1 then return "near" end
end
-- the arm of a logged post (its ctx: "cheapest|usual|value|...|arm"): its case and the index of its price in SELL_ARMS
-- - as logged, or (before) by its price against the value; nil: none
function NS.TrialCell(ctx, price)
  local f = {}
  for x in (ctx .. "|"):gmatch("([^|]*)|") do f[#f + 1] = x end
  local case, m = (f[8] or ""):match("^(%a+):([%d.]+)$")
  if not case then
    local v, live = tonumber(f[3]), tonumber(f[1])
    if not v or v <= 0 or not price or price <= 0 or (live and price > live) then return nil end
    case, m = NS.TrialCase(v, live), price / v
    if not case then return nil end
  end
  m = tonumber(m)
  for i, a in ipairs(PRM.SELL_ARMS) do
    if math.abs(m / a - 1) <= 0.04 then return case .. ":" .. i end
  end
end
-- of the log (the last SELL_WINDOW days, first posts): { ["near:2"] = { posts done, sold } }
function NS.TrialStats()
  local rk = realmKey()
  local log = db and db.log and db.log[rk] or {}
  local c = NS.trialCache
  if c and c.rk == rk and c.n == #log and c.last == log[#log] then return c.cells, c end
  local cells, open, since, from = {}, {}, {}, time() - PRM.SELL_WINDOW * 86400
  for _, e in ipairs(log) do
    local kind, name = e[1], e[4]
    if name and kind == "P" then
      local cell = (since[name] or 0) == 0 and (tonumber(e[2]) or 0) >= from and (tonumber(e[5]) or 1) == 1
        and type(e[15]) == "string" and NS.TrialCell(e[15], tonumber(e[6])) or false
      open[name] = open[name] or {}
      table.insert(open[name], cell)
    elseif name and (kind == "S" or kind == "E") then
      since[name] = kind == "S" and 0 or (since[name] or 0) + 1
      local o = open[name]
      local cell = o and #o > 0 and table.remove(o, 1)
      if cell then
        local t = cells[cell] or { 0, 0 }
        cells[cell] = t
        t[1], t[2] = t[1] + 1, t[2] + (kind == "S" and 1 or 0)
      end
    end
  end
  c = { rk = rk, n = #log, last = log[#log], cells = cells, probs = {} }
  NS.trialCache = c
  return cells, c
end
-- each arm (arms: { { i = its index in SELL_ARMS, r = its price x the worth } }) in a case: q (the share sold, its
-- posterior: a Beta with the prior SELL_PRIOR_N posts at the worth's share less SELL_SLOPE per log of the price), sd,
-- n and s (posts and sold), e (what a unit brings x the worth) and p (how likely it is the best, at least SELL_EXPLORE)
function NS.TrialProbs(case, arms)
  local cells = NS.TrialStats()
  local N, F = PRM.SELL_PRIOR_N, PRM.SELL_FALL
  local b = cells[case .. ":1"] or { 0, 0 }
  local q1 = (b[2] + PRM.SELL_QBASE * N) / (b[1] + N)
  local L1 = math.log(q1 / (1 - q1))
  for _, a in ipairs(arms) do
    local t = cells[case .. ":" .. a.i] or { 0, 0 }
    local qp = a.i == 1 and PRM.SELL_QBASE or 1 / (1 + math.exp(-(L1 - PRM.SELL_SLOPE * math.log(PRM.SELL_ARMS[a.i]))))
    local A, B = t[2] + qp * N, t[1] - t[2] + (1 - qp) * N
    a.n, a.s, a.q = t[1], t[2], A / (A + B)
    a.sd = math.sqrt(A * B / ((A + B) ^ 2 * (A + B + 1)))
    a.e, a.p = a.q * 0.95 * a.r + (1 - a.q) * F, 0
  end
  -- (draws from a fixed sequence: the same answer each time for the same data)
  local seed, D = 12345, 400
  local function u() seed = (seed * 1103515245 + 12345) % 2147483648; return (seed + 0.5) / 2147483648 end
  for _ = 1, D do
    local best, be
    for _, a in ipairs(arms) do
      local z = math.sqrt(-2 * math.log(u())) * math.cos(6.2831853 * u())
      local q = math.max(0, math.min(1, a.q + a.sd * z))
      local e = q * 0.95 * a.r + (1 - q) * F
      if not be or e > be then best, be = a, e end
    end
    best.p = best.p + 1 / D
  end
  local ex = PRM.SELL_EXPLORE
  for _, a in ipairs(arms) do a.p = ex + (1 - ex * #arms) * a.p end
  return arms
end
-- the price of a first post in the trial: the arm drawn (a table of NS.TrialProbs with p, its price) or nil (not in it).
-- plain: the plain price (NS.SellPlan's)
function NS.TrialPick(key, case, worth, cheapest, plain)
  if #PRM.SELL_ARMS < 2 then return nil end
  local arms = {}
  for i, m in ipairs(PRM.SELL_ARMS) do
    local p = i == 1 and plain or math.floor(worth * m)
    if i == 1 or (p > plain and (not cheapest or p <= cheapest)) then arms[#arms + 1] = { i = i, r = p / worth, price = p } end
  end
  if #arms < 2 then return nil end
  -- (kept per case, set of arms and plain price to 5 %, until the log changes)
  local _, c = NS.TrialStats()
  local sig = case .. #arms .. ":" .. math.floor(arms[1].r * 20 + 0.5)
  local pr = c.probs[sig]
  if not pr then pr = NS.TrialProbs(case, arms); c.probs[sig] = pr end
  local h = 0
  for i = 1, #key do h = (h * 31 + key:byte(i)) % 1000003 end
  local x = ((h * 7919 + math.floor(time() / 3600) * 104729) % 1000003) / 1000003
  for k, a in ipairs(arms) do
    local t = pr[k]
    x = x - t.p
    if x < 0 or k == #arms then
      return { i = a.i, m = PRM.SELL_ARMS[a.i], price = a.price, q = t.q, n = t.n, s = t.s, e = t.e, p = t.p }
    end
  end
end
NS.FAIR_CAP = 1.2
function NS.CapWorth(key, v)
  local f = key and v and NS.MarketFair and NS.MarketFair(key)
  if f and f > 0 and v > NS.FAIR_CAP * f then return f, true end
  return v, false
end
function NS.SellPlan(key, worth, info, cheapest, copies, vendor, id, durs, first)
  if not worth or worth <= 0 then return nil end
  local r = {}
  r.worth, r.capped = NS.CapWorth(key, worth)
  worth = r.worth
  vendor = vendor or (id and type(db.vendor) == "table" and tonumber(db.vendor[id])) or nil
  local floorW = math.max(1, math.floor(worth))
  if cheapest then
    local under = math.max(1, math.floor(cheapest))
    if cheapest < worth * PRM.SELL_GUARD then r.top, r.status, r.src = under, "guard", "lowest"
    elseif under > worth then r.top, r.src = floorW, "worth"
    else r.top, r.src = under, "lowest" end
  else r.top, r.src = floorW, "none" end
  r.status = r.status or "ready"
  local prices, seen = {}, {}
  -- (down to 0.6 x with the second sell model, which knows when a key keeps running out - 7.12.2026: Peerless Headband
  -- of the Tiger ran out 5 times at 0.8-1.1 x its worth and sold at 0.78 x)
  for _, k in ipairs(NS.HasSell2(key) and { 1, 0.95, 0.9, 0.85, 0.8, 0.75, 0.7, 0.65, 0.6 } or { 1, 0.95, 0.9, 0.85, 0.8 }) do
    local p = math.min(r.top, math.max(1, math.floor(worth * k)))
    if not seen[p] then seen[p] = true; prices[#prices + 1] = p end
  end
  local best = NS.BestPost(info, { copies = copies, worth = worth, cheapest = cheapest, prices = prices, x = NS.ValueX(key, id),
    key = key },
    durs or { SELL_HOURS }, NS.Deposit8(vendor))
  if best then
    r.price, r.hours, r.odds, r.e = best.price, best.hours, best.odds, best.e
    if best.price < r.top then r.src = "faster" end
  else r.price, r.e = r.top, 0.95 * r.top end -- (no sales known at all: the price, as it is)
  if r.status == "guard" then r.price = r.top end
  -- the step from our last post of the key (PRM.STEP_UP / STEP_DOWN): over a sale, under a return - never over the
  -- cheapest other, nor STEP_MAX x its worth. Down, what a unit brings goes down with it (the buy side counts that);
  -- up, it stays (a step up buys nothing more)
  local lastP, lastK = NS.OwnLast(key)
  if lastP and lastP > 0 and r.status == "ready" then
    local cap = math.floor(math.min(cheapest and cheapest - 1 or math.huge, worth * PRM.STEP_MAX))
    local old = r.price
    if lastK == "S" then
      r.price = math.max(r.price, math.min(cap, math.floor(lastP * (1 + PRM.STEP_UP))))
    else
      r.price = math.max(1, math.min(r.price, math.floor(lastP * (1 - PRM.STEP_DOWN))))
      if r.price < old and old > 0 then r.e = r.e * r.price / old end
    end
    r.step, r.last = lastK, lastP
    if r.price ~= old then
      r.src = "step"
      r.odds = NS.SellOdds(info, { copies = copies, price = r.price, worth = worth, cheapest = cheapest, hours = r.hours,
        x = NS.ValueX(key, id), key = key }) or r.odds
    end
  end
  r.vendor = vendor
  if vendor and vendor > 0 then
    -- one more post of a key of ours that ran out r rounds in a row sells with RUN_P x RUN_Q ^ r, else its deposit is
    -- lost: when that brings less over the vendor than the post's time is worth, it goes to the vendor (12.12.2026,
    -- the owner on 4 belts that ran out 16 times: "how can I be told to try again?")
    if r.status == "ready" then
      local net = r.price * 0.95
      local rounds, _, ran = NS.OwnRun(key)
      if net < (NS.VENDOR_X or 1.5) * vendor then r.status = "vendor"
      elseif rounds >= 1 then
        local q = PRM.RUN_P * PRM.RUN_Q ^ rounds
        if q * (net - vendor) - (1 - q) * PRM.DEP_X * vendor < PRM.TIME_GOLD * PRM.POST_SEC then
          r.status, r.gaveUp = "vendor", ran -- (the vendor only because it kept running out)
        end
      end
    end
    r.e = math.max(r.e, vendor)
  end
  -- (a key we posted before steps from that instead: no trial or lift over it)
  local case = first and not r.step and r.status == "ready" and NS.TrialCase(worth, cheapest)
  -- (the trial only when ticked on the Sell page - db.priceTrial, off by default: 6.12.2026)
  local a = case and db.priceTrial and NS.TrialPick(key, case, worth, cheapest, r.price)
  if a then
    r.trial, r.arm = a, case .. ":" .. a.m
    -- (its odds: the trial's own share sold a post - the sell model's are too flat over the worth)
    if a.i > 1 then r.price, r.src, r.odds = a.price, "test", a.q end
  elseif (case == "none" or case == "far") and PRM.SELL_LIFT > 1 then
    -- nothing cheaper close: SELL_LIFT x its worth, under the cheapest (logged as that arm, to keep measuring it)
    local p = math.floor(worth * PRM.SELL_LIFT)
    if p > r.price and (not cheapest or p <= cheapest) then
      r.price, r.src, r.arm = p, "lift", case .. ":" .. PRM.SELL_LIFT
      r.odds = NS.SellOdds(info, { copies = copies, price = p, worth = worth, cheapest = cheapest, hours = r.hours,
        x = NS.ValueX(key, id), key = key }) or r.odds
    end
  end
  return r
end
-- red (30 % and under) - yellow - green (70 % and over)
-- The chance it sells within a day at that price, posted again as it runs out (each SELL_GAP hours at the soonest):
-- what the red - yellow - green says, the same whatever the duration (5.12.2026: the color was one post's chance - a
-- 2 h post at 30 % showed red where 8 h posts showed green; reposted, 2 h at 30 % is 66 % within the day)
function NS.DayOdds(q, hours)
  if not q then return nil end
  return 1 - (1 - q) ^ (24 / math.max(hours or 24, PRM.SELL_GAP))
end
function NS.OddsColor(p)
  local t = math.max(0, math.min(1, ((p or 0) - 0.3) / 0.4))
  if t < 0.5 then return 0.95, 0.25 + 1.14 * t, 0.2 end
  return 0.95 - 1.4 * (t - 0.5), 0.82 + 0.1 * (t - 0.5), 0.2 + 0.2 * (t - 0.5)
end

-- The tooltip's lines on the value (the Deals and the Sell page - 8.12.2026, cleaned up): the worth, what it is made of
-- (each source's share of the weight, x its segment's VALUE_X), then one line per source - what it sold for (p25 -
-- p75, the median in brackets), how many and over how long. o: what NS.SellOdds is asked, and key, id, link.
do
  local SRC_NAME = { api = "API", own = "own", sold = "scan sales", hist = "asks", prior = "model", unsold = "API unsold",
    alt = "alternatives", fam = "other suffixes", base = "shared list" }
  local SURE = { high = "sure", mid = "fair", low = "guess" }
  local shown -- lines added
  local function quart(lo, med, hi)
    if not lo or not hi or lo >= hi then return money(med) end
    return money(lo) .. " - " .. money(hi) .. "  (" .. money(med) .. ")"
  end
  -- p25 - p75 (median); the quartiles by nearest rank (as pricing.py's, unweighted)
  local function span(t)
    local n = #t
    if n == 0 then return "?" end
    table.sort(t)
    local med = n % 2 == 1 and t[(n + 1) / 2] or (t[n / 2] + t[n / 2 + 1]) / 2
    return quart(t[math.max(1, math.ceil(0.25 * n))], med, t[math.max(1, math.ceil(0.75 * n))])
  end
  local function line(left, right)
    GameTooltip:AddDoubleLine(left, right, 1, 0.82, 0, 1, 1, 1)
    shown = shown + 1
  end
  local function counts(sold, unsold)
    return "(" .. sold .. " sold" .. (unsold > 0 and (", " .. unsold .. " unsold") or "") .. ")"
  end

  function NS.ValueLines(worth, info, how, o)
    o, shown = o or {}, 0
    local key = o.key
    local rk = realmKey()
    local _, _, conf, _, _, _, _, cap, capN =
      tostring(info or ""):match("^(%a*)|([^|]*)|(%a+)|([%d.]+)|([%d.]+)|([%d/]+)|(%d+)|?(%d*)|?(%d*)")
    GameTooltip:AddDoubleLine("Worth" .. (SURE[conf or ""] and (" (" .. SURE[conf] .. ")") or ""),
      worth and money(worth) or "not known", 1, 0.82, 0, 1, 1, 1)
    if not conf then -- the price list from before 3.12.2026 (worked out again at the next scan)
      local HOW = { h = "earlier scans", s = "scan sales", x = "its suffix" }
      if how and worth then GameTooltip:AddLine("from " .. (HOW[how] or "?") .. " (old price list)", 0.6, 0.6, 0.6) end
      return
    end
    -- what it is made of: the share of each source
    local sh
    if key and NS.ValueSources then
      local name, quality
      if o.link and GetItemInfo then
        local n, _, q = GetItemInfo(o.link)
        name, quality = n, q
      end
      local ok, r = pcall(NS.ValueSources, key, o.id or tonumber(tostring(key):match("^(%d+)")), name, quality)
      sh = ok and r or nil
    end
    if sh then
      local list, parts = {}, {}
      for src, s in pairs(sh) do list[#list + 1] = { src, s.share } end
      table.sort(list, function(a, b) return a[2] > b[2] end)
      for _, x in ipairs(list) do
        if x[2] >= 0.02 then parts[#parts + 1] = string.format("%d%% %s", math.floor(x[2] * 100 + 0.5), SRC_NAME[x[1]] or x[1]) end
      end
      local x = o.x or (NS.ValueX and NS.ValueX(key))
      if #parts > 0 then
        GameTooltip:AddLine(table.concat(parts, " + ") .. (x and string.format(", x%.2f", x) or ""), 0.6, 0.6, 0.6)
      end
    end
    local function uses(src) return not sh or sh[src] ~= nil end
    -- the API: the last 48 h (Prices.lua recent: the newest 10 sold), then the price list (30 days, the newest weigh most)
    local P = type(AHDealsPrices) == "table" and type(AHDealsPrices.keys) == "table" and AHDealsPrices or nil
    if P and key then
      local rec = type(P.recent) == "table" and P.recent[key]
      local ns, ne, _, sp, ep = tostring(rec or ""):match("^(%d+)|(%d+)|(%d+)|([%d,]*)|([%d,]*)$")
      ns, ne = tonumber(ns) or 0, tonumber(ne) or 0
      if ns + ne > 0 then
        local sold, gone = {}, {}
        for v in sp:gmatch("%d+") do sold[#sold + 1] = tonumber(v) end
        for v in ep:gmatch("%d+") do gone[#gone + 1] = tonumber(v) end
        line("API 48 h " .. counts(ns, ne), ns > 0 and span(sold) or ("unsold at " .. span(gone)))
      end
      local f = {}
      for v in (tostring(P.keys[key] or "") .. "|"):gmatch("([^|]*)|") do f[#f + 1] = v end
      -- (weighted: a sale's weight halves each week back - the median is the price list's; shown only with sales)
      local ap, an, un = tonumber(f[1]), tonumber(f[4]) or 0, tonumber(f[8]) or 0
      local days = P.t and P.since and math.max(1, math.floor((P.t - P.since) / 86400 + 0.5)) or 30
      if ap then line("API " .. days .. " d " .. counts(an, un), quart(tonumber(f[15]), ap, tonumber(f[16]))) end
      local fp, fn = tonumber(f[12]), tonumber(f[14]) or 0
      if fp and uses("fam") then line("Other suffixes (" .. fn .. " sold)", money(fp)) end
    end
    -- our own (the mails: sold, and ran out at the price posted)
    local own = key and ownSales(rk)[key]
    if type(own) == "table" and #own > 0 then
      local sold, gone, oldest = {}, {}, time()
      for _, x in ipairs(own) do
        if x[3] == "S" then sold[#sold + 1] = x[1] else gone[#gone + 1] = x[1] end
        if x[2] < oldest then oldest = x[2] end
      end
      local d = math.max(1, math.ceil((time() - oldest) / 86400))
      line("Own " .. d .. " d " .. counts(#sold, #gone), #sold > 0 and span(sold) or ("unsold at " .. span(gone)))
      -- (the ceiling of valueOf: ours ran out OWN_RUN rounds and more in a row)
      local rounds, low, ran = NS.OwnRun(key, rk)
      if rounds >= PRM.OWN_RUN and low and low < PRM.OWN_CAP then
        line("Ran out " .. ran .. " in a row", "at most " .. money(low * PRM.F_OWNE))
      end
    end
    -- the scans: each day's asking price (used while fresh)
    local hl = key and type(db.hist) == "table" and type(db.hist[rk]) == "table" and db.hist[rk][key]
    if type(hl) == "table" and #hl > 0 and uses("hist") then
      local t = {}
      for i = 1, #hl do t[i] = tonumber(hl[i]) or 0 end
      line("Asks (" .. #t .. " scans)", span(t))
    end
    if sh and sh.sold then line("Scan sales", money(sh.sold.price)) end
    -- the shared price list (no Prices.lua)
    local B = not P and key and type(AHDealsBase) == "table" and type(AHDealsBase.keys) == "table" and AHDealsBase.keys[key]
    if B then
      local bv, bn = tostring(B):match("^(%d+)|?(%d*)")
      if tonumber(bv) then line("Shared list (" .. (tonumber(bn) or 0) .. " sold)", money(tonumber(bv))) end
    end
    if sh and sh.prior then line("Model (its suffix)", money(sh.prior.price)) end
    cap = tonumber(cap)
    if cap and cap > 0 and uses("alt") then line("Alternatives (" .. (tonumber(capN) or 0) .. " like it)", "about " .. money(cap)) end
    if shown == 0 then GameTooltip:AddLine("from its suffix only", 0.6, 0.6, 0.6) end
  end

  -- how likely it sells within a day at o.price (posted again as it runs out)
  function NS.OddsLine(info, o)
    o = o or {}
    local odds = NS.SellOdds(info, o)
    if not odds then return end
    local day = NS.DayOdds(odds, o.hours or 24)
    GameTooltip:AddDoubleLine("Sells within a day", string.format("%d%%  (%d h posts%s)", math.floor(day * 100 + 0.5),
      o.hours or 24, o.copies and (", " .. o.copies .. " other" .. (o.copies == 1 and "" or "s") .. " out") or ""),
      1, 0.82, 0, NS.OddsColor(day))
  end
end

-- what NS.SellOdds is asked of a deal: its sell price, the copies left when it is bought, the next one up, an 8 hour
-- post (what the Sell page's Auto mostly picks)
local function dealOdds(r)
  return { copies = r.all and math.max(0, #r.all - (r.qty or 1)) or nil, price = r.sell, worth = r.worth, cheapest = r.next,
    hours = r.hours or 8, x = NS.ValueX(r.key, r.g and r.g.id), key = r.key } -- (the duration the sell analysis chose - NS.SellPlan)
end

local function rowTooltip(self)
  local r = self.r
  if not r then return end
  GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
  if r.g.link then GameTooltip:SetHyperlink(r.g.link) else GameTooltip:AddLine(dealName(r) or "?") end
  GameTooltip:AddLine(" ")
  local o = dealOdds(r)
  o.link, o.id = r.g.link, r.g.id
  local vendor = r.kind == "vendor"
  if not vendor then
    NS.ValueLines(r.worth, r.info, r.how, o)
    GameTooltip:AddLine(" ")
  end
  GameTooltip:AddDoubleLine("Buy " .. (r.qty or 1), money(r.cost or 0), 1, 0.82, 0, 1, 1, 1)
  local each = (r.qty or 1) > 1 and " each" or ""
  if r.sell then
    if vendor then GameTooltip:AddDoubleLine("Sell to a vendor", money(r.sell) .. each, 1, 0.82, 0, 1, 1, 1)
    else
      GameTooltip:AddDoubleLine("Sell at", money(r.sell) .. each
        .. (r.next and r.sell < (r.worth or 0) and ("  (under " .. money(r.next) .. ")") or ""), 1, 0.82, 0, 1, 1, 1)
      NS.OddsLine(r.info, o)
    end
  end
  local p = r.profit or 0
  GameTooltip:AddDoubleLine("Profit", (p < 0 and "-" or "+") .. moneyPlain(math.abs(p))
    .. (r.roi and string.format("  (%d%%)", math.floor(r.roi * 100 + 0.5)) or ""),
    1, 0.82, 0, p < 0 and 1 or 0.3, p < 0 and 0.3 or 1, 0.3)
  GameTooltip:AddLine("Click: its auctions.  Shift-click: link in the chat.", 0.5, 0.5, 0.5)
  GameTooltip:Show()
end

local function place()
  if not win or win.moved then return end
  win:ClearAllPoints()
  local p = type(db.pos) == "table" and db.pos
  if p and p[1] then win:SetPoint(p[1], UIParent, p[2], p[3], p[4]); win.moved = true; return end
  if AuctionHouseFrame and (ahOpen or AuctionHouseFrame:IsShown()) then win:SetPoint("TOPLEFT", AuctionHouseFrame, "TOPRIGHT", 6, 0)
  else win:SetPoint("CENTER", UIParent, "CENTER", 0, 0) end
end

local toggle
local function buildWindow()
  if win then return end
  win = CreateFrame("Frame", "AHDealsFrame", UIParent)
  -- (the status bar of Stats.lua under the pages: the window that much taller, the pages above it in win.body)
  local barH = NS.Stats and NS.Stats.BAR_H or 0
  -- the Deals page from the top: the tabs (26), the rules, the search (Sweep, Search.lua), the list's titles, the list
  local LIST_Y = 104
  win:SetSize(WIDTH, LIST_Y + ROWS * ROW_H + 10 + barH)
  win:SetFrameStrata("HIGH")
  win:SetClampedToScreen(true)
  win:EnableMouse(true); win:SetMovable(true); win:RegisterForDrag("LeftButton")
  win:SetScript("OnDragStart", win.StartMoving)
  win:SetScript("OnDragStop", function(self)
    self:StopMovingOrSizing(); self.moved = true
    local point, _, rel, x, y = self:GetPoint()
    db.pos = { point, rel, math.floor(x + 0.5), math.floor(y + 0.5) }
  end)
  if UISpecialFrames then table.insert(UISpecialFrames, "AHDealsFrame") end -- Escape closes it
  local edge = win:CreateTexture(nil, "BACKGROUND", nil, -1)
  edge:SetColorTexture(0.45, 0.38, 0.2, 1); edge:SetPoint("TOPLEFT", -1, 1); edge:SetPoint("BOTTOMRIGHT", 1, -1)
  local bg = win:CreateTexture(nil, "BACKGROUND", nil, 0)
  bg:SetColorTexture(0.05, 0.05, 0.07, 0.96); bg:SetAllPoints()

  -- the name, apart from the tabs (8.12.2026, the owner: gold like the tab shown, it read as one): a coin, white, and a
  -- line between it and the tabs
  local coin = win:CreateTexture(nil, "ARTWORK")
  coin:SetSize(16, 16); coin:SetPoint("TOPLEFT", 8, -5); coin:SetTexture("Interface\\Icons\\INV_Misc_Coin_01")
  coin:SetTexCoord(0.08, 0.92, 0.08, 0.92)
  local title = win:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
  title:SetPoint("LEFT", coin, "RIGHT", 5, 0); title:SetText("AHDeals")
  local sep = win:CreateTexture(nil, "BORDER")
  sep:SetColorTexture(0.45, 0.38, 0.2, 0.8); sep:SetSize(1, 16); sep:SetPoint("TOPLEFT", 94, -5)
  local close = CreateFrame("Button", nil, win, "UIPanelCloseButton")
  close:SetPoint("TOPRIGHT", 2, 2)
  close:SetScript("OnClick", function() toggle(false) end)
  -- a line under the tabs: the pages start under it
  local rule = win:CreateTexture(nil, "BORDER")
  rule:SetColorTexture(0.45, 0.38, 0.2, 0.8); rule:SetHeight(1)
  rule:SetPoint("TOPLEFT", 0, -26); rule:SetPoint("TOPRIGHT", 0, -26)

  -- four pages: Deals (here), Sell (Sell.lua), Stats (Stats.lua) and History (History.lua - a new file: there after the
  -- game is restarted);
  -- named for macros: /click AHDeals_Deals, _Sell, _Stats, _History. Tabs (8.12.2026, the owner:
  -- "make the main tabs clearer"): the page shown in gold with a gold line on the rule, the others grey; the one shown
  -- is disabled (a click on it does nothing), so its look follows OnEnable / OnDisable
  local function tabLook(b, on)
    if on then b.text:SetTextColor(1, 0.82, 0) else b.text:SetTextColor(0.6, 0.6, 0.6) end
    b.line:SetShown(on); b.bg:SetShown(on)
  end
  local tabX = 102
  local function tab(text, view)
    local b = CreateFrame("Button", "AHDeals_" .. text, win)
    b.text = b:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    b.text:SetPoint("CENTER", 0, 1); b.text:SetText(text)
    b:SetSize(math.max(58, math.floor(b.text:GetStringWidth() + 28)), 24); b:SetPoint("TOPLEFT", tabX, -2)
    tabX = tabX + b:GetWidth() + 2
    b.bg = b:CreateTexture(nil, "BACKGROUND", nil, 1); b.bg:SetColorTexture(1, 0.82, 0, 0.09); b.bg:SetAllPoints()
    b.line = b:CreateTexture(nil, "ARTWORK"); b.line:SetColorTexture(1, 0.82, 0, 1); b.line:SetHeight(2)
    b.line:SetPoint("BOTTOMLEFT"); b.line:SetPoint("BOTTOMRIGHT")
    local hl = b:CreateTexture(nil, "HIGHLIGHT"); hl:SetColorTexture(1, 1, 1, 0.07); hl:SetAllPoints()
    b:SetScript("OnClick", function() NS.ShowView(view) end)
    b:SetScript("OnEnable", function(self) tabLook(self, false) end)
    b:SetScript("OnDisable", function(self) tabLook(self, true) end)
    b:SetScript("OnEnter", function(self) if self:IsEnabled() then self.text:SetTextColor(1, 1, 1) end end)
    b:SetScript("OnLeave", function(self) tabLook(self, not self:IsEnabled()) end)
    tabLook(b, false)
    return b
  end
  win.tabDeals, win.tabSell = tab("Deals", "deals"), tab("Sell", "sell")
  if NS.Stats then win.tabStats = tab("Stats", "stats") end
  if NS.History and NS.Stats then win.tabHistory = tab("History", "history") end
  win.tabDeals:SetEnabled(false)
  local body = CreateFrame("Frame", nil, win)
  body:SetPoint("TOPLEFT"); body:SetPoint("BOTTOMRIGHT", 0, barH)
  win.body = body
  if NS.Stats then NS.Stats.BuildBar(win) end
  local page = CreateFrame("Frame", nil, win)
  page:SetAllPoints(body)
  win.page, win.view = page, "deals"
  -- the Deals page: the rules on top (right), the search under them (Search.lua), then its deals
  if NS.BuildSearchBar then NS.BuildSearchBar(win, page, 4 + BUY_X, BUY_W) end -- (Sweep above the Buy buttons)

  local function cells(parent, font)
    local t = {}
    for i, col in ipairs(COLS) do
      local f = parent:CreateFontString(nil, "OVERLAY", font)
      f:SetPoint("LEFT", parent, "LEFT", col[3], 0); f:SetWidth(col[4]); f:SetJustifyH(col[2]); f:SetWordWrap(false)
      t[i] = f
    end
    return t
  end
  local head = CreateFrame("Frame", nil, page)
  head:SetSize(WIDTH - 8, 18); head:SetPoint("TOPLEFT", 4, -(LIST_Y - 18))
  win.headCells = cells(head, "GameFontNormalSmall")
  for i, f in ipairs(win.headCells) do f:SetText(COLS[i][1]) end
  -- a click on a title sorts the list by it (SORT_KEY)
  for i, col in ipairs(COLS) do
    local hb = CreateFrame("Button", nil, head)
    hb:SetPoint("LEFT", head, "LEFT", col[3], 0); hb:SetSize(col[4], 18)
    hb:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
    hb:SetScript("OnClick", function()
      local s = type(db.dealSort) == "table" and db.dealSort or nil
      if s and s.col == i then
        if s.desc == SORT_DESC[i] then s.desc = not s.desc else db.dealSort = nil end
      else
        db.dealSort = { col = i, desc = SORT_DESC[i] }
      end
      offset = 0
      refresh()
    end)
    hb:SetScript("OnEnter", function(self)
      GameTooltip:SetOwner(self, "ANCHOR_TOP")
      GameTooltip:SetText("Sort by " .. col[1])
      GameTooltip:AddLine("Click again: the other way; a third time: as found.", 1, 1, 1)
      GameTooltip:Show()
    end)
    hb:SetScript("OnLeave", function() GameTooltip:Hide() end)
  end

  win.rows = {}
  for i = 1, ROWS do
    local row = CreateFrame("Button", nil, page)
    row:SetSize(WIDTH - 8, ROW_H); row:SetPoint("TOPLEFT", 4, -LIST_Y - (i - 1) * ROW_H)
    local hl = row:CreateTexture(nil, "HIGHLIGHT"); hl:SetColorTexture(1, 1, 1, 0.12); hl:SetAllPoints()
    row.icon = row:CreateTexture(nil, "ARTWORK"); row.icon:SetSize(16, 16); row.icon:SetPoint("LEFT", 6, 0)
    row.cell = cells(row, "GameFontHighlightSmall")
    row.odds = row:CreateTexture(nil, "ARTWORK"); row.odds:SetSize(6, 10); row.odds:SetPoint("LEFT", COLS[5][3] + 2, 0)
    row.cell[4]:SetFontObject(GameFontHighlight) -- the price, larger
    local buy = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
    buy:SetSize(BUY_W, ROW_H - 2); buy:SetPoint("LEFT", row, "LEFT", BUY_X, 0)
    buy:SetNormalFontObject(GameFontNormalSmall); buy:SetHighlightFontObject(GameFontHighlightSmall)
    buy:SetDisabledFontObject(GameFontDisableSmall)
    buy:SetScript("OnClick", function(self) local r = self:GetParent().r; if r then buyClick(r) end end)
    -- the mouse on it: the sweep's queries wait, so that the click finds the throttle free (Search.lua busy)
    buy:HookScript("OnEnter", function() NS.buyHover = GetTime() end)
    buy:HookScript("OnLeave", function() NS.buyHover = nil end)
    row.buy = buy
    row:SetScript("OnEnter", rowTooltip)
    row:SetScript("OnLeave", function() GameTooltip:Hide() end)
    row:SetScript("OnClick", function(self)
      local r = self.r
      local insert = ChatEdit_InsertLink or (ChatFrameUtil and ChatFrameUtil.InsertLink)
      if not r then return end
      if IsShiftKeyDown() and r.g.link and insert then insert(r.g.link) else showItem(r) end
    end)
    win.rows[i] = row
  end
  win.empty = page:CreateFontString(nil, "OVERLAY", "GameFontDisable")
  win.empty:SetPoint("TOP", page, "TOP", 0, -(LIST_Y + 60))

  -- the rules, at the top right above the search (8.12.2026; at the bottom before, with the Scan button - gone, the
  -- prices come from Blizzard's snapshots: /ahdeals scan still scans): Min profit, Min ROI, Max price (empty: none)
  local function setting(label, width, unit, tip, get, set)
    local l = page:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    l:SetText(label)
    local eb = CreateFrame("EditBox", nil, page, "InputBoxTemplate")
    eb:SetSize(width, 20); eb:SetAutoFocus(false) -- (the game's own font and height: the text sits right in the box)
    local u = page:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    u:SetText(unit)
    -- from the right: the unit, the box (its frame reaches 5 px left of it), the label
    eb:SetPoint("RIGHT", u, "LEFT", -4, 0)
    l:SetPoint("RIGHT", eb, "LEFT", -10, 0)
    eb:SetText(get())
    eb:SetScript("OnEnterPressed", function(self)
      set(tonumber((self:GetText():gsub(",", "."))))
      self:SetText(get()); self:ClearFocus()
      if NS.Rejudge then NS.Rejudge() end
      refresh()
    end)
    eb:SetScript("OnEscapePressed", function(self) self:SetText(get()); self:ClearFocus() end)
    eb:SetScript("OnEditFocusLost", function(self) self:SetText(get()) end)
    eb:SetScript("OnEnter", function(self)
      GameTooltip:SetOwner(self, "ANCHOR_TOP")
      GameTooltip:AddLine(label, 1, 0.82, 0)
      GameTooltip:AddLine(tip, 1, 1, 1, true)
      GameTooltip:Show()
    end)
    eb:SetScript("OnLeave", function() GameTooltip:Hide() end)
    return l, u
  end
  local _, u1 = setting("Min profit", 40, "g", "The least a deal must make per unit, after the cut. Enter to apply.",
    function() return tostring(db.minProfit / 10000) end,
    function(v) if v then db.minProfit = math.max(0, math.floor(v * 10000 + 0.5)) end end)
  local l2, u2 = setting("Min ROI", 40, "%", "The least a deal must make over its price, in per cent. Enter to apply.",
    function() return tostring(db.minRoi) end,
    function(v) if v then db.minRoi = math.max(0, math.floor(v + 0.5)) end end)
  local l3, u3 = setting("Max price", 44, "g", "No deal with a unit dearer than this. Empty: no limit. Enter to apply.",
    function() return db.maxPrice and tostring(db.maxPrice / 10000) or "" end,
    function(v) db.maxPrice = (v and v > 0) and math.floor(v * 10000 + 0.5) or nil end)
  -- right-aligned with Sweep's right edge, in the row above it
  u3:SetPoint("RIGHT", page, "TOPRIGHT", -10, -42)
  u2:SetPoint("RIGHT", l3, "LEFT", -18, 0)
  u1:SetPoint("RIGHT", l2, "LEFT", -18, 0)

  win:EnableMouseWheel(true)
  win:SetScript("OnMouseWheel", function(_, d)
    if win.view == "sell" then NS.Sell.Wheel(d) elseif win.view == "history" then NS.History.Wheel(d)
    elseif win.view == "deals" then offset = offset - d * 3; refresh() end
  end)
  win:Hide()
  place()
end

-- the full scan has no button since 8.12.2026 (/ahdeals scan): it says in the chat when it is done
setStatus = function()
  if NS.scanAsked and state == "idle" and not ana.co then
    NS.scanAsked = nil
    print("|cffffd100AHDeals|r: scan done.")
  end
end

-- the deals of the searches (Search.lua), as they were found
refresh = function()
  if not (win and win:IsShown()) then return end
  local list = sortedDeals(NS.Deals and NS.Deals() or {})
  local n = #list
  offset = math.max(0, math.min(offset, n - ROWS))
  -- the titles: an arrow by the one sorted on
  local srt = type(db.dealSort) == "table" and db.dealSort or nil
  for i, f in ipairs(win.headCells or {}) do
    local arrow = srt and srt.col == i and (srt.desc and " |TInterface\\Buttons\\Arrow-Down-Up:10:10|t"
      or " |TInterface\\Buttons\\Arrow-Up-Up:10:10|t") or ""
    f:SetText(COLS[i][1] .. arrow)
  end
  for i = 1, ROWS do
    local row, r = win.rows[i], list[offset + i]
    row.r = r
    if r then
      local c, g = row.cell, r.g
      row.icon:SetTexture(g.tex)
      c[1]:SetText(g.reqLevel or "")
      c[2]:SetText((r.typeOrder or 99) <= 2 and ("|cffffd000" .. (r.typeName or "") .. "|r") or (r.typeName or "")) -- Amulet, Ring
      c[3]:SetText(listName(r) .. (r.qty > 1 and ("  x" .. r.qty) or ""))
      c[4]:SetText(money(r.lo))
      c[5]:SetText(moneyPlain(r.sell))
      -- how sure the price list is: the chance it sells at its sell price in the post the sell analysis chose, red - yellow - green
      local odds = NS.SellOdds(r.info, dealOdds(r))
      if odds then row.odds:SetColorTexture(NS.OddsColor(NS.DayOdds(odds, r.hours or 8))); row.odds:Show() else row.odds:Hide() end
      c[6]:SetText(string.format("%d%%", math.floor(r.roi * 100 + 0.5)))
      row.buy:SetText(buyLabel(r)); row.buy:SetEnabled(ahOpen)
      -- (deals of earlier searches as bright as the rest - 6.12.2026, the owner: with Sweep all they are what one buys
      -- from; their Buy looks the auction up again first)
      row:SetAlpha(1)
      row:Show()
    else row:Hide() end
  end
  win.empty:SetText(n == 0 and "No deals yet - press Sweep, or pick a suffix." or "")
  if NS.SearchUpdate then NS.SearchUpdate() end -- (the one button: Buy the next deal / Sweep)
end

toggle = function(show)
  buildWindow()
  if show == nil then show = not win:IsShown() end
  db.open = show
  if show then place(); win:Show(); setStatus(); refresh() else win:Hide() end
end

-- own auctions ------------------------------------------------------------------------------------------------------
-- C_AuctionHouse.QueryOwnedAuctions, while the auction house is open (when it opens, every minute, after each post):
-- db.owned[realm] = { t = when read, list = { [auctionID] = "key|name|qty|price each|status|seconds left" } }
-- (status 0 running, 1 sold). A sale is logged when it is first seen: "X", a = price each, b = auctionID - with its key,
-- an hour before the money comes by mail (S). A post gets its auctionID in the log ([13]) from here, by item and price.
-- 8.12.2026: sent only when nothing else wants the throttle - free, no purchase on its way or just clicked, no deal
-- just found, no post in the last OWNED_QUIET s (after a post it waits for the posting to stop: before, 2 s after
-- each post, it held the throttle when Post next was clicked again); one at a time, given up after a minute (the
-- ticker asks again). Before, it stopped at the first purchase until the auction house closed ("buying" stays set).
local ownedTicker
local queryOwned
do
  -- (8.12.2026: while a deal waits to be bought - Buy on the Sweep button - every OWNED_DEALS s at most, never with the
  -- mouse on a Buy button: each one holds the throttle ~0.7 s, the button grey)
  local OWNED_QUIET, OWNED_DEALS, pending, lastOwned = 8, 300, false, nil
  local function quiet()
    local A, now = C_AuctionHouse, GetTime()
    if not NS.Free() or NS.SendWaiting() then return false end -- (Send.lua: the throttle, the queries waiting for it)
    if NS.buyHover then return false end
    if NS.IsBuying and NS.IsBuying() then return false end
    if NS.lastBuyClick and now - NS.lastBuyClick < 3 then return false end
    if NS.LastPost and now - NS.LastPost < OWNED_QUIET then return false end
    -- a deal just found waits for its click (Search.lua NS.LastDealT)
    return not (NS.LastDealT and now - NS.LastDealT < 3 and NS.NextDeal and NS.NextDeal())
  end
  queryOwned = function(always)
    if pending then return end
    if not always and lastOwned and GetTime() - lastOwned < OWNED_DEALS and NS.NextDeal and NS.NextDeal() then return end
    pending = true
    local tries = 0
    local function try()
      local A = C_AuctionHouse
      if not (ahOpen and A and A.QueryOwnedAuctions) then pending = false; return end
      if not quiet() then
        tries = tries + 1
        if tries < 120 then C_Timer.After(0.5, try) else pending = false end
        return
      end
      pending, lastOwned = false, GetTime()
      if NS.AHTag then NS.AHTag("owned") end
      pcall(A.QueryOwnedAuctions, {})
    end
    try()
  end
end
-- an auction already logged sold ("X" with its auctionID)
local function xLogged(rk, id)
  local log = db.log[rk]
  if not log then return false end
  for i = #log, math.max(1, #log - 600), -1 do
    if log[i][1] == "X" and log[i][13] == id then return true end
  end
  return false
end

local function readOwned()
  local A = C_AuctionHouse
  if not (db and A and A.GetNumOwnedAuctions and A.GetOwnedAuctionInfo) then return end
  local rk = realmKey()
  db.owned = type(db.owned) == "table" and db.owned or {}
  local old = type(db.owned[rk]) == "table" and db.owned[rk].list or {}
  local list, sold = {}, 0
  for i = 1, A.GetNumOwnedAuctions() or 0 do
    local o = A.GetOwnedAuctionInfo(i)
    if type(o) == "table" and o.auctionID then
      local link = o.itemLink
      local key = link and variantKey(link) or (o.itemKey and o.itemKey.itemID and (o.itemKey.itemID .. ":")) or "?"
      local name = link and link:match("%[(.-)%]") or "?"
      local qty = math.max(1, tonumber(o.quantity) or 1)
      local each = math.floor((tonumber(o.buyoutAmount) or tonumber(o.bidAmount) or 0) + 0.5)
      local status = tonumber(o.status) or 0
      -- (the seconds left: none when not known - 6.12.2026: a sold one had 4294967294, which "%d" cannot take)
      local left = tonumber(o.timeLeftSeconds)
      left = left and left >= 0 and left <= 172800 and tostring(math.floor(left)) or ""
      list[o.auctionID] = string.format("%s|%s|%d|%d|%d|%s", key, (name:gsub("|", "/")), qty, each, status, left)
      local was = old[o.auctionID] and tostring(old[o.auctionID]):match("|(%d+)|%d*$")
      -- once per auction (3.12.2026: 138 auctions were logged sold more than once - the list does not always have them)
      if status == 1 and was ~= "1" and not xLogged(rk, o.auctionID) then
        NS.Log("X", key, name, qty, each, o.auctionID)
        local log = db.log[rk]
        if log and log[#log] then log[#log][13] = o.auctionID end
        sold = sold + 1
        if link then NS.SaveStats(key, link) end
      end
    end
  end
  -- each recent post gets its auctionID ([13]) from our own auctions: the same item and price each, not taken by another
  -- post (2.12.2026: the "auction made" event comes before the post is logged, so giving its ID to the newest post
  -- without one gave every post the ID of the next - seen against Blizzard's snapshots)
  local log = db.log[rk]
  if log then
    local used, now = {}, time()
    for i = math.max(1, #log - 300), #log do
      if log[i][1] == "P" and log[i][13] then used[log[i][13]] = true end
    end
    for i = math.max(1, #log - 300), #log do
      local en = log[i]
      if en[1] == "P" and not en[13] and now - (en[2] or 0) < 1800 then
        for id, s in pairs(list) do
          local k, each = s:match("^(.-)|.-|%d+|(%d+)|")
          if not used[id] and k == en[3] and math.abs((tonumber(each) or 0) - (tonumber(en[6]) or -9)) <= 1 then
            en[13], used[id] = id, true
            en[14] = tonumber(s:match("|(%d+)$")) -- the time it has left now: its real duration
            break
          end
        end
      end
    end
  end
  db.owned[rk] = { t = time(), list = list }
  return sold
end
NS.OwnedCount = function()
  local o = db and type(db.owned) == "table" and db.owned[realmKey()]
  local n, sold = 0, 0
  for _, v in pairs(o and o.list or {}) do n = n + 1; if tostring(v):match("|1|%d+$") then sold = sold + 1 end end
  return n, sold, o and o.t
end

-- the saved file kept lean (5.12.2026: 26 MB, ~10 MB of it read by nothing) -------------------------------------------
-- at load: what is past every reader's limit, and what nothing reads any more
-- The level bands changed (5.12.2026: 1-5 -> "37-49" ...): what the segments learned under an old band - their sales
-- (db.sales seg: ratios to the base price at their level, so they hold across a band) and the suffix index (db.suffix)
-- - goes to each new band, from the old band that covered most of it; without this the suffix model lost its segments
-- by level until they were learned again (5.12.2026: an item at 6g went to 26g, a 150g "sale" no longer held down)
local OLD_BANDS = { ["1"] = { 1, 19 }, ["2"] = { 20, 29 }, ["3"] = { 30, 39 }, ["4"] = { 40, 49 }, ["5"] = { 50, 60 } }
local function deepCopy(v)
  if type(v) ~= "table" then return v end
  local c = {}
  for k, x in pairs(v) do c[k] = deepCopy(x) end
  return c
end
local function reband(t)
  if type(t) ~= "table" then return end
  local old = {}
  for k, v in pairs(t) do
    local head, b = tostring(k):match("^(.*|)([1-5])$")
    if head and OLD_BANDS[b] then old[#old + 1] = { head, OLD_BANDS[b], v, k } end
  end
  local best = {} -- new key -> { overlap, value }
  for _, o in ipairs(old) do
    t[o[4]] = nil
    for _, nb in ipairs(LEVEL_BANDS) do
      local over = math.min(nb[2], o[2][2]) - math.max(nb[1], o[2][1]) + 1
      local nk = o[1] .. nb[1] .. "-" .. nb[2]
      if over > 0 and t[nk] == nil and (not best[nk] or over > best[nk][1]) then best[nk] = { over, o[3] } end
    end
  end
  for nk, b in pairs(best) do t[nk] = deepCopy(b[2]) end
end
local function rebandAll()
  if db.bandsV == 2 then return end
  for _, s in pairs(type(db.sales) == "table" and db.sales or {}) do if type(s) == "table" then reband(s.seg) end end
  for _, s in pairs(type(db.suffix) == "table" and db.suffix or {}) do reband(s) end
  -- and the price list worked out since without them: again at its next look
  for rk, vals in pairs(type(db.values) == "table" and db.values or {}) do
    if type(vals) == "table" then for key in pairs(vals) do NS.ForgetValue(key, rk) end end
  end
  db.bandsV = 2
end

local function tidy()
  local now = time()
  db.rates, db.cardLog, db.cardPos, db.sfxLast = nil, nil, nil, nil -- (read by nothing)
  -- "?" of a key without a value (NS.ForgetValue: nothing to forget)
  if type(db.valueInfo) == "table" then
    for rk, vi in pairs(db.valueInfo) do
      local vals = type(db.values) == "table" and db.values[rk] or {}
      if type(vi) == "table" then
        for key, info in pairs(vi) do if info == "?" and vals[key] == nil then vi[key] = nil end end
      end
    end
  end
  -- sell prices older than TARGET_AGE (NS.SellPrice), plans older than 2 days (analyze), our buys older than 3 days
  -- (learnScan) - pruned by the next scan's analysis only, before
  for _, t in pairs(type(db.targets) == "table" and db.targets or {}) do
    if type(t) == "table" then
      for key, v in pairs(t) do if type(v) ~= "table" or now - (tonumber(v[2]) or 0) > TARGET_AGE then t[key] = nil end end
    end
  end
  if type(db.plan) == "table" then
    for k, v in pairs(db.plan) do
      if type(v) ~= "string" or now - (tonumber(v:match("^(%d+)")) or 0) > 2 * 86400 then db.plan[k] = nil end
    end
  end
  for _, b in pairs(type(db.buys) == "table" and db.buys or {}) do
    if type(b) == "table" then
      for i = #b, 1, -1 do
        if type(b[i]) ~= "table" or now - (tonumber(b[i][3]) or 0) > 3 * 86400 then table.remove(b, i) end
      end
    end
  end
end

-- at logout, right before the game writes the file: what the archive's database has already (AHDealsArchived in
-- Wanted.lua, tools/ahdata.py) and what can no longer be used
local function trimForDisk()
  local A, now = type(AHDealsArchived) == "table" and AHDealsArchived or {}, time()
  -- the last scan's auctions, once archived: the item IDs stay (NS.WarmItems), its time and deals (the database)
  local s = db.snapshot
  if type(s) == "table" and type(s.items) == "table" and type(A.scans) == "table" and A.scans[s.t] then
    local ids, seen = {}, {}
    for key in pairs(s.items) do
      local id = tostring(key):match("^(%d+)")
      if id and not seen[id] then seen[id] = true; ids[#ids + 1] = id end
    end
    s.ids, s.items, s.sellers = table.concat(ids, ","), nil, nil
  end
  -- the auctions kept for the next scan's sales, when older than any next scan can use (detectSales: TRACK_MAX)
  for rk, tr in pairs(type(db.track) == "table" and db.track or {}) do
    if type(tr) ~= "table" or not tr.t or now - tr.t > TRACK_MAX then db.track[rk] = nil end
  end
  -- the item searches the database has (Record.lua; it keeps the newest KEEP lines)
  if type(db.searches) == "table" and type(A.searches) == "table" then
    for rk, list in pairs(db.searches) do
      local upTo = tonumber(A.searches[rk])
      if upTo and type(list) == "table" then
        local keep = {}
        for _, line in ipairs(list) do
          if (tonumber(tostring(line):match("^(%d+)")) or 0) > upTo then keep[#keep + 1] = line end
        end
        db.searches[rk] = keep
      end
    end
  end
end

-- events ------------------------------------------------------------------------------------------------------------
local ev = CreateFrame("Frame")
ev:RegisterEvent("ADDON_LOADED")
ev:RegisterEvent("AUCTION_HOUSE_SHOW")
ev:RegisterEvent("AUCTION_HOUSE_CLOSED")
ev:RegisterEvent("PLAYER_LOGOUT")
-- (pcall: a client without them must still load the addon)
pcall(ev.RegisterEvent, ev, "OWNED_AUCTIONS_UPDATED")
pcall(ev.RegisterEvent, ev, "AUCTION_HOUSE_AUCTION_CREATED")
ev:SetScript("OnEvent", function(_, e, arg)
  if e == "PLAYER_LOGOUT" then -- right before the game writes the file
    -- an analysis still running ends now, in one go (half a scan learned, and its snapshot not made, would be written)
    if ana.co then
      ana.ms = math.huge
      local run = ana.frame:GetScript("OnUpdate")
      for _ = 1, 3 do if ana.co then pcall(run, ana.frame) end end
    end
    if db and type(db.pending) == "table" then
      local now = time()
      for i = #db.pending, 1, -1 do
        local sc = db.pending[i]
        if type(sc) ~= "table" or (sc.w and now - sc.w > ARCHIVE_GRACE) then table.remove(db.pending, i) end
      end
      if #db.pending == 0 then db.pending = nil end
    end
    if db then pcall(trimForDisk) end -- (nothing here may stop the rest of the write)
    if db and NS.PackDB then pcall(NS.PackDB, db) end -- the biggest tables as a few strings (Pack.lua), last
    return
  end
  if e == "ADDON_LOADED" then
    if arg ~= ADDON then return end
    -- the health check of what the calculation stands on (Learned.lua, the private flipsim.py - 12.12.2026: the deposit
    -- was 0 for six days and nothing said so): its warnings in the chat, and a warning when it is itself old
    local H = AHDealsLearned
    if type(H) == "table" then
      if type(H.t) == "number" and time() - H.t > 12 * 3600 then
        msg(string.format("|cffff9933the health check is %.0f h old - the watcher's tools may have stopped|r", (time() - H.t) / 3600))
      end
      for _, w in ipairs(type(H.warn) == "table" and H.warn or {}) do msg("|cffff9933" .. tostring(w) .. "|r") end
    end
    AHDealsDB = type(AHDealsDB) == "table" and AHDealsDB or {}
    db = AHDealsDB
    if NS.UnpackDB then pcall(NS.UnpackDB, db) end -- the tables written as strings (Pack.lua), before anything reads them
    db.maxPct, db.stackPrice = nil, nil
    if (db.v or 0) < 3 then db.hist, db.histT = nil, nil end -- the history before v3: stack prices, one number per item
    if (db.v or 0) < 5 then db.suffix = nil end -- the suffix index before v5: not against the base of kind and level
    if (db.v or 0) < 6 then -- before v6: no slot in the segments
      db.suffix, db.track = nil, nil
      if type(db.sales) == "table" then
        for _, t in pairs(db.sales) do if type(t) == "table" then t.seg = {} end end
      end
    end
    -- before v7: the same scan was read again minutes later, items missing from the later read counted as bought
    if (db.v or 0) < 7 then db.sales = nil end
    if (db.v or 0) < 8 and type(db.log) == "table" and type(db.hist) == "table" then
      -- before v8 my own auctions were read as the market: their prices out of the price history
      for rk, log in pairs(db.log) do
        local hist = db.hist[rk]
        if type(hist) == "table" and type(log) == "table" then
          for _, e in ipairs(log) do
            local h = e[1] == "P" and e[3] and hist[e[3]]
            if type(h) == "table" then
              local pr = math.floor((tonumber(e[6]) or 0) + 0.5)
              for i = #h, 1, -1 do
                if type(h[i]) == "number" and math.abs(h[i] - pr) <= 1 then table.remove(h, i) end
              end
            end
          end
        end
      end
    end
    db.v = 8
    if type(db.minRoi) ~= "number" then db.minRoi = 100 end
    if type(db.minProfit) ~= "number" then db.minProfit = 5000 end
    if type(db.hist) ~= "table" then db.hist = {} end
    if type(db.histT) ~= "table" then db.histT = {} end
    if db.open == nil then db.open = true end
    if type(db.targets) ~= "table" then db.targets = {} end
    if type(db.suffix) ~= "table" then db.suffix = {} end
    if type(db.sales) ~= "table" then db.sales = {} end
    if type(db.track) ~= "table" then db.track = {} end
    if type(db.buys) ~= "table" then db.buys = {} end
    db.scans = nil -- the short history of scans: now in the archive outside the game
    -- the scans were on disk before this load (see saveSnapshot)
    local loadedAt = time()
    if type(db.snapshot) == "table" and not db.snapshot.w then db.snapshot.w = loadedAt end
    if type(db.pending) == "table" then
      for _, sc in ipairs(db.pending) do if type(sc) == "table" and not sc.w then sc.w = loadedAt end end
    end
    if type(db.low) ~= "table" then db.low = {} end
    if type(db.sfxStats) ~= "table" then db.sfxStats = {} end
    if type(db.sfxNames) ~= "table" then db.sfxNames = {} end
    if type(db.stats) ~= "table" then db.stats = {} end
    if type(db.meanUsers) ~= "table" then db.meanUsers = {} end
    if type(db.family) ~= "table" then db.family = {} end
    if type(db.demandNorm) ~= "table" then db.demandNorm = {} end
    hookBuys()
    if type(db.log) ~= "table" then db.log = {} end
    if type(db.mailSeen) ~= "table" then db.mailSeen = {} end
    if type(db.minSuffix) ~= "number" then db.minSuffix = 1.2 end
    db.undercut, db.unitPrice, db.autosave = nil, nil, nil -- (3.12.2026: no controls any more - no undercut, scans always saved)
    db.duration = 4 -- Auto: 24 h (NS.SellPlan; 6.12.2026 - before: each row the duration that paid the most)
    -- a new Prices.lua (the private pricing.py: the market's sales): the price list works its keys out again
    local AP = type(AHDealsPrices) == "table" and type(AHDealsPrices.keys) == "table" and AHDealsPrices or nil
    if AP and AP.t ~= db.pricesT then
      local rk = realmKey()
      for key in pairs(AP.keys) do NS.ForgetValue(key, rk) end
      db.pricesT = AP.t
    end
    rebandAll()
    tidy()
    -- once (3.12.2026): the keys we sold or got back before the price list weighed our own sales
    if db.valuesV ~= 2 then
      for key in pairs(ownSales(realmKey())) do NS.ForgetValue(key) end
      db.valuesV = 2
    end
    if C_Timer and C_Timer.After then C_Timer.After(20, NS.LoadWanted); C_Timer.After(5, NS.WarmItems) end
  elseif not db then return
  elseif e == "AUCTION_HOUSE_SHOW" then
    ahOpen = true
    ev:RegisterEvent("REPLICATE_ITEM_LIST_UPDATE")
    if not openBtn and AuctionHouseFrame then
      openBtn = CreateFrame("Button", nil, AuctionHouseFrame, "UIPanelButtonTemplate")
      openBtn:SetSize(80, 22); openBtn:SetText("AHDeals")
      openBtn:SetPoint("BOTTOMRIGHT", AuctionHouseFrame, "TOPRIGHT", 0, 2)
      openBtn:SetScript("OnClick", function() toggle() end)
    end
    if db.open then toggle(true) else setStatus() end
    if C_Timer and C_Timer.After then
      C_Timer.After(2, function() queryOwned(true) end)
      if ownedTicker then ownedTicker:Cancel() end
      ownedTicker = C_Timer.NewTicker(60, function() queryOwned() end) -- (a ticker passes itself)
    end
  elseif e == "OWNED_AUCTIONS_UPDATED" then
    readOwned()
  elseif e == "AUCTION_HOUSE_AUCTION_CREATED" then
    -- our own auctions again: readOwned gives the new post its auctionID by item and price (the event comes before the
    -- post is logged, so the ID cannot go to the post here)
    if C_Timer and C_Timer.After then C_Timer.After(2, function() queryOwned(true) end) end
  elseif e == "AUCTION_HOUSE_CLOSED" then
    ahOpen = false
    if ownedTicker then ownedTicker:Cancel(); ownedTicker = nil end
    ev:UnregisterEvent("REPLICATE_ITEM_LIST_UPDATE")
    stopLoading()
    if state ~= "idle" then token = token + 1; state = "idle" end
    if win then win:Hide() end
  elseif e == "REPLICATE_ITEM_LIST_UPDATE" then
    -- ours or another addon's full scan: read once. The event comes again minutes later (1.12.2026: three reads at
    -- 00:45, 00:46 and 00:47, the later ones short of 4000 items - which then looked bought), so while the 15 minutes
    -- since the last scan run, nothing new can come
    -- It also comes with nothing scanned at all (1.12.2026: over and over while standing at the auction house, AHDeals
    -- and OneForAll each reading the same list again and saying so - item data arriving, the other addon reading): a
    -- scan nobody started counts only when the list differs from the one read last.
    if state == "reading" or state == "loading" or (state == "idle" and GetTime() - lastDone < 10) then return end
    if state == "idle" then
      if time() - (db.lastScan or 0) < COOLDOWN - 60 then return end
      local fp = fingerprint()
      if fp == "0" or fp == db.lastPrint then return end
      db.lastScan = time()
    end
    readScan()
  end
end)

-- for Sell.lua ------------------------------------------------------------------------------------------------------
NS.money, NS.msg, NS.variantKey = money, msg, variantKey
function NS.DB() return db end
-- the "Sell at" price a deal of the last day was bought for (the Sell page: such rows are checked and come first; the
-- price itself comes from the price list, NS.Value, as on the Deals page)
function NS.SellPrice(key)
  local t = db.targets[realmKey()] and db.targets[realmKey()][key]
  return t and time() - t[2] <= TARGET_AGE and t[1] or nil
end
-- what the search saw left out after the buy: the cheapest other (false: none), how many, when - nil: not known
function NS.BoughtListing(key)
  local t = db.targets[realmKey()] and db.targets[realmKey()][key]
  if not (t and t[4]) then return nil end
  return t[3] or false, t[4], t[2]
end
-- the chance that an item of the bags sells within the hours at the price, the cheapest other auction being live
-- (for the log: what was foreseen against what happened); and the price against that auction (-1: none)
function NS.SellChance(key, link, hours, price, live)
  local id = tonumber(tostring(key):match("^(%d+)"))
  if not (db and id) then return nil end
  local name = type(link) == "string" and link:match("%[(.-)%]")
  local sfx = name and suffixOf(key, { id = id, name = name }) or nil
  local kind, level, _, slot, quality = itemMeta(id)
  local ratio = (price and live and live > 0) and price / live or nil
  return (sellChance(demandItem(kind, slot, level, quality, sfx), realmKey(), hours, ratio, nil, key)), ratio or -1
end
-- what the own auctions of an item (by name) did: { P, S, E, since, lastPrice } or nil
function NS.PostHistory(name)
  return db and name and postIndex(realmKey())[name] or nil
end
-- the latest scan's listing of a key (the Sell page, before it looks up the price itself): the lowest buyout each
-- (false: none listed), how many auctions and when the scan was made - our own left out (NS.ownScan); nil without a scan
function NS.ScanListing(key)
  if not (groups and scanAt) then return nil end
  local g = groups[key]
  if not g or #g.p == 0 then return false, 0, scanAt end
  local low
  for i = 1, #g.p do if not low or g.p[i] < low then low = g.p[i] end end
  return low, #g.p, scanAt
end

function NS.ShowView(view)
  if not win then return end
  if view ~= "sell" and not (view == "stats" and NS.Stats) and not (view == "history" and NS.History and NS.Stats) then
    view = "deals"
  end
  win.view = view
  if view == "deals" then win.page:Show() else win.page:Hide() end
  NS.Sell.Show(win, view == "sell")
  if NS.Stats then NS.Stats.Show(win, view == "stats") end
  if NS.History then NS.History.Show(win, view == "history") end
  win.tabDeals:SetEnabled(view ~= "deals"); win.tabSell:SetEnabled(view ~= "sell")
  if win.tabStats then win.tabStats:SetEnabled(view ~= "stats") end
  if win.tabHistory then win.tabHistory:SetEnabled(view ~= "history") end
  if view == "deals" then setStatus(); refresh() end
end

-- the log -------------------------------------------------------------------------------------------------------------
-- What was posted, sold, expired and bought - the only real answer to "does it sell, and for how much".
-- db.log[realm] = { { kind, time, key, name, qty, a, b, c, mail }, ... }, the last 14 days (30000 entries at most):
--   "P" posted from the Sell page:  a = price each, b = hours, c = deposit
--   "S" sold:                       a = the price paid (all of it), b = deposit paid back, c = the auction house's cut
--   "E" expired, "C" cancelled:     the item came back by mail
--   "B" bought:                     a = paid (all of it); [12] = the deal it was (db.plan), if it was one
--   "S": [3] = the key of the item last posted under that name (the mail does not tell)
--   "X" sold, seen in our own auctions (an hour before the mail S): a = price each, b and [13] = auctionID
--   "P": [13] = auctionID, once the auction house made it; [14] = the seconds it had left when first seen among our
--        own auctions (its real duration - 3.12.2026: posts logged as 24 h came back after 8 h); [15] = what the price
--        was set against, "cheapest|usual|value|how|confidence|deposit 2h/8h/24h" (copper; empty = not known)
-- S, E, C and B are read from the mailbox when it is open (the auction house's invoices); mail = the time the mail
-- runs out, which tells when it arrived. A mail is logged once: db.mailSeen[realm] remembers it by what it says and
-- when it runs out (two mails saying the same and running out together count as two).
-- 14 days: our own sales weigh in for weeks (PRM.HALF_OWN; 5.12.2026: 3000 entries were 2 days). The old ones go in a
-- batch once a day or 500 entries over (each removal shifts the whole list).
local LOG_MAX, LOG_DAYS, MAIL_SLACK = 30000, 14, 600
function NS.Log(kind, key, name, qty, a, b, c, mail, chance, ratio, plan, ctx)
  if not db then return end
  local rk = realmKey()
  db.log[rk] = db.log[rk] or {}
  local log = db.log[rk]
  -- a sale's mail does not tell the item: the one last posted under that name
  if kind == "S" and not key and name then
    for i = #log, 1, -1 do
      local e = log[i]
      if e[1] == "P" and e[4] == name and e[3] then key = e[3]; break end
    end
  end
  log[#log + 1] = { kind, time(), key or false, name or false, qty or 1, a or 0, b or 0, c or 0, mail or false, chance or false,
    ratio or false, plan or false }
  if ctx then log[#log][15] = ctx end
  local now, n = time(), #log
  if n > LOG_MAX + 500 or (tonumber(log[1][2]) or now) < now - (LOG_DAYS + 1) * 86400 then
    local cut, drop = now - LOG_DAYS * 86400, math.max(0, n - LOG_MAX)
    while drop < n - 1 and (tonumber(log[drop + 1][2]) or now) < cut do drop = drop + 1 end
    for i = 1, n - drop do log[i] = log[i + drop] end
    for i = n - drop + 1, n do log[i] = nil end
  end
  -- a sale or an expiry tells the price list something new about the item (its own sales weigh the most)
  if (kind == "S" or kind == "E") and key and NS.ForgetValue then NS.ForgetValue(key) end
end

-- Vendor sales (14.12.2026, the owner: "AHDeals keeps track live of all we buy and sell - what we take from the mailbox
-- and what we sell to a vendor"): "V" in the log, a = what the vendor paid (all of it). Selling = using a bag item
-- while a merchant is open; read right after the click, while the item is still in its slot (as the friend's
-- Dealinator does), and logged only once the money went up by it (within VENDOR_WAIT s): a click on the buyback tab,
-- or one the merchant refused, is no sale. Uncommon and better only (no grey or white junk). Rule.lua NS.Held takes
-- the unit away; tools/ahdata.py ends its flip with outcome "vendor". (A function of its own: the main chunk is at
-- Lua's 200 locals.)
;(function()
  local VENDOR_WAIT, VENDOR_QUALITY = 5, 2
  local pending, money0, merchant = {}, nil, false
  local lastBag, lastSlot, lastT
  local function onUse(bag, slot)
    if not (db and merchant and bag and slot) then return end
    local now = GetTime()
    if lastBag == bag and lastSlot == slot and lastT == now then return end -- (both hooks for one click)
    lastBag, lastSlot, lastT = bag, slot, now
    local link, count
    if C_Container and C_Container.GetContainerItemInfo then
      local i = C_Container.GetContainerItemInfo(bag, slot)
      if type(i) == "table" and not i.hasNoValue then link, count = i.hyperlink, i.stackCount end
    elseif GetContainerItemInfo then
      local _, c, _, _, _, _, l = GetContainerItemInfo(bag, slot)
      link, count = l, c
    end
    local id = type(link) == "string" and tonumber(link:match("item:(%d+)"))
    if not id then return end
    local _, _, sell, _, quality = itemMeta(id)
    if not (sell and sell > 0) or (quality or 0) < VENDOR_QUALITY then return end
    count = math.max(1, tonumber(count) or 1)
    if #pending == 0 then money0 = GetMoney() end
    pending[#pending + 1] = { link = link, q = count, price = sell * count, t = now }
  end
  local f = CreateFrame("Frame")
  for _, e in ipairs({ "MERCHANT_SHOW", "MERCHANT_CLOSED", "PLAYER_MONEY" }) do pcall(f.RegisterEvent, f, e) end
  f:SetScript("OnEvent", function(_, e)
    if e == "MERCHANT_SHOW" then merchant = true
    elseif e == "MERCHANT_CLOSED" then merchant = false
    elseif e == "PLAYER_MONEY" and #pending > 0 then
      local now = GetMoney()
      local gain = now - (money0 or now)
      money0 = now
      while pending[1] and GetTime() - pending[1].t > VENDOR_WAIT do table.remove(pending, 1) end
      while pending[1] and gain >= pending[1].price do
        local p = table.remove(pending, 1)
        gain = gain - p.price
        pcall(NS.Log, "V", variantKey(p.link), p.link:match("%[(.-)%]"), p.q, p.price)
      end
    end
  end)
  if C_Container and C_Container.UseContainerItem then hooksecurefunc(C_Container, "UseContainerItem", onUse) end
  if type(UseContainerItem) == "function" then hooksecurefunc("UseContainerItem", onUse) end
end)()

-- "Auction expired: %s" -> a pattern for the subject of such a mail
local function subjectPattern(fmt, fallback)
  if type(fmt) ~= "string" or fmt == "" then return fallback end
  return "^" .. fmt:gsub("[%^%$%(%)%.%[%]%*%+%-%?]", "%%%0"):gsub("%%s", ".+") .. "$"
end
local expiredPattern = subjectPattern(AUCTION_EXPIRED_MAIL_SUBJECT, "^Auction expired: .+$")
local cancelPattern = subjectPattern(AUCTION_REMOVED_MAIL_SUBJECT, "^Auction cancelled: .+$")

NS.SubjectPattern, NS.MAIL_SLACK = subjectPattern, MAIL_SLACK

-- mail i of the inbox as the log keeps it: kind (S sold, B bought, E expired, C cancelled), the item, the price, and
-- when it runs out (nil: not about an auction of ours)
function NS.MailEntry(i, now)
  local _, _, _, subject, _, _, daysLeft, itemCount = GetInboxHeaderInfo(i)
  local invoice, itemName, _, bid, buyout, deposit, consignment, _, _, _, count = GetInboxInvoiceInfo(i)
  local kind, name, key, qty, a, b, c, link
  if invoice == "seller" then
    kind, name, qty, a, b, c = "S", itemName, tonumber(count), (bid and bid > 0) and bid or buyout, deposit, consignment
  elseif invoice == "buyer" then
    kind, name, qty, a = "B", itemName, tonumber(count), (bid and bid > 0) and bid or buyout
  elseif not invoice and type(subject) == "string" and itemCount and itemCount > 0 then
    if subject:match(expiredPattern) then kind = "E" elseif subject:match(cancelPattern) then kind = "C" end
  end
  if not kind then return end
  if kind ~= "S" and GetInboxItem then -- the item in the mail tells which one it was
    local total = 0
    for at = 1, 16 do
      local n, _, _, cnt = GetInboxItem(i, at)
      if n then
        total = total + (tonumber(cnt) or 1)
        link = link or (GetInboxItemLink and GetInboxItemLink(i, at))
        name = name or n
      end
    end
    if link then key, name = variantKey(link), link:match("%[(.-)%]") or name end
    if total > 0 then qty = total end
  end
  local runsOut = (now or time()) + (tonumber(daysLeft) or 0) * 86400
  return { sig = kind .. "|" .. tostring(name) .. "|" .. tostring(a or 0) .. "|" .. tostring(qty or 1), runsOut = runsOut,
           kind = kind, key = key, link = link, name = name, qty = qty, a = a, b = b, c = c }
end

-- a mail gone from the inbox (Mail.lua takes them): the next one just like it is a new one, to be logged
function NS.MailForget(sig, runsOut)
  local seen = db and db.mailSeen and db.mailSeen[realmKey()]
  for _, e in ipairs(seen and seen[sig] or {}) do
    if math.abs(e[1] - runsOut) < MAIL_SLACK then e[2] = math.max(0, e[2] - 1); return end
  end
end

-- logs the mails not logged before; returns the auction mails there are now, by sig: { { runsOut, n }, ... }
local mailQueued = false
local function scanInbox()
  mailQueued = false
  if not (db and GetInboxNumItems and GetInboxHeaderInfo and GetInboxInvoiceInfo) then return end
  local rk, now = realmKey(), time()
  db.mailSeen[rk] = db.mailSeen[rk] or {}
  local seen = db.mailSeen[rk]
  for sig, list in pairs(seen) do -- mails that have run out
    for i = #list, 1, -1 do
      if list[i][1] < now then table.remove(list, i) end
    end
    if #list == 0 then seen[sig] = nil end
  end

  local found = {}
  for i = 1, GetInboxNumItems() or 0 do
    local m = NS.MailEntry(i, now)
    if m then
      if m.link then NS.SaveStats(m.key, m.link) end
      local list = found[m.sig]
      if not list then list = {}; found[m.sig] = list end
      local hit
      for _, f in ipairs(list) do
        if math.abs(f.runsOut - m.runsOut) < MAIL_SLACK then hit = f; break end
      end
      if hit then hit.n = hit.n + 1 else m.n = 1; list[#list + 1] = m end
    end
  end

  for sig, list in pairs(found) do
    seen[sig] = seen[sig] or {}
    for _, f in ipairs(list) do
      local s
      for _, e in ipairs(seen[sig]) do
        if math.abs(e[1] - f.runsOut) < MAIL_SLACK then s = e; break end
      end
      if not s then s = { f.runsOut, 0 }; table.insert(seen[sig], s) end
      for _ = s[2] + 1, f.n do
        local plan = f.kind == "B" and f.key and type(db.plan) == "table" and db.plan[f.key] or nil
        NS.Log(f.kind, f.key, f.name, f.qty, f.a, f.b, f.c, math.floor(f.runsOut), nil, nil, plan)
      end
      if f.n > s[2] then s[2] = f.n end
    end
  end
  return found
end
NS.ScanInbox = scanInbox

local mailEv = CreateFrame("Frame")
pcall(mailEv.RegisterEvent, mailEv, "MAIL_INBOX_UPDATE")
mailEv:SetScript("OnEvent", function()
  if mailQueued or not db then return end
  mailQueued = true
  C_Timer.After(1, function()
    local ok, err = pcall(scanInbox)
    if not ok then mailQueued = false; msg("Reading the mailbox failed: " .. tostring(err)) end
  end)
end)

-- "/ahdeals log": the totals. An auction posted from the Sell page is matched with the first sold / expired mail of
-- the same item after it - that gives the share sold per duration.
local function logSummary()
  local log = db.log[realmKey()] or {}
  local open, byHours = {}, {}
  local n = { P = 0, S = 0, E = 0, C = 0, B = 0 }
  local bought, sold, cut, lost = 0, 0, 0, 0
  for _, e in ipairs(log) do
    local kind, name, a, c = e[1], e[4], e[6] or 0, e[8] or 0
    n[kind] = (n[kind] or 0) + 1
    if kind == "P" then
      if name then
        open[name] = open[name] or {}
        table.insert(open[name], e)
      end
    elseif kind == "B" then bought = bought + a
    else
      if kind == "S" then sold, cut = sold + a, cut + c end
      local q = name and open[name]
      local posted = q and table.remove(q, 1)
      if posted and kind ~= "C" then
        local h = posted[7] or 0
        byHours[h] = byHours[h] or { S = 0, E = 0 }
        byHours[h][kind] = byHours[h][kind] + 1
        if kind == "E" then lost = lost + (posted[8] or 0) end
      end
    end
  end
  msg(string.format("Log: %d posted, %d sold, %d expired, %d cancelled, %d bought.", n.P, n.S, n.E, n.C, n.B))
  msg("Bought for " .. money(bought) .. ", sold for " .. money(sold - cut) .. " after the cut, deposits lost on expired auctions " .. money(lost) .. ".")
  local curve, stats = sellCurve(realmKey())
  for _, b in ipairs(BINS) do
    local st = stats[b]
    if st[1] > 0 then
      msg(string.format("Posted %s: %d, %d sold - now %d%% per 8 h auction.", BIN_TEXT[b], st[1], st[2], math.floor(curve[b] * 100 + 0.5)))
    end
  end
  for _, h in ipairs({ 2, 8, 24 }) do
    local t = byHours[h]
    if t and t.S + t.E > 0 then
      msg(string.format("%d h: %d sold, %d expired (%d%% sold).", h, t.S, t.E, math.floor(t.S / (t.S + t.E) * 100 + 0.5)))
    end
  end
  local out, gone, readAt = NS.OwnedCount()
  if readAt then msg(string.format("Own auctions: %d out, %d of them sold (read %d s ago).", out, gone, time() - readAt)) end
  if NS.SearchCount then msg(string.format("Item searches kept since the last /reload: %d.", NS.SearchCount())) end
end

-- "/ahdeals selltest": the price trial so far (NS.TrialProbs) - per case, each price's posts, share sold, what a unit
-- brings and how often it is drawn now (near: as with the cheapest other at 1.25 x the worth)
function NS.TrialReport()
  local names = { none = "none out", near = "cheapest other 1.1-1.3 x", far = "cheapest other 1.3 x and more" }
  msg(string.format("Price trial, first posts of the last %d days (a unit that does not sell then brings %.2f x its worth):",
    PRM.SELL_WINDOW, PRM.SELL_FALL))
  for _, case in ipairs({ "none", "near", "far" }) do
    local arms = {}
    for i, m in ipairs(PRM.SELL_ARMS) do
      if case ~= "near" or m <= 1.25 then arms[#arms + 1] = { i = i, r = m } end
    end
    local parts = {}
    for _, a in ipairs(NS.TrialProbs(case, arms)) do
      parts[#parts + 1] = string.format("%.2fx: %d sold of %d (%d%%), brings %.2f, drawn %d%%", PRM.SELL_ARMS[a.i], a.s, a.n,
        math.floor(100 * a.q + 0.5), a.e, math.floor(100 * a.p + 0.5))
    end
    msg(names[case] .. " - " .. table.concat(parts, "; "))
  end
end

SLASH_AHDEALS1 = "/ahdeals"
SlashCmdList["AHDEALS"] = function(s)
  if not db then return end
  s = (s or ""):lower():match("^%s*(.-)%s*$")
  if s == "log" then logSummary()
  elseif s == "selltest" or s == "trial" then NS.TrialReport()
  elseif s == "timing" then if NS.TimingReport then NS.TimingReport() end
  elseif s == "scan" then
    local left = cooldownLeft()
    if not ahOpen then print("|cffffd100AHDeals|r: open the auction house first.")
    elseif state ~= "idle" or ana.co then print("|cffffd100AHDeals|r: a scan is running.")
    elseif left > 0 then print(string.format("|cffffd100AHDeals|r: the next scan in %d min.", math.ceil(left / 60)))
    else NS.scanAsked = true; print("|cffffd100AHDeals|r: scanning..."); startScan() end
  else toggle() end
end

local ADDON, NS = ...

-- The Sell page: the items of the bags that can be auctioned, one row per item (random bonuses apart), shown as on the
-- Deals page (level, type, the suffix alone). Every row is checked (5.12.2026: before, only the ones bought as deals)
-- but those unchecked before (db.sellSkip[item ID], kept between sessions), and every row's price is looked up by
-- itself. Checked rows are posted one per click on "Post next" (the game wants a click for every auction - a key
-- binding or the macro /run AHDeals_PostNext() is one too), the row marked green first. A click on a row shows its
-- auctions in the auction house.
-- The price of a row: what it is worth by the price list (NS.Value - the same value as on the Deals page), against
-- the lowest buyout on the auction house: at first the latest scan's (NS.ScanListing, when it is at most half an hour
-- old - every row has a price at once), looked up live for the row posted next and the one after it (again when older
-- than a minute: "Post next" never posts at a price older than that), for rows the scan does not know and for those
-- it holds back. An item bought from the Deals page goes by what the Buy page's look-up saw when it found the deal
-- (NS.BoughtListing), with no look-up of its own (6.12.2026: one query less an item).
-- 6.12.2026: the newest of the scan, the Buy page's look-up and the latest sweep (NS.BrowseListing: the lowest price of
-- each item in a suffix search, when none of ours was among them) is posted at with no look-up while it is at most
-- LISTING_FRESH old; a newer one replaces an older one. A look-up is made only for a row none of them knows:
--   1. listed: the lowest buyout, but never above the worth
--   2. nothing listed: the worth
--   3. held back (red) when the lowest buyout is far below the worth (SELL_GUARD) - wait for that one to go - or when
--      a vendor pays about as much
--   (8.12.2026: cheaper copies a look-up saw that are deals by the Buy page's rules are bought first - Post next buys
--   them one a click, then posts ours at the price without them: buyFirst)
--   4. not looked up yet (unchecked rows, no fresh scan): its worth, in grey - looked up when checked, before posting
--   then down to 80 % of the worth when the sell model says a faster sale pays for it, and the duration
--   that pays the most (always: 3.12.2026) (NS.BestPost: the chance it sells against the deposits and the waiting); the row
--   shows the chance it sells in that post
--   A price typed into the gold / silver / copper boxes for the selected row overrules all of it; "Post selected"
--   posts that one row for the price in the boxes.
-- Stackable goods go up as one auction with everything in the bags, other items one at a time.
-- A post the game did not take (no change in the bags within TIMEOUT - "auction house busy" and the like) stays ready:
-- the next "Post next" tries it again, held back after POST_TRIES. A post the game says no to at once (its throttle
-- dropped it, or an error) is ready again at once (6.12.2026: before, Post next waited the whole TIMEOUT), and Post next
-- waits while the throttle is busy (a post sent then is dropped).
-- Each click on Post next is logged (db.postLog, the last 500 - tools/timing.py): "time|key|outcome|ms|error", outcome
-- posted (ms: the click to the bags' change), dropped / error (the game said no), timeout (no answer in TIMEOUT), look-up
-- (the price was too old: looked up, the next click posts), busy (the throttle was busy: nothing sent).

local S = {}
NS.Sell = S

local ROWS, ROW_H, WIDTH = 14, 20, 600
local TIMEOUT = 5
local POST_TRIES = 3 -- posts the game did not take before the row is held back
local POST_QUIET = 4 -- s after a post: no look-ups but the next row's (8.12.2026)
local SCAN_FRESH = 30 * 60 -- s: the latest scan's lowest price stands in for a look-up until it is this old
local HOLD_AGAIN = 5 * 60 -- s: a row held back is looked up again when its look-up is this old (25.12.2026: once only before)
local LISTING_FRESH = 30 * 60 -- s: a lowest price this old at most is posted at, with no look-up
-- (6.12.2026: what the Buy page's look-up saw, 15 -> 30 min, and the scan's and the sweep's as well (before: looked up
-- when older than a minute). Every look-up Post next still had to make was of an item bought 15-17 min before; a new,
-- cheaper auction of the same item came in 8.5 % of look-ups 5-15 min apart, 8.2 % 15-30 min, 26 % 30-60 min)
-- what the price is set against is new enough to post at: a look-up, the scan, the Buy page's look-up or the sweep at
-- most LISTING_FRESH old (- ahead: that much sooner, for the rows looked up before their turn)
local function freshEnough(st, ahead)
  local within = LISTING_FRESH - (ahead or 0)
  if st.liveT then return GetTime() - st.liveT <= within end
  return st.scanT ~= nil and time() - st.scanT <= within
end
local GUARD = NS.P and NS.P.SELL_GUARD or 0.7 -- (AHDeals.lua PRM)

local function postLog(key, outcome, ms, err)
  local db = NS.DB and NS.DB()
  if not db then return end
  if type(db.postLog) ~= "table" then db.postLog = {} end
  local L = db.postLog
  L[#L + 1] = string.format("%d|%s|%s|%d|%s", time(), tostring(key), outcome, math.floor((ms or 0) + 0.5),
    (tostring(err or ""):gsub("|", "/")))
  while #L > 500 do table.remove(L, 1) end
end
-- the game offers 2, 8 and 24 hours (1, 2, 3)
local HOURS = { 2, 8, 24 }
local REQUIRED = { "SendSearchQuery", "GetItemKeyFromItem", "GetItemCommodityStatus", "PostItem", "PostCommodity" }
local COLS = { -- title, justify, x, width
  { "Lvl", "RIGHT", 44, 20 }, { "Type", "LEFT", 70, 76 }, { "Item", "LEFT", 150, 124 },
  { "Price", "RIGHT", 278, 74 }, { "24 h", "CENTER", 360, 36 }, { "Sold / unsold", "LEFT", 404, 188 },
}
local PRICE_COL, ODDS_COL, HIST_COL = 4, 5, 6

local money, msg = NS.money, NS.msg
local page, ahOpen = nil, false
local items, state, offset, selected = {}, {}, 0, nil
local static = {} -- [key] = { typeName, level, order, short }: what is shown of an item that does not change
local searching, missing
local refresh

-- bags ----------------------------------------------------------------------------------------------------------------
local function numSlots(bag)
  local f = (C_Container and C_Container.GetContainerNumSlots) or GetContainerNumSlots
  return f and f(bag) or 0
end
-- link, count, texture, quality, item ID, bound
local function bagInfo(bag, slot)
  if C_Container and C_Container.GetContainerItemInfo then
    local t = C_Container.GetContainerItemInfo(bag, slot)
    if t then return t.hyperlink, t.stackCount, t.iconFileID, t.quality, t.itemID, t.isBound end
  elseif GetContainerItemInfo then
    local tex, count, _, quality, _, _, link, _, _, id = GetContainerItemInfo(bag, slot)
    return link, count, tex, quality, id, nil
  end
end
local function location(l)
  return ItemLocation and ItemLocation.CreateFromBagAndSlot and ItemLocation:CreateFromBagAndSlot(l.bag, l.slot) or nil
end
local function sellable(l, bound)
  if bound then return false end
  local A, loc = C_AuctionHouse, location(l)
  if ahOpen and loc and A and A.IsSellItemValid then
    local ok, valid = pcall(A.IsSellItemValid, loc, false)
    if ok then return valid and true or false end
  end
  return true
end

-- the price boxes (gold, silver, copper) of the selected row; boxed: the price put in them by us - only another one was
-- typed (25.12.2026: they were held against the row's price, so one looked up after the click made the old price in the
-- boxes a typed one, over every rule)
local boxed
local function setBoxes(copper)
  boxed = copper and math.floor(copper + 0.5) or nil
  if not page then return end
  if not copper then page.gold:SetText(""); page.silver:SetText(""); page.copper:SetText(""); return end
  copper = math.floor(copper + 0.5)
  page.gold:SetText(tostring(math.floor(copper / 10000)))
  page.silver:SetText(tostring(math.floor(copper / 100) % 100))
  page.copper:SetText(tostring(copper % 100))
end
local function readBoxes()
  local v = (tonumber(page.gold:GetText()) or 0) * 10000 + (tonumber(page.silver:GetText()) or 0) * 100 + (tonumber(page.copper:GetText()) or 0)
  return v > 0 and math.floor(v) or nil
end

-- the selected row has a new price and nothing is typed: the boxes show it
local function syncBoxes()
  local st = selected and state[selected]
  local cur = st and (st.manual or st.price)
  cur = cur and math.floor(cur + 0.5) or nil
  if st and cur ~= boxed and readBoxes() == boxed then setBoxes(cur) end
end

-- 8.12.2026, the owner: "cheaper ones that came up when we sell - buy them when they are deals too, so ours goes up at
-- the price we want after": of the auctions a look-up saw (st.auctions), the cheapest of the row's key that are deals
-- by the Buy page's rules (NS.JudgeAuctions: Min profit, Min ROI, the copies its sales allow) are bought first - one a
-- click on Post next (NS.BuyClick, as the Buy button) - and ours is priced against what is left. Once a look-up: what a
-- purchase took (bought, or gone to someone else) comes off, no new judging until the next look-up.
local boughtHere = {} -- [key] = copies bought so on this page this session (they count against the copies allowed)
local function buyFirst(key, st, worth, conf, info)
  local all = st.auctions
  if not all then return st.live, st.liveN, nil end
  local r = st.buyR
  if r then
    local still = {}
    for _, a in ipairs(r.list or {}) do still[a.id] = true end
    for i = #all, 1, -1 do
      if r.ids[all[i].id] and not still[all[i].id] then table.remove(all, i) end
    end
    boughtHere[key] = r.have + (r.bought or 0)
  elseif worth and NS.JudgeAuctions and NS.BuyClick then
    local same = {}
    for _, a in ipairs(all) do if a.same then same[#same + 1] = a end end
    local res = NS.JudgeAuctions(same, key, worth, conf, info, st.id, boughtHere[key])
    if res then
      r = { key = key, itemKey = st.itemKey, list = {}, ids = {}, qty = res.qty, left = res.qty, hi = res.hi, gen = st.lookGen,
        at = time(), have = boughtHere[key] or 0, sell = res.sell, cost = res.cost, next = res.next, others = res.others,
        hours = res.hours, odds = res.odds, exp = res.exp, conf = conf, buyFirst = true,
        g ={ id = st.id, name = st.name, tex = st.tex, quality = st.quality } }
      for i, a in ipairs(res.list) do r.list[i], r.ids[a.id] = a, true end
      st.buyR = r
    end
  end
  -- the cheapest and how many as the look-up saw them, less what is gone; and once the purchases are made
  local toBuy, n = {}, 0
  if r then
    for _, a in ipairs(r.list or {}) do
      if n >= (r.left or 0) then break end
      toBuy[a.id], n = true, n + 1
    end
  end
  local low, after, afterN = nil, nil, 0
  for _, a in ipairs(all) do
    low = low or a.unit
    if not toBuy[a.id] then after, afterN = after or a.unit, afterN + 1 end
  end
  st.live, st.liveN = low and math.floor(low) or nil, #all
  return after and math.floor(after) or nil, afterN, n > 0 and n or nil
end

-- the price of a row from what is known about it
local function decide(key, st)
  st.note, st.prov, st.arm = nil, nil, nil
  st.odds, st.hours, st.why = nil, nil, nil
  if st.manual then st.price, st.src, st.status, st.why = st.manual, "typed in", "ready", "typed in by you"; return end
  -- the value of the Deals page: our sales and unsold, the API's, the scans, its suffix and the alternatives in one
  -- (3.12.2026: before, this page had its own - the Deals page's "Sell at" for a day, the usual cheapest of Market.lua,
  -- 10 % under our last unsold - and the two pages disagreed)
  local worth, _, conf, info
  if NS.Value then worth, _, conf, info = NS.Value(key, st.id, st.name, st.quality, st.tex) end
  st.worth, st.conf, st.info = worth, conf, info
  st.hist = NS.PostHistory and NS.PostHistory(st.name) -- (shown: how often ours ran out; the value has it already)
  st.fair = NS.MarketFair and NS.MarketFair(key) -- (for the log only)
  local lowest = st.liveT and "lowest on the AH" or st.from == "bought" and "lowest when bought"
    or st.from == "sweep" and "lowest in the sweep" or "lowest in the scan"
  if not (st.liveT or st.scanT) then
    -- not looked up yet: its worth for now (never posted at that - "Post next" looks it up first)
    st.price, st.src, st.status = worth and math.max(1, math.floor(worth)) or nil, worth and "worth - not looked up yet", nil
    st.prov = worth and true or nil
    return
  end
  -- the one sell analysis, as the Buy page judged it (NS.SellPlan): the price and duration with the most expected
  local db = NS.DB()
  local live, liveN, buyN = buyFirst(key, st, worth, conf, info)
  st.buyN, st.buyNote = buyN, nil
  -- (first: none of ours ran out since its last sale - the sell test's higher price is for a first post only)
  local plan = NS.SellPlan and NS.SellPlan(key, worth, info, live, liveN, st.vendor, st.id,
    db.duration ~= 4 and { HOURS[db.duration or 2] } or nil, not (st.hist and (st.hist.since or 0) > 0))
  if not plan then st.price, st.src, st.status, st.note = nil, nil, "hold", "not known - type a price"; return end
  st.worth = plan.worth
  st.price, st.hours, st.odds, st.status, st.arm = plan.price, plan.hours, plan.odds, "ready", plan.arm
  -- (17.12.2026, the owner: we bought it to sell at about the cheapest - the guard must not block that) bought cheap: the
  -- cheapest still pays well (the tooltip's "Profit at this price" not red) - post at it instead of waiting
  local flip = plan.status == "guard" and NS.FlipSoFar and NS.FlipSoFar(key, plan.price, st.vendor)
  if flip and flip.net and flip.net >= 2 * flip.dep then plan.status, plan.src, plan.paid = "ready", "bought", flip.paid end
  if plan.status == "guard" then
    -- far under its worth: that one is a deal, soon bought (1.12.2026: ours under 0.7 x the usual price sold no more
    -- often) - wait for it to go
    st.src, st.status, st.hours, st.odds = lowest, "hold", nil, nil
    st.note = "the cheapest (" .. money(live) .. ") is far below its worth (" .. money(plan.worth) .. ") - wait for it to go"
  else
    -- why this price, in words (the tooltip - 15.12.2026, the owner: "why do we pick the price we pick?"); st.src the
    -- short form for the log
    local base, p = plan.worth, plan.price
    local pct = math.floor(100 * p / base - 100 + 0.5)
    local why
    if plan.step and plan.last and plan.last > 0 and plan.src == "step" then
      why = string.format("your last %s at %s: %+d%% from that", plan.step == "S" and "sold" or "came back unsold",
        money(plan.last), math.floor(100 * p / plan.last - 100 + 0.5))
    elseif plan.src == "faster" then why = string.format("%d%% under the base price sells faster and brings more", -pct)
    elseif plan.src == "test" then local t = plan.trial; why = string.format("price test (%d of %d sold at it)", t and t.s or 0, t and t.n or 0)
    elseif plan.src == "lift" then why = string.format("nothing cheaper listed: %+d%% over the base price", pct)
    elseif plan.src == "bought" then
      why = "at the cheapest listed (" .. money(p) .. ") - far under its worth, but bought for " .. money(plan.paid)
    elseif plan.src == "lowest" then why = "just under the cheapest listed (" .. money(live or p) .. ")"
    else why = "the base price" end
    if plan.capped then why = why .. " - base held to the usual cheapest" end
    st.why = why
    st.src = string.format("%+d%% %s", pct, plan.src or "")
  end
  -- never next to what a vendor pays: the auction house must bring 1.5 x that after its cut, else the vendor
  if plan.status == "vendor" then
    st.status, st.note = "hold", "sell to a vendor (" .. money(plan.vendor) .. ") - " .. money(st.price) .. " on the AH is too close"
    -- (it ran out too often for that little more than a vendor pays - NS.SellPlan, TIME_GOLD)
    if plan.gaveUp then
      st.note = string.format("sell to a vendor (%s) - it ran out %d times in a row, %s on the AH is not worth another try",
        money(plan.vendor), plan.gaveUp, money(st.price))
    end
  end
  -- cheaper deals to buy first (buyFirst): Post next buys them, then posts ours at this price (or holds it back)
  if buyN then st.buyNote, st.status = st.status == "hold" and (st.note or "held back") or nil, "buy" end
end

S.Decide = decide -- (for tests)
S.Items = function() return items end -- (for tests)

-- the item IDs unchecked on this page (kept: unchecked again next time)
local function skipped()
  local db = NS.DB()
  if not db then return {} end
  if type(db.sellSkip) ~= "table" then db.sellSkip = {} end
  return db.sellSkip
end
local function setChecked(it, on)
  it.st.checked = on and true or false
  if it.id then skipped()[it.id] = (not on) or nil end
end

-- the name in the list as on the Deals page: the suffix alone ("Gorilla", "Shadow Wrath"), the item's name without
-- one, in the color of its quality
local function shortName(it)
  local name
  if it.key:match("::%d+$") then
    local sfx = NS.SuffixName and NS.SuffixName(it.key)
    if not sfx then
      local base = C_Item and C_Item.GetItemNameByID and C_Item.GetItemNameByID(it.id)
      if base and base ~= "" and it.name:sub(1, #base) == base then sfx = it.name:sub(#base + 2) end
      sfx = (sfx and sfx ~= "") and sfx or it.name:match(".* (of .+)$")
    end
    name = sfx and (sfx:gsub("^of the ", ""):gsub("^of ", "")) or nil
  end
  if not name or name == "" then name = it.name end
  local q = it.quality and ITEM_QUALITY_COLORS and ITEM_QUALITY_COLORS[it.quality]
  return q and q.hex and (q.hex .. name .. "|r") or name
end

local function rebuild()
  local byKey, list = {}, {}
  for bag = 0, 4 do
    for slot = 1, numSlots(bag) do
      local link, count, tex, quality, id, bound = bagInfo(bag, slot)
      local key = link and id and NS.variantKey(link)
      local l = { bag = bag, slot = slot }
      if key and sellable(l, bound) then
        local it = byKey[key]
        if not it then
          local info = (C_Item and C_Item.GetItemInfo) or GetItemInfo
          local vendor = info and select(11, info(link)) or nil
          it = { key = key, id = id, link = link, name = link:match("%[(.-)%]") or "", tex = tex, quality = quality, count = 0, locs = {},
            vendor = tonumber(vendor) }
          -- (kept per key: worked out once, not at every change of the bags)
          local sc = static[key]
          if not sc then
            sc = {}
            if NS.ItemInfo then sc.typeName, sc.level, sc.order = NS.ItemInfo(id) end
            sc.short = shortName(it)
            if sc.typeName ~= "Other" then static[key] = sc end
          end
          it.typeName, it.level, it.order, it.short = sc.typeName, sc.level, sc.order, sc.short
          byKey[key] = it; list[#list + 1] = it
        end
        it.count = it.count + (count or 1)
        it.locs[#it.locs + 1] = l
      end
    end
  end
  -- what left the bags while "posting" was posted
  for key, st in pairs(state) do
    local it = byKey[key]
    if (st.status == "posting" or st.postLate) and (not it or it.count < (st.postCount or 0)) then
      if st.status == "posting" then postLog(key, "posted", (GetTime() - st.postT) * 1000) end
      NS.Log("P", key, st.link and st.link:match("%[(.-)%]"), st.postQty, st.postPrice, st.postHours, st.postDeposit, nil, st.postChance, st.postRatio, nil,
        st.postCtx)
      if NS.SaveStats then NS.SaveStats(key, st.link) end
      st.status, st.postLate, st.postFails = nil, nil, nil
      if it then decide(key, st) end
    end
    if not it then
      state[key] = nil
      if selected == key then selected = nil; setBoxes(nil) end
    end
  end
  for _, it in ipairs(list) do
    local st = state[it.key]
    if not st then
      -- checked: all but those unchecked before (a deal bought to sell always)
      local deal = NS.SellPrice(it.key) ~= nil
      st = { checked = deal or not skipped()[it.id], deal = deal, name = it.name }
      state[it.key] = st
    end
    st.id, st.key, st.quality, st.tex = it.id, it.key, it.quality, it.tex
    it.st = st
    st.vendor = it.vendor or st.vendor
    -- until the row is looked up (a price at once for every row): the newest of the latest scan's lowest price, what
    -- the Buy page saw left out once it bought this (NS.BoughtListing) and the latest sweep's (NS.BrowseListing),
    -- SCAN_FRESH old at most; a newer one than the row has replaces it
    if not st.liveT and st.status ~= "searching" and st.status ~= "posting" and not st.postFails and not st.manual then
      local low, n, t, from
      for _, f in ipairs({ { NS.ScanListing, "scan" }, { NS.BoughtListing, "bought" }, { NS.BrowseListing, "sweep" } }) do
        local l, c, at = nil, nil, nil
        if f[1] then l, c, at = f[1](it.key) end
        if l ~= nil and at and (not t or at > t) then low, n, t, from = l, c, at, f[2] end
      end
      if low ~= nil and time() - t <= SCAN_FRESH and (not st.scanT or t > st.scanT) then
        st.live, st.liveN, st.scanT, st.from = low or nil, n, t, from
        decide(it.key, st)
      end
    end
    -- nothing to go by yet: its worth for now
    if not st.liveT and not st.scanT and not st.status and not st.prov and not st.manual then decide(it.key, st) end
  end
  -- in the order they are posted: checked, held back, unchecked; the deals first, then by type and level as on the
  -- Deals page
  local function group(st) return st.checked and (st.status == "hold" and 2 or 1) or 3 end
  table.sort(list, function(a, b)
    local ga, gb = group(a.st), group(b.st)
    if ga ~= gb then return ga < gb end
    if a.st.deal ~= b.st.deal then return a.st.deal end
    if (a.order or 99) ~= (b.order or 99) then return (a.order or 99) < (b.order or 99) end
    if (a.level or 0) ~= (b.level or 0) then return (a.level or 0) < (b.level or 0) end
    return a.name < b.name
  end)
  items = list
end

-- looking up the lowest price ----------------------------------------------------------------------------------------
-- (Send.lua: the throttle free and nothing of the game's queued - a message sent then would make it drop that one)
local function throttleReady()
  if NS.Free then return NS.Free() end
  local f = C_AuctionHouse and C_AuctionHouse.IsThrottledMessageSystemReady
  return not f or f()
end

local function startSearch(it)
  local A, loc = C_AuctionHouse, location(it.locs[1])
  if not loc then return false end
  local ok, status = pcall(A.GetItemCommodityStatus, loc)
  if not ok or not status or status == 0 then return false end -- 0: the game does not know the item yet
  local ok2, itemKey = pcall(A.GetItemKeyFromItem, loc)
  if not ok2 or not itemKey then return false end
  it.commodity = status == 2
  local order = Enum and Enum.AuctionHouseSortOrder
  local sort = it.commodity and (order and order.Price or 0) or (order and order.Buyout or 4)
  searching = { key = it.key, id = it.id, itemKey = itemKey, commodity = it.commodity, t = GetTime() }
  -- (held back after POST_TRIES or no answer: it starts over)
  if it.st.status == "hold" then it.st.postFails = nil end
  it.st.status, it.st.again = "searching", nil
  if NS.AHTag then NS.AHTag("selllook") end
  A.SendSearchQuery(itemKey, { { sortOrder = sort, reverseSort = false } }, false)
  return true
end

-- the lowest buyout per unit in the answer (the list comes sorted, the first 50 are enough), and how many others
-- are listed (the rows of the answer that are not ours - for gear: the copies; NS.SellOdds)
local function lowest(s)
  local A, low, n = C_AuctionHouse, nil, 0
  if s.commodity then
    for i = 1, math.min(A.GetNumCommoditySearchResults(s.id) or 0, 50) do
      local r = A.GetCommoditySearchResultInfo(s.id, i)
      local price = r and not r.containsOwnerItem and r.unitPrice
      if price and price > 0 then n = n + 1; if not low or price < low then low = price end end
    end
  else
    for i = 1, math.min(A.GetNumItemSearchResults(s.itemKey) or 0, 50) do
      local r = A.GetItemSearchResultInfo(s.itemKey, i)
      local price = r and not r.containsOwnerItem and r.buyoutAmount
      if price and price > 0 then
        n = n + 1
        if r.quantity and r.quantity > 1 then price = price / r.quantity end
        if not low or price < low then low = price end
      end
    end
  end
  return low and math.floor(low) or nil, n
end

-- 8.12.2026: the answer's auctions that are not ours (gear), the cheapest first - same: of the row's own key (those
-- Post next may buy before ours goes up - buyFirst)
local function auctionsOf(s)
  local A, list = C_AuctionHouse, {}
  for i = 1, math.min(A.GetNumItemSearchResults(s.itemKey) or 0, 50) do
    local r = A.GetItemSearchResultInfo(s.itemKey, i)
    if r and not r.containsOwnerItem and r.auctionID and r.buyoutAmount and r.buyoutAmount > 0 and not (NS.IsGone and NS.IsGone(r.auctionID)) then
      local q = (r.quantity and r.quantity > 0) and r.quantity or 1
      list[#list + 1] = { id = r.auctionID, price = r.buyoutAmount, q = q, unit = r.buyoutAmount / q,
        same = r.itemLink and NS.variantKey(r.itemLink) == s.key or false }
    end
  end
  table.sort(list, function(x, y) return x.unit < y.unit end)
  return list
end

local lookNext
local function searchAnswer(commodity, arg)
  local s = searching
  if not s or s.commodity ~= commodity then return end
  if commodity then
    if arg ~= s.id then return end
  elseif type(arg) == "table" and arg.itemID and arg.itemID ~= s.id then return end
  searching = nil
  local st = state[s.key]
  if st then
    local ok, low, n = pcall(lowest, s)
    st.live, st.liveN, st.liveT, st.tries, st.status = ok and low or nil, ok and n or nil, GetTime(), 0, nil
    local ok2, all = false, nil
    if not commodity then ok2, all = pcall(auctionsOf, s) end
    st.auctions, st.buyR, st.itemKey, st.lookGen = ok2 and all or nil, nil, s.itemKey, NS.BrowseGen or 0
    decide(s.key, st)
  end
  refresh()
  lookNext()
end

-- a row held back to look up again: never looked up live, the auction house opened since (st.again) or HOLD_AGAIN ago -
-- the cheap one may be gone, the price may pay now, the game may answer. Not one with no worth: no look-up gives it one
local function holdAgain(st, now)
  if st.status ~= "hold" then return false end
  if not st.liveT then return st.scanT ~= nil or (st.again and st.worth ~= nil) or false end
  return st.worth ~= nil and (st.again or now - st.liveT >= HOLD_AGAIN) or false
end

-- the row whose price to look up now (nil: none)
local function pickRow(now)
  -- what to look up: the row posted next and the one after it when their price is about to be too old (the next 10 s,
  -- the one after it 30 s before LISTING_FRESH - ready when its turn comes), then rows with no price at all, then those the scan holds back (that
  -- cheap one may be gone), then the unchecked rows once (a price to see on every row); the others go by the scan
  local ahead, next2, noinfo, held, other = 0, nil, nil, nil, nil
  for _, it in ipairs(items) do
    local st = it.st
    if not st.manual and st.status ~= "searching" and st.status ~= "posting" and ((st.tries or 0) < 2 or holdAgain(st, now))
      and not (st.failT and now - st.failT < 10) then
      if st.checked then
        if st.status ~= "hold" then
          ahead = ahead + 1
          if ahead <= 2 and not next2 and not freshEnough(st, ahead == 1 and 10 or 30) then next2 = it end
        end
        if not noinfo and not st.liveT and not st.scanT then noinfo = it end
        if not held and holdAgain(st, now) then held = it end
      elseif not other and not st.liveT then other = it end
    end
  end
  -- while posting (a post in the last POST_QUIET s) only the row posted next, when its price is too old: the others
  -- would hold the throttle when Post next is pressed again (8.12.2026)
  local want = next2
  if not (NS.LastPost and now - NS.LastPost < POST_QUIET) then want = want or noinfo or held or other end
  return want
end

-- the next price looked up the moment the game's throttle is free (Send.lua - 10.12.2026: twice a second before, the
-- look-up went 0.26 s after the throttle was free on average, 1.02 s from one to the next): asked for by tick and by
-- each answer; nothing while a post is on its way, the player buys or the page is closed
lookNext = function()
  if not ahOpen or missing or searching then return end
  NS.WhenFree("sell", NS.PRIO.sell, function()
    if not ahOpen or missing or searching or not (page and page:IsShown()) then return end
    if NS.IsBuying and NS.IsBuying() then return end
    for _, it in ipairs(items) do if it.st.status == "posting" then return end end
    local now = GetTime()
    local want = pickRow(now)
    if not want then return end
    -- (one the game cannot look up yet waits 10 s: the rows after it go on)
    if startSearch(want) then refresh() else want.st.failT = now; lookNext() end
  end)
end

-- twice a second while the page is shown: timeouts, and the next price to look up
local function tick()
  if not ahOpen or missing then return end
  local now, dirty = GetTime(), false
  if searching and now - searching.t > TIMEOUT then
    local st = state[searching.key]
    searching = nil
    if st then
      st.tries = (st.tries or 0) + 1
      if st.tries >= 2 then st.status, st.note, st.liveT, st.live = "hold", "no answer from the auction house", now, nil
      else st.status = nil end
    end
    dirty = true
  end
  local posting = false
  for _, it in ipairs(items) do
    local st = it.st
    if st.status == "posting" then
      if now - st.postT > TIMEOUT then
        -- the game did not take it (the bags did not change): the next "Post next" tries again
        st.postFails, st.postLate, dirty = (st.postFails or 0) + 1, true, true
        postLog(it.key, "timeout", (now - st.postT) * 1000)
        if st.postFails >= POST_TRIES then st.status, st.note = "hold", "not posted " .. st.postFails .. " times - see the game's message"
        else st.status = "ready" end
      else posting = true end
    end
  end
  -- a purchase of buyFirst moved on (bought, gone, being bought): the row again
  local bR, bStep = nil, nil
  if NS.BuyingRow then bR, bStep = NS.BuyingRow() end
  for _, it in ipairs(items) do
    local st, r = it.st, it.st.buyR
    if r then
      local sig = #(r.list or {}) .. ":" .. (r.bought or 0) .. ":" .. (r.left or 0) .. ":" .. (bR == r and bStep or "")
      if sig ~= st.buySig then
        st.buySig, dirty = sig, true
        if st.status ~= "posting" and st.status ~= "searching" and not st.manual then decide(it.key, st) end
      end
    end
  end
  if page.waitThr and throttleReady() then dirty = true end
  if not searching and not posting and not (NS.IsBuying and NS.IsBuying()) then lookNext() end
  if dirty then refresh() end
end

-- posting (from a click: the game wants one for every auction) ------------------------------------------------------
local function post(it, price)
  local A, db, st = C_AuctionHouse, NS.DB(), it.st
  local loc = location(it.locs[1])
  if not loc then return end
  if it.commodity == nil then
    local ok, status = pcall(A.GetItemCommodityStatus, loc)
    if not ok or not status or status == 0 then msg("The game does not know this item yet - click again."); return end
    it.commodity = status == 2
  end
  price = math.max(1, math.floor(price))
  local duration = db.duration or 2
  -- Auto: the row's, 24 h when the row has none (a typed price, nothing known: 6.12.2026 - those went up for 8 h)
  if duration == 4 then duration = st.hours == 2 and 1 or st.hours == 8 and 2 or 3 end
  local qty = it.commodity and it.count or 1
  -- the deposit the game asks for (lost when the auction does not sell)
  local ok, deposit
  if it.commodity then ok, deposit = pcall(A.CalculateCommodityDeposit, it.id, duration, qty)
  else ok, deposit = pcall(A.CalculateItemDeposit, loc, duration, 1) end
  deposit = ok and tonumber(deposit) or 0
  st.status, st.postT, st.postCount, st.link = "posting", GetTime(), it.count, it.link
  st.postPrice, st.postQty, st.postHours, st.postDeposit = price, qty, HOURS[duration] or 0, deposit
  if NS.SellChance then st.postChance, st.postRatio = NS.SellChance(it.key, it.link, HOURS[duration], price, st.live) end
  -- what the price was set against, for the log (the private PLAN.md fas 0): the cheapest on the AH, the usual cheapest, the price
  -- list's value, how and how sure; then the deposit of each duration (2 h / 8 h / 24 h: what a longer post costs)
  -- (in a pcall: nothing here may stop the post)
  local okc, ctx = pcall(function()
    local v, how, conf
    if NS.Value then v, how, conf = NS.Value(it.key, it.id, it.name, it.quality, it.tex) end
    local deps = {}
    for d = 1, 3 do
      local okd, dep
      if it.commodity then okd, dep = pcall(A.CalculateCommodityDeposit, it.id, d, qty)
      else okd, dep = pcall(A.CalculateItemDeposit, loc, d, 1) end
      deps[d] = okd and tonumber(dep) and tostring(math.floor(dep)) or ""
    end
    local function n(x) return x and tostring(math.floor(x + 0.5)) or "" end
    return table.concat({ n(st.live), n(st.fair), n(v), how or "", conf or "", table.concat(deps, "/"),
      st.odds and string.format("%.2f", st.odds) or "", st.arm or "" }, "|")
  end)
  st.postCtx = okc and ctx or nil
  -- (8.12.2026: the look-ups of the rows and the query of our own auctions wait for the posting to stop - NS.LastPost)
  NS.LastPost = GetTime()
  if NS.AHTag then NS.AHTag("post") end
  if it.commodity then
    if A.PostCommodity(loc, duration, qty, price) and A.ConfirmPostCommodity then A.ConfirmPostCommodity(loc, duration, qty, price) end
  else
    if A.PostItem(loc, duration, 1, nil, price) and A.ConfirmPostItem then A.ConfirmPostItem(loc, duration, 1, nil, price) end
  end
  refresh()
end

-- the row "Post next" acts on: the first checked row with a price (one being looked up before it: that one, waited for)
local function nextRow()
  for _, it in ipairs(items) do
    local st = it.st
    if st.checked and (st.status == "searching" or ((st.status == "ready" or st.status == "buy") and st.price)) then return it end
  end
end

-- "Post next": the first checked row with a price
local function postNext()
  if not ahOpen or missing then return end
  local it = nextRow()
  if not it or (it.st.status ~= "ready" and it.st.status ~= "buy") then return end -- its price is being looked up again: wait for it
  local st = it.st
  -- never at a price older than LISTING_FRESH: look it up, the next click posts
  if not freshEnough(st) then
    if not searching and throttleReady() and startSearch(it) then postLog(it.key, "look-up"); refresh() end
    return
  end
  if st.status == "buy" then
    -- a cheaper deal first (buyFirst): one purchase a click, as the Buy button - the next click the next, then ours
    if NS.IsBuying and NS.IsBuying() then return end -- the last purchase still waits for its answer
    local r = st.buyR
    if not r.noted and NS.NoteDeal then r.noted = true; NS.NoteDeal(it.key, r.sell, r.qty, r.cost, r.next or false, r.others) end
    NS.BuyClick(r)
    refresh()
    return
  end
  if not throttleReady() then postLog(it.key, "busy"); return end -- sent now it would be dropped
  post(it, st.price)
end

-- the game said no to the post just sent (its throttle dropped it, or an error): ready again at once
local function postRefused(outcome, err)
  if outcome == "error" and not (type(err) == "string" and (err:lower():find("auction") or err == ERR_NOT_ENOUGH_MONEY)) then
    return -- (another error of the game's: not the post's)
  end
  for _, it in ipairs(items) do
    local st = it.st
    if st.status == "posting" and GetTime() - st.postT < 2 then
      st.postFails, st.postLate = (st.postFails or 0) + 1, true
      postLog(it.key, outcome, (GetTime() - st.postT) * 1000, err)
      if st.postFails >= POST_TRIES then st.status, st.note = "hold", "not posted " .. st.postFails .. " times - see the game's message"
      else st.status = "ready" end
      refresh()
      return
    end
  end
end

-- a key binding (Bindings.xml) or the macro /run AHDeals_PostNext(): the same as a click on "Post next"
BINDING_HEADER_AHDEALS = "AHDeals"
BINDING_NAME_AHDEALS_POSTNEXT = "Post next (Sell page)"
function AHDeals_PostNext()
  if page and page:IsShown() and page.post:IsEnabled() then postNext() end
end

-- one key for both (10.12.2026, Erik: "ett kommando som köper om man är på köpsidan och säljer om man är på
-- säljsidan"): on the Deals page the Sweep / Buy button (AHDealsGo - buys the next deal, or sweeps), on the Sell page
-- Post next. A key binding or the macro /run AHDeals_Action() - a key press, as the game wants for a purchase or a post
BINDING_NAME_AHDEALS_ACTION = "Buy / Post next (the page shown)"
function AHDeals_Action()
  local go = _G.AHDealsGo
  if go and go:IsVisible() then
    if go:IsEnabled() then go:Click() end
    return
  end
  AHDeals_PostNext()
end

-- the price in the boxes becomes the price of the selected row (emptied boxes: back to the looked up price)
local function applyBoxes()
  local st = selected and state[selected]
  if not st then return end
  local v = readBoxes()
  if v then
    if v == boxed then return end -- nothing typed
    st.manual = v
  elseif st.manual then st.manual, st.liveT, st.live, st.tries = nil, nil, nil, 0
  else setBoxes(st.price); return end
  decide(selected, st)
  setBoxes(st.manual or st.price)
  refresh()
end

-- "Post selected": the selected row alone, for the price in the boxes - checked or not, held back or not
local function postSelected()
  if not ahOpen or missing or not selected then return end
  local st = state[selected]
  if not st or st.status == "posting" then return end
  syncBoxes()
  local v = readBoxes()
  if not v then msg("Type a price first."); return end
  for _, it in ipairs(items) do
    if it.key == selected then
      if v ~= boxed then st.manual = v; decide(selected, st); setBoxes(v) end
      post(it, v)
      return
    end
  end
end

-- page ----------------------------------------------------------------------------------------------------------------
-- what NS.SellOdds is asked of a row: its price, the others out, the cheapest of them, the duration
local function sellAsk(st)
  local db = NS.DB()
  return { copies = st.liveN, price = st.price, worth = st.worth, cheapest = st.live,
    hours = st.hours or HOURS[db.duration or 2] or 24, x = NS.ValueX and NS.ValueX(st.key, st.id), key = st.key }
end

-- the flip so far (NS.FlipSoFar - 8.12.2026): red when selling at the price leaves less than 2 deposits over what it cost
-- us (bought + the deposits of ours that ran out) - two more failures and it is a loss
local function flipNote(st)
  local f = NS.FlipSoFar and st.price and NS.FlipSoFar(st.key, st.price, st.vendor)
  if not (f and f.net and f.dep > 0) or f.net >= 2 * f.dep then return "" end
  return f.net < 0 and (" |cffff4040loss " .. money(-f.net) .. "|r") or " |cffff4040near a loss|r"
end

-- a price in few characters: 7g18, 1g02, 44s, 85c
local function short(c)
  c = math.floor((c or 0) + 0.5)
  if c >= 10000 then return string.format("%dg%02d", math.floor(c / 10000), math.floor(c / 100) % 100) end
  if c >= 100 then return math.floor(c / 100) .. "s" end
  return c .. "c"
end
local YES, NO = "|TInterface\\RaidFrame\\ReadyCheck-Ready:11|t", "|TInterface\\RaidFrame\\ReadyCheck-NotReady:11|t"
-- one outcome: a green check and the price it sold for, a red cross and the price it came back at
local function mark(price, sold)
  return (sold and YES .. "|cff40ff40" or NO .. "|cffff5050") .. short(price) .. "|r"
end
-- the market's last outcomes of the key (Prices.lua recent: the last 48 h, oldest first): { { price, sold } }, newest last
local function marketRecent(key)
  local P = type(AHDealsPrices) == "table" and type(AHDealsPrices.recent) == "table" and AHDealsPrices.recent
  local r = P and key and P[key]
  if not r then return nil end
  local f = {}
  for x in (tostring(r) .. "|"):gmatch("([^|]*)|") do f[#f + 1] = x end
  local sold, exp = {}, {}
  for x in (f[4] or ""):gmatch("%d+") do sold[#sold + 1] = tonumber(x) end
  for x in (f[5] or ""):gmatch("%d+") do exp[#exp + 1] = tonumber(x) end
  return sold, exp, tonumber(f[1]) or 0, tonumber(f[2]) or 0
end
-- the median of a list of prices (nil when empty)
local function median(t)
  if not t or #t == 0 then return nil end
  local c = {}
  for i, v in ipairs(t) do c[i] = v end
  table.sort(c)
  local m = math.floor((#c + 1) / 2)
  return #c % 2 == 1 and c[m] or (c[m] + c[m + 1]) / 2
end
-- a count and a price after the check/cross: "(check)13 2g00"
local function tally(n, price, sold)
  return (sold and YES .. "|cff40ff40" or NO .. "|cffff5050") .. n .. (price and (" " .. short(price)) or "") .. "|r"
end
-- the key's market summary over the price list's window (Prices.lua keys): median sold, sold, lowest unsold, unsold, days
local function marketLong(key)
  local P = type(AHDealsPrices) == "table" and type(AHDealsPrices.keys) == "table" and AHDealsPrices
  local a = P and key and P.keys[key]
  if not a then return nil end
  local f = {}
  for x in (tostring(a) .. "|"):gmatch("([^|]*)|") do f[#f + 1] = x end
  local days = P.since and math.max(1, math.floor((time() - P.since) / 86400 + 0.5)) or 30
  return tonumber(f[1]), math.floor((tonumber(f[4]) or 0) + 0.5), tonumber(f[6]), math.floor((tonumber(f[8]) or 0) + 0.5), days
end
-- the row's history (15.12.2026, the owner: "my last posts right in the row, a check or a cross"): ours, the newest
-- last; without any of ours the market (19.12.2026, the owner: "clearer, and never 'no history' when there is data"):
-- the last 48 h as counts with the median price of each ("48h (check)3 2g00 (cross)7 2g20"), else the price list's
-- whole window with the median sold and the lowest unsold ("17d (check)13 2g00 (cross)16 1g99")
local function recentText(st, n)
  local own = NS.OwnPosts and NS.OwnPosts(st.key)
  if own and #own > 0 then
    local t = {}
    for i = math.max(1, #own - (n or 4) + 1), #own do t[#t + 1] = mark(own[i][1], own[i][3] == "S") end
    return table.concat(t, " ")
  end
  local sold, exp, ns, ne = marketRecent(st.key)
  if sold and (ns > 0 or ne > 0) then
    local t = { "|cff808080others 48h|r" }
    if ns > 0 then t[#t + 1] = tally(ns, median(sold), true) end
    if ne > 0 then t[#t + 1] = tally(ne, median(exp), false) end
    return table.concat(t, " ")
  end
  local med, n2, low, ne2, days = marketLong(st.key)
  if med or (ne2 and ne2 > 0) then
    local t = { "|cff808080others " .. days .. "d|r" }
    if med and n2 > 0 then t[#t + 1] = tally(n2, med, true) end
    if ne2 > 0 then t[#t + 1] = tally(ne2, low, false) end
    return table.concat(t, " ")
  end
  return "|cff808080no history|r"
end

local function info(st)
  if st.status == "posting" then return "posting..." end
  if st.status == "searching" then return "|cffa0a0a0looking up the price...|r" end
  if st.status == "hold" then return "|cffff4040" .. (st.note or "held back") .. "|r" end
  if st.status == "buy" then
    local r, bR, bStep = st.buyR, nil, nil
    if NS.BuyingRow then bR, bStep = NS.BuyingRow() end
    if bR == r and (bStep == "buying" or bStep == "search") then return "|cffffd000buying the cheaper one...|r" end
    local a = r and r.list and r.list[1]
    return string.format("|cffffd000buy %d cheaper first (a deal at %s)|r - then %s", st.buyN or 1, a and money(a.price) or "?",
      st.buyNote and "|cffff4040held back|r" or ("posts at " .. money(st.price or 0)))
  end
  if st.status == "ready" then
    return (st.postFails and "|cffffa040not posted - Post next tries again|r  " or "") .. recentText(st) .. flipNote(st)
  end
  if st.prov then return "|cff808080" .. st.src .. (st.checked and ahOpen and " - looking it up soon" or "") .. "|r" end
  if st.checked then return ahOpen and "|cffa0a0a0waiting...|r" or "" end
  return ""
end

-- the row's tooltip (15.12.2026, the owner: "how healthy is the item - how likely it sells in 24 h, at what price, what
-- the API says, what ours say, why this price"): the post and why, then the market's sales (Prices.lua) and ours
local function quart(t)
  if #t == 0 then return nil end
  local s = {}
  for i, v in ipairs(t) do s[i] = v end
  table.sort(s)
  local q = function(f) return s[math.max(1, math.ceil(f * #s))] end
  return q(0.25), q(0.5), q(0.75)
end
local function rowTooltip(self)
  local it = self.it
  if not it then return end
  local st = it.st
  local function line(l, r, rr, rg, rb) GameTooltip:AddDoubleLine(l, r, 1, 1, 1, rr or 1, rg or 1, rb or 1) end
  local function head(t) GameTooltip:AddLine(" "); GameTooltip:AddLine(t, 1, 0.82, 0) end
  GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
  GameTooltip:SetHyperlink(it.link)
  local o = sellAsk(st)
  -- the post
  head("This post")
  if st.price then
    local odds = st.odds or (st.info and NS.SellOdds and NS.SellOdds(st.info, o))
    local day = odds and NS.DayOdds(odds, o.hours)
    local r, g, b = 1, 1, 1
    if day then r, g, b = NS.OddsColor(day) end
    line("Post at " .. money(st.price), day and string.format("%d%% sells within a day", math.floor(day * 100 + 0.5)) or "", r, g, b)
  end
  if st.why then GameTooltip:AddLine("Why: " .. st.why, 0.8, 0.8, 0.8, true) end
  if st.note then GameTooltip:AddLine(st.note, 1, 0.3, 0.3, true) end
  if st.worth then
    local parts = {}
    local ok, sh = pcall(NS.ValueSources or function() end, st.key, st.id)
    if ok and type(sh) == "table" then
      local NAME = { api = "market", own = "your sales", base = "shared list" }
      for src, v in pairs(sh) do
        if v.share >= 0.02 then parts[#parts + 1] = { v.share, string.format("%d%% %s", math.floor(v.share * 100 + 0.5), NAME[src] or src) } end
      end
      table.sort(parts, function(x, y) return x[1] > y[1] end)
      for i, x in ipairs(parts) do parts[i] = x[2] end
    end
    line("Base price", money(st.worth) .. (#parts > 0 and ("  |cffa0a0a0(" .. table.concat(parts, " + ") .. ")|r") or ""))
  end
  -- the market (Blizzard's snapshots, not ours)
  head("Market")
  local sold, exp, ns, ne = marketRecent(st.key)
  if sold and (#sold > 0 or #exp > 0) then
    line("Last 48 h", string.format("%d sold, %d unsold", ns, ne))
    if sold[#sold] then line("Last sold", money(sold[#sold]), 0.3, 1, 0.3) end
    if exp[#exp] then line("Last unsold", money(exp[#exp]), 1, 0.4, 0.4) end
  end
  local P = type(AHDealsPrices) == "table" and type(AHDealsPrices.keys) == "table" and AHDealsPrices
  local a = P and P.keys[st.key]
  if a then
    local f = {}
    for x in (tostring(a) .. "|"):gmatch("([^|]*)|") do f[#f + 1] = x end
    local med, n, p25, p75 = tonumber(f[1]), tonumber(f[4]), tonumber(f[15]), tonumber(f[16])
    local days = P.since and math.max(1, math.floor((time() - P.since) / 86400 + 0.5)) or 30
    if med then
      line(string.format("Sold, %d d (%d)", days, n or 0), (p25 and p75 and (money(p25) .. " - " .. money(p75) .. "  ") or "")
        .. "|cffa0a0a0median " .. money(med) .. "|r")
    end
    if (tonumber(f[8]) or 0) > 0 then line(string.format("Unsold, %d d", days), f[8] .. ", lowest " .. money(tonumber(f[6]) or 0)) end
  elseif not sold then GameTooltip:AddLine("no sales seen", 0.6, 0.6, 0.6) end
  if st.liveT then line("Listed now", st.live and (money(st.live) .. (st.liveN and ("  (" .. st.liveN .. " out)") or "")) or "none") end
  -- ours
  local own = NS.OwnPosts and NS.OwnPosts(st.key)
  if own and #own > 0 then
    head("Your posts")
    local t, s, e, ps = {}, 0, 0, {}
    for i = math.max(1, #own - 7), #own do t[#t + 1] = mark(own[i][1], own[i][3] == "S") end
    for _, x in ipairs(own) do
      if x[3] == "S" then s = s + 1; ps[#ps + 1] = x[1] else e = e + 1 end
    end
    GameTooltip:AddLine(table.concat(t, " ") .. "  |cffa0a0a0(newest last)|r", 1, 1, 1)
    local run = NS.OwnRun and NS.OwnRun(st.key) or 0
    line("Sold / unsold", string.format("%d / %d%s", s, e, run > 0 and string.format(", %d unsold in a row", run) or ""),
      1, run > 0 and 0.5 or 1, run > 0 and 0.3 or 1)
    local q25, q50, q75 = quart(ps)
    if q25 then line("Sold for", money(q25) .. " - " .. money(q75) .. "  |cffa0a0a0median " .. money(q50) .. "|r") end
  end
  local f = NS.FlipSoFar and NS.FlipSoFar(it.key, st.price, st.vendor)
  if f or (st.vendor and st.vendor > 0) then GameTooltip:AddLine(" ") end
  if f then
    line("Bought for", money(f.paid) .. (f.fails > 0 and string.format("  (+%s deposits)", money(f.lost)) or ""))
    if f.net then
      local bad = f.net < 2 * f.dep
      line("Profit at this price", (f.net < 0 and "-" or "+") .. money(math.abs(f.net)), bad and 1 or 0.3, bad and 0.3 or 1, 0.3)
    end
  end
  if st.vendor and st.vendor > 0 then line("Vendor", money(st.vendor)) end
  if st.status == "buy" then
    GameTooltip:AddLine(string.format("Post next buys %d cheaper deal%s first (up to %s each).", st.buyN or 1,
      (st.buyN or 1) == 1 and "" or "s", money(st.buyR and st.buyR.hi or 0)), 1, 0.82, 0, true)
    if st.buyNote then GameTooltip:AddLine("Then: " .. st.buyNote, 1, 0.3, 0.3, true) end
  end
  GameTooltip:AddLine("Click: its auctions, and its price in the boxes below.", 0.5, 0.5, 0.5)
  GameTooltip:Show()
end

local selectedLink
local function select(it)
  applyBoxes() -- a price typed for the row selected before
  selected, selectedLink = it and it.key, it and it.link
  local st = selected and state[selected]
  setBoxes(st and (st.manual or st.price) or nil)
  refresh()
end

-- the auctions of a row in the auction house's own list (NS.ShowItem, as a click on the Deals page)
local function showInAH(it)
  if not (ahOpen and NS.ShowItem and C_AuctionHouse) then return end
  local loc = location(it.locs[1])
  local ok, itemKey = pcall(C_AuctionHouse.GetItemKeyFromItem, loc)
  if ok and itemKey then NS.ShowItem(itemKey, it.st.live or it.st.price) end
end

refresh = function()
  if not (page and page:IsShown()) then return end
  syncBoxes()
  local n = #items
  offset = math.max(0, math.min(offset, n - ROWS))
  local checked, ready, posting = 0, 0, false
  for _, it in ipairs(items) do
    local st = it.st
    if st.checked then
      checked = checked + 1
      if st.status == "ready" or st.status == "buy" then ready = ready + 1 end
    end
    if st.status == "posting" then posting = true end
  end
  local nxt = nextRow()
  for i = 1, ROWS do
    local row, it = page.rows[i], items[offset + i]
    row.it = it
    if it then
      local st, c = it.st, row.cell
      row.check:SetChecked(st.checked)
      row.icon:SetTexture(it.tex)
      c[1]:SetText(it.level or "")
      c[2]:SetText((it.order or 99) <= 2 and ("|cffffd000" .. (it.typeName or "") .. "|r") or (it.typeName or "")) -- Amulet, Ring
      c[3]:SetText(it.short or it.link)
      c[PRICE_COL]:SetText(st.price and money(st.price) or "-")
      -- the chance it sells within a day at its price, red - yellow - green (NS.SellOdds, NS.DayOdds)
      local odds = st.odds or (st.info and NS.SellOdds and NS.SellOdds(st.info, sellAsk(st)))
      local day = odds and st.status ~= "hold" and NS.DayOdds(odds, sellAsk(st).hours)
      if day then
        local r, g, b = NS.OddsColor(day)
        -- (a dark badge, the percent in its color: a green fill read as one with the green "next" row - 15.12.2026)
        row.badge:Show(); c[ODDS_COL]:SetText(math.floor(day * 100 + 0.5) .. "%"); c[ODDS_COL]:SetTextColor(r, g, b)
      else row.badge:Hide(); c[ODDS_COL]:SetText("") end
      c[HIST_COL]:SetText(info(st))
      row.sel:SetShown(selected == it.key)
      row.nxt:SetShown(nxt == it and ahOpen and not posting)
      row:Show()
    else row:Hide() end
  end
  local thr = throttleReady()
  page.waitThr = not thr -- (tick: refreshed when it is free again)
  page.post:SetEnabled(ahOpen and not missing and ready > 0 and not posting and thr and not (NS.IsBuying and NS.IsBuying()))
  page.postSel:SetEnabled(ahOpen and not missing and selected ~= nil and not posting)
  if missing then page.status:SetText("|cffff4040This client lacks: " .. missing .. "|r")
  elseif not ahOpen then page.status:SetText("Open the auction house first.")
  elseif nxt then
    local b = nxt.st.status == "buy" and nxt.st.buyR and nxt.st.buyR.list and nxt.st.buyR.list[1]
    if b then page.status:SetText(string.format("%d ready - next: buy a cheaper %s for %s", ready, nxt.link, money(b.price)))
    else page.status:SetText(string.format("%d ready - next: %s %s", ready, nxt.link, nxt.st.price and money(nxt.st.price) or "")) end
  else page.status:SetText(string.format("%d checked, %d ready to post", checked, ready)) end
  page.selName:SetText(selected and selectedLink or "|cff808080click a row to change its price|r")
  if n == 0 then page.footer:SetText("Nothing in the bags can be auctioned.")
  else page.footer:SetText(string.format("%d-%d of %d   (mouse wheel scrolls; one click on Post next = one auction)", offset + 1, math.min(offset + ROWS, n), n)) end
end

local function build(win)
  local db = NS.DB()
  page = CreateFrame("Frame", nil, win)
  page:SetAllPoints(win.body or win) -- (above the status bar, Stats.lua)
  page:Hide()

  local A, lacks = C_AuctionHouse, {}
  for _, f in ipairs(REQUIRED) do if not (A and A[f]) then lacks[#lacks + 1] = f end end
  if not (ItemLocation and ItemLocation.CreateFromBagAndSlot) then lacks[#lacks + 1] = "ItemLocation" end
  if #lacks > 0 then missing = table.concat(lacks, ", ") end

  local function button(text, width, onClick)
    local b = CreateFrame("Button", nil, page, "UIPanelButtonTemplate")
    b:SetSize(width, 22); b:SetText(text); b:SetScript("OnClick", onClick)
    return b
  end
  local function checkAll(on)
    for _, it in ipairs(items) do setChecked(it, on) end
    refresh()
  end
  local all = button("All", 44, function() checkAll(true) end)
  all:SetPoint("TOPLEFT", 8, -30)
  local none = button("None", 50, function() checkAll(false) end)
  none:SetPoint("LEFT", all, "RIGHT", 4, 0)
  page.status = page:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  page.status:SetPoint("LEFT", none, "RIGHT", 8, 0)
  page.status:SetWidth(WIDTH - 120); page.status:SetJustifyH("LEFT"); page.status:SetWordWrap(false)

  local function editBox(width, onEnter, onEscape)
    local eb = CreateFrame("EditBox", nil, page, "InputBoxTemplate")
    eb:SetSize(width, 20); eb:SetAutoFocus(false)
    eb:SetScript("OnEnterPressed", function(self) onEnter(self); self:ClearFocus() end)
    eb:SetScript("OnEscapePressed", function(self) onEscape(self); self:ClearFocus() end)
    return eb
  end
  local function label(text, eb)
    local l = page:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    l:SetPoint("RIGHT", eb, "LEFT", -8, 0); l:SetText(text)
    return l
  end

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
  head:SetSize(WIDTH - 8, 18); head:SetPoint("TOPLEFT", 4, -58)
  for i, f in ipairs(cells(head, "GameFontNormalSmall")) do f:SetText(COLS[i][1]) end

  page.rows = {}
  for i = 1, ROWS do
    local row = CreateFrame("Button", nil, page)
    row:SetSize(WIDTH - 8, ROW_H); row:SetPoint("TOPLEFT", 4, -78 - (i - 1) * ROW_H)
    local hl = row:CreateTexture(nil, "HIGHLIGHT"); hl:SetColorTexture(1, 1, 1, 0.12); hl:SetAllPoints()
    row.sel = row:CreateTexture(nil, "BACKGROUND"); row.sel:SetColorTexture(1, 0.82, 0, 0.18); row.sel:SetAllPoints(); row.sel:Hide()
    -- the row "Post next" posts
    row.nxt = row:CreateTexture(nil, "BACKGROUND", nil, 1); row.nxt:SetColorTexture(0.2, 1, 0.2, 0.16); row.nxt:SetAllPoints(); row.nxt:Hide()
    row.check = CreateFrame("CheckButton", nil, row, "UICheckButtonTemplate")
    row.check:SetSize(22, 22); row.check:SetPoint("LEFT", 0, 0)
    row.check:SetScript("OnClick", function(self)
      local it = row.it
      if it then setChecked(it, self:GetChecked()); refresh() end
    end)
    row.icon = row:CreateTexture(nil, "ARTWORK"); row.icon:SetSize(16, 16); row.icon:SetPoint("LEFT", 24, 0)
    row.cell = cells(row, "GameFontHighlightSmall")
    -- the chance it sells within a day as a badge: red - yellow - green behind the percent (15.12.2026)
    row.badge = row:CreateTexture(nil, "ARTWORK"); row.badge:SetSize(COLS[ODDS_COL][4], 14); row.badge:SetPoint("LEFT", COLS[ODDS_COL][3], 0)
    row.badge:SetColorTexture(0, 0, 0, 0.7)
    row:SetScript("OnEnter", rowTooltip)
    row:SetScript("OnLeave", function() GameTooltip:Hide() end)
    row:SetScript("OnClick", function(self)
      local it = self.it
      if not it then return end
      local insert = ChatEdit_InsertLink or (ChatFrameUtil and ChatFrameUtil.InsertLink)
      if IsShiftKeyDown() and insert then insert(it.link); return end
      select(it)
      showInAH(it)
    end)
    page.rows[i] = row
  end

  local function restoreBoxes()
    local st = selected and state[selected]
    setBoxes(st and (st.manual or st.price) or nil)
  end
  local function coinBox(width, letters, unit)
    local eb = editBox(width, applyBoxes, restoreBoxes)
    eb:SetNumeric(true); eb:SetMaxLetters(letters)
    eb:SetScript("OnEditFocusLost", applyBoxes)
    local u = page:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    u:SetPoint("LEFT", eb, "RIGHT", 2, 0); u:SetText(unit)
    return eb
  end
  page.gold = coinBox(44, 6, "|cffffd700g|r")
  page.gold:SetPoint("BOTTOMLEFT", 52, 31)
  label("Price", page.gold)
  page.silver = coinBox(24, 2, "|cffc7c7cfs|r")
  page.silver:SetPoint("LEFT", page.gold, "RIGHT", 18, 0)
  page.copper = coinBox(24, 2, "|cffeda55fc|r")
  page.copper:SetPoint("LEFT", page.silver, "RIGHT", 18, 0)
  page.gold:SetScript("OnTabPressed", function() page.silver:SetFocus() end)
  page.silver:SetScript("OnTabPressed", function() page.copper:SetFocus() end)
  page.copper:SetScript("OnTabPressed", function() page.gold:SetFocus() end)
  page.postSel = button("Post selected", 110, postSelected)
  page.postSel:SetPoint("LEFT", page.copper, "RIGHT", 20, 0)
  page.selName = page:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  page.selName:SetPoint("LEFT", page.postSel, "RIGHT", 8, 0); page.selName:SetWidth(150); page.selName:SetJustifyH("LEFT"); page.selName:SetWordWrap(false)

  page.post = button("Post next", 120, postNext)
  page.post:SetHeight(26); page.post:SetPoint("BOTTOMRIGHT", -10, 28)
  -- at the press, not the release (8.12.2026, the owner: "worth a try" - 330 posts in a row: 813 ms apart, 702 of them
  -- the throttle, ~110 ms from it free to the next click; a press comes a little before its release). The key binding
  -- (Bindings.xml) runs at the press already.
  page.post:RegisterForClicks("LeftButtonDown")
  page.postSel:RegisterForClicks("LeftButtonDown")
  page.post:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_TOP")
    GameTooltip:AddLine("Posts the green row - one auction a click.", 1, 1, 1, true)
    GameTooltip:AddLine("Faster: a key (Key Bindings > AddOns > AHDeals) or a macro with /run AHDeals_PostNext() - or /run AHDeals_Action(): buys on Deals, posts here", 0.7, 0.7, 0.7, true)
    GameTooltip:Show()
  end)
  page.post:SetScript("OnLeave", function() GameTooltip:Hide() end)

  page.footer = page:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  page.footer:SetPoint("BOTTOMLEFT", 10, 8)
  -- the price trial (NS.TrialPick: a first post at 1.1 / 1.2 / 1.35 x its worth, learning which pays) - off by default
  -- (6.12.2026, the owner: "a setting, off by default - I can test it, others need not"): db.priceTrial; a click prices
  -- the rows again (not those posting or priced by hand)
  local trial = CreateFrame("CheckButton", nil, page, "UICheckButtonTemplate")
  trial:SetSize(22, 22); trial:SetPoint("BOTTOMRIGHT", -100, 3)
  local trialText = page:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  trialText:SetPoint("LEFT", trial, "RIGHT", 2, 0); trialText:SetText("Price test")
  local d0 = NS.DB and NS.DB()
  trial:SetChecked(d0 and d0.priceTrial and true or false)
  trial:SetScript("OnClick", function(self)
    local d = NS.DB and NS.DB()
    if not d then return end
    d.priceTrial = self:GetChecked() and true or nil
    for key, st in pairs(state) do
      if st.status ~= "posting" and not st.manual then decide(key, st) end
    end
    refresh()
  end)
  trial:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_TOP")
    GameTooltip:AddLine("Price test", 1, 0.82, 0)
    GameTooltip:AddLine("A first post now and then at 1.1, 1.2 or 1.35 x its worth (under the cheapest other), learning "
      .. "from each mail which pays the most. /ahdeals selltest shows how it goes. Off: every post at the plain price.", 1, 1, 1, true)
    GameTooltip:Show()
  end)
  trial:SetScript("OnLeave", function() GameTooltip:Hide() end)
  page.trial = trial
  page.footer:SetPoint("RIGHT", trial, "LEFT", -8, 0)

  local acc = 0
  page:SetScript("OnUpdate", function(_, el)
    acc = acc + el
    if acc >= 0.5 then acc = 0; tick() end
  end)
  page:SetScript("OnShow", function() rebuild(); refresh() end)
end

function S.Show(win, show)
  if not page then
    if not show then return end
    build(win)
  end
  if show then page:Show() else page:Hide() end
end
function S.Wheel(d) offset = offset - d * 3; refresh() end

-- events --------------------------------------------------------------------------------------------------------------
local ev = CreateFrame("Frame")
for _, e in ipairs({ "AUCTION_HOUSE_SHOW", "AUCTION_HOUSE_CLOSED", "BAG_UPDATE_DELAYED", "COMMODITY_SEARCH_RESULTS_UPDATED",
  "ITEM_SEARCH_RESULTS_UPDATED", "AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED", "AUCTION_HOUSE_THROTTLED_SYSTEM_READY",
  "UI_ERROR_MESSAGE" }) do
  pcall(ev.RegisterEvent, ev, e) -- an event this client does not know must not stop the rest
end
ev:SetScript("OnEvent", function(_, e, arg, msg2)
  if e == "AUCTION_HOUSE_SHOW" then
    ahOpen = true
    for _, st in pairs(state) do
      if st.status == "hold" then
        if st.manual then st.status, st.note, st.postFails = "ready", nil, nil else st.again = true end
      end
    end
    if page and page:IsShown() then rebuild(); refresh() end
  elseif e == "AUCTION_HOUSE_CLOSED" then
    ahOpen, searching = false, nil
    for _, st in pairs(state) do
      if st.status == "searching" or st.status == "posting" then st.status = nil end
    end
  elseif e == "BAG_UPDATE_DELAYED" then
    if page and page:IsShown() then rebuild(); refresh() end
  elseif e == "COMMODITY_SEARCH_RESULTS_UPDATED" then searchAnswer(true, arg)
  elseif e == "ITEM_SEARCH_RESULTS_UPDATED" then searchAnswer(false, arg)
  elseif e == "AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED" then postRefused("dropped")
  elseif e == "UI_ERROR_MESSAGE" then postRefused("error", type(msg2) == "string" and msg2 or arg)
  elseif e == "AUCTION_HOUSE_THROTTLED_SYSTEM_READY" then if page and page:IsShown() then refresh() end
  end
end)
-- the game's throttle went free or busy (Record.lua, seen every frame): Post next at once (before: the next tick, 0.5 s)
NS.SellThrottle = function() if page and page:IsShown() then refresh() end end

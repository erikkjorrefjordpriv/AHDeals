local ADDON, NS = ...

-- Every item search the game answers - ours (Search, Sweep, Sell, Buy) and the default auction house window's - into
-- AHDealsDB.searches[realm], one line per answer (3.12.2026). Unlike the replicate scan it tells each auction's id, bid
-- and owners. tools/ahdata.py reads the lines into the table searches.
--
-- line:  t|I or C|itemID|rows in the answer|row;row;...  (the answer as the game has it, its later pages written over
--        its line for OPEN s - 8.12.2026: kept 1 s after its last update before, and 39 % of the sweep's look-ups
--        were lost: the next suffix search or purchase had let the game drop them by then)
-- I row: auctionID,variant key,buyout,bid,minBid,quantity,time left band (0 short .. 3 very long),flags,owners
-- C row: auctionID,itemID:,unit price,,,quantity,seconds left,flags,owners
-- flags: m = ours, a = our account's; owners "a/b", "+n" at the end when the game named fewer than there are

local MAX_ROWS = 200      -- rows kept of one answer (the cheapest first)
local KEEP = 6000         -- lines kept per realm (archive.py copies the saved variables out before they go)
local SAME_FOR = 600      -- the same answer again within 10 minutes: not kept again
local OPEN = 2            -- seconds an answer's line takes its later pages (more rows; fewer: a new line)

local A = C_AuctionHouse
local last, open = {}, {}

local function realmKey()
  if NS.RealmKey then return NS.RealmKey() end
  local r = (GetNormalizedRealmName and GetNormalizedRealmName()) or (GetRealmName and GetRealmName()) or ""
  return (r ~= "" and r or "?") .. "-" .. ((UnitFactionGroup and UnitFactionGroup("player")) or "?")
end

local function num(v) return type(v) == "number" and math.floor(v) or "" end

local function owners(a)
  local o = type(a.owners) == "table" and a.owners or {}
  local s = table.concat(o, "/"):gsub("[,;|]", "")
  local total = tonumber(a.totalNumberOfOwners)
  if total and total > #o then s = s .. "+" .. (total - #o) end
  return s
end

local function flags(a)
  return (a.containsOwnerItem and "m" or "") .. (a.containsAccountItem and "a" or "")
end

local function itemRows(itemKey)
  local n, rows = A.GetNumItemSearchResults(itemKey) or 0, {}
  for i = 1, math.min(n, MAX_ROWS) do
    local a = A.GetItemSearchResultInfo(itemKey, i)
    if a and a.auctionID then
      local key = (a.itemLink and NS.VariantKey and NS.VariantKey(a.itemLink)) or ""
      rows[#rows + 1] = table.concat({ a.auctionID, key, num(a.buyoutAmount), num(a.bidAmount), num(a.minBid),
        num(a.quantity), num(a.timeLeft), flags(a), owners(a) }, ",")
    end
  end
  return n, rows
end

local function commodityRows(id)
  local n, rows = A.GetNumCommoditySearchResults(id) or 0, {}
  for i = 1, math.min(n, MAX_ROWS) do
    local a = A.GetCommoditySearchResultInfo(id, i)
    if a and a.auctionID then
      rows[#rows + 1] = table.concat({ a.auctionID, id .. ":", num(a.unitPrice), "", "", num(a.quantity),
        num(a.timeLeftSeconds), flags(a), owners(a) }, ",")
    end
  end
  return n, rows
end

local function record(kind, arg, tag)
  local db = NS.DB and NS.DB() or AHDealsDB
  if type(db) ~= "table" then return end
  local id = kind == "C" and arg or arg.itemID
  local ok, n, rows = pcall(kind == "C" and commodityRows or itemRows, arg)
  if not ok or not id or type(rows) ~= "table" or #rows == 0 then return end
  local body, now = table.concat(rows, ";"), time()
  local l, o = last[tag], open[tag]
  -- a later page of the answer just kept: its line again
  if o and GetTime() - o.t < OPEN and #rows >= o.n and o.list[o.i] == o.line then
    if body == l.body then return end
    o.line, o.n = table.concat({ o.now, kind, id, n, body }, "|"), #rows
    o.list[o.i], l.body = o.line, body
    return
  end
  if l and l.body == body and now - l.t < SAME_FOR then return end
  last[tag] = { body = body, t = now }
  db.searches = type(db.searches) == "table" and db.searches or {}
  local rk = realmKey()
  local list = type(db.searches[rk]) == "table" and db.searches[rk] or {}
  db.searches[rk] = list
  local line = table.concat({ now, kind, id, n, body }, "|")
  list[#list + 1] = line
  if #list > KEEP + 500 then
    local keep = {}
    for i = #list - KEEP + 1, #list do keep[#keep + 1] = list[i] end
    db.searches[rk], list = keep, keep
  end
  open[tag] = { list = list, i = #list, line = line, n = #rows, now = now, t = GetTime() }
end

-- the answer comes in pages (UPDATED, then ADDED): kept at once, each page over the line of the first (record)
local function soon(kind, arg)
  if not arg or (kind == "I" and type(arg) ~= "table") then return end
  local tag = kind .. (kind == "C" and arg or (arg.itemID or "?") .. ":" .. tostring(arg.itemSuffix or "") .. ":" .. tostring(arg.itemLevel or ""))
  record(kind, arg, tag)
end

if A and A.GetItemSearchResultInfo and C_Timer then
  local f = CreateFrame("Frame")
  for _, e in ipairs({ "ITEM_SEARCH_RESULTS_UPDATED", "ITEM_SEARCH_RESULTS_ADDED", "COMMODITY_SEARCH_RESULTS_UPDATED",
    "COMMODITY_SEARCH_RESULTS_ADDED" }) do
    pcall(f.RegisterEvent, f, e)
  end
  f:SetScript("OnEvent", function(_, e, a1)
    soon(e:find("^COMMODITY") and "C" or "I", a1)
  end)
end

-- The auction house's throttle and every query sent to it (8.12.2026, the private plan's "fas 0": what holds the throttle
-- when a click finds it busy) - db.ahLog, the last AH_KEEP lines "time|ms|what|who|ready": time() and GetTime() in ms;
-- what:
--   send     a query or action sent - who: ours named by NS.AHTag (lookup, browse, more, buylook, bid, cbuy, cconfirm,
--            post, owned, selllook, show, scan), else "other" - then ":" and the call
--   SENT, RESP, QUEUED, DROPPED, READY  the game's throttle events
--   ITEM, COMMODITY, BROWSE, BROWSE+, OWNED  answers (who: the item ID); CREATED a post taken; ERR AUCTION_HOUSE_SHOW_ERROR
--            (who: its code); SHOW / CLOSED the auction house
--   FREE, BUSY  the throttle seen free / busy (IsThrottledMessageSystemReady, checked every frame while it is open)
-- ready: the throttle free just before (send) or at the event (1/0, ? not known). tools/ahdata.py keeps them (alog).
-- 8.12.2026, a 6th field - what it was about: send: the item key ("itemID:suffix:level"), the search text, the auctionID or
-- the item ID of the call; ITEM: the answer's item key. And HOLD (Search.lua busy): why the sweep waits - who: buying,
-- settle (after a purchase), click, ready, hover, deal; "" when it stops waiting.
-- The pages are told when it goes free or busy (NS.SellThrottle, NS.SearchThrottle): their buttons at once.
do
  local AH_KEEP = 30000 -- (8.12.2026: 15000 -> 30000 - about an hour of sweeping, kept only at a /reload or logout)
  local tag -- ours: { who, ready, t } named in the frame it is sent in
  -- a message the game sends on its own (SENT with no call of a C_AuctionHouse function in its frame - after a purchase,
  -- 0.6-0.8 s after it): NS.gameSentT (8.12.2026, Search.lua busy - the sweep waits for it after a purchase)
  local callT
  local free -- the throttle as last seen (nil: not watched)
  local queuedT -- GetTime() a message was queued by the game, not sent yet (NS.AHQueued, 2 s at most)
  function NS.AHQueued() return queuedT ~= nil and GetTime() - queuedT < 2 end
  local function ready()
    local f = A and A.IsThrottledMessageSystemReady
    if not f then return true end
    local ok, r = pcall(f)
    return not ok or r and true or false
  end
  local function ikText(k)
    return type(k) == "table" and string.format("%d:%d:%d", k.itemID or 0, k.itemSuffix or 0, k.itemLevel or 0) or nil
  end
  -- what a call was about (the 6th field)
  local function target(name, a1)
    if name == "SendBrowseQuery" then
      return type(a1) == "table" and type(a1.searchString) == "string" and a1.searchString:sub(1, 40) or nil
    end
    if type(a1) == "table" then return ikText(a1) end
    if type(a1) == "number" then return tostring(a1) end
  end
  local function ahLine(what, who, r, tgt)
    local db = NS.DB and NS.DB() or AHDealsDB
    if type(db) ~= "table" then return end
    if type(db.ahLog) ~= "table" then db.ahLog = {} end
    local L = db.ahLog
    -- (ms with %.0f: %d stops at 2^31 - GetTime() is the computer's uptime, 2^31 ms = 25 days; 8.12.2026)
    L[#L + 1] = string.format("%d|%.0f|%s|%s|%s", time(), GetTime() * 1000, what, tostring(who or ""),
      r == nil and "?" or r and "1" or "0") .. (tgt and ("|" .. tostring(tgt):gsub("|", "/")) or "")
    if #L > AH_KEEP + 1000 then
      local drop = #L - AH_KEEP
      for i = 1, #L - drop do L[i] = L[i + drop] end
      for i = #L, #L - drop + 1, -1 do L[i] = nil end
    end
  end
  function NS.AHTag(who) tag = { who = who, ready = ready(), t = GetTime() } end
  -- a line of ours (8.12.2026: HOLD - Search.lua's busy; LOOK - a look-up's verdict, with what it was about)
  function NS.AHNote(what, who, tgt) ahLine(what, who and tostring(who):gsub("|", "/") or nil, ready(), tgt) end

  if A and hooksecurefunc then
    for _, name in ipairs({ "SendBrowseQuery", "RequestMoreBrowseResults", "SendSearchQuery", "SendSellSearchQuery",
      "RequestMoreItemSearchResults", "RequestMoreCommoditySearchResults", "PlaceBid", "StartCommoditiesPurchase",
      "ConfirmCommoditiesPurchase", "PostItem", "ConfirmPostItem", "PostCommodity", "ConfirmPostCommodity",
      "QueryOwnedAuctions", "QueryBids", "CancelAuction", "ReplicateItems", "SearchForFavorites" }) do
      if type(A[name]) == "function" then
        hooksecurefunc(A, name, function(a1)
          callT = GetTime()
          local who, r = "other", nil
          if tag and tag.t == GetTime() then who, r = tag.who, tag.ready end
          tag = nil
          ahLine("send", who .. ":" .. name, r, target(name, a1))
        end)
      end
    end
  end

  local EV = { AUCTION_HOUSE_THROTTLED_MESSAGE_SENT = "SENT", AUCTION_HOUSE_THROTTLED_MESSAGE_RESPONSE_RECEIVED = "RESP",
    AUCTION_HOUSE_THROTTLED_MESSAGE_QUEUED = "QUEUED", AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED = "DROPPED",
    AUCTION_HOUSE_THROTTLED_SYSTEM_READY = "READY", AUCTION_HOUSE_SHOW_ERROR = "ERR", ITEM_SEARCH_RESULTS_UPDATED = "ITEM",
    COMMODITY_SEARCH_RESULTS_UPDATED = "COMMODITY", AUCTION_HOUSE_BROWSE_RESULTS_UPDATED = "BROWSE",
    AUCTION_HOUSE_BROWSE_RESULTS_ADDED = "BROWSE+", OWNED_AUCTIONS_UPDATED = "OWNED", AUCTION_HOUSE_AUCTION_CREATED = "CREATED",
    AUCTION_HOUSE_SHOW = "SHOW", AUCTION_HOUSE_CLOSED = "CLOSED" }
  -- the throttle every frame while the auction house is open: FREE / BUSY when it changes, and the pages told
  local watch = CreateFrame("Frame")
  watch:Hide()
  watch:SetScript("OnUpdate", function()
    local r = ready()
    if r == free then return end
    free = r
    ahLine(r and "FREE" or "BUSY", nil, r)
    if NS.SellThrottle then NS.SellThrottle(r) end
    if NS.SearchThrottle then NS.SearchThrottle(r) end
  end)
  local f = CreateFrame("Frame")
  for e in pairs(EV) do pcall(f.RegisterEvent, f, e) end
  f:SetScript("OnEvent", function(_, e, a1)
    local who = a1
    if type(a1) == "table" then who = a1.itemID end
    ahLine(EV[e], type(who) == "number" and who or nil, ready(), type(a1) == "table" and ikText(a1) or nil)
    if e == "AUCTION_HOUSE_THROTTLED_MESSAGE_SENT" then
      -- (the event comes inside the call, before its hook: told apart the next frame)
      local t = GetTime()
      C_Timer.After(0, function() if callT ~= t then NS.gameSentT = t end end)
    end
    -- a message the game holds to send when the throttle lets it (RequestMoreBrowseResults sent on the answer, the
    -- game's own after a purchase): NS.AHQueued until it goes (SENT) or is dropped (DROPPED) - 9.12.2026: a look-up
    -- sent in the frame the throttle freed went before it and the game dropped it, a page of the search list lost
    -- (3 of 51 in 2.5 min)
    if e == "AUCTION_HOUSE_THROTTLED_MESSAGE_QUEUED" then queuedT = GetTime()
    elseif e == "AUCTION_HOUSE_THROTTLED_MESSAGE_SENT" or e == "AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED" then queuedT = nil end
    if e == "AUCTION_HOUSE_SHOW" then watch:Show()
    elseif e == "AUCTION_HOUSE_CLOSED" then watch:Hide(); free, queuedT = nil, nil end
  end)
  if AuctionHouseFrame and AuctionHouseFrame.IsShown and AuctionHouseFrame:IsShown() then watch:Show() end -- (a /reload)
end

-- how many answers are kept (/ahdeals log)
function NS.SearchCount()
  local db = NS.DB and NS.DB()
  local list = db and type(db.searches) == "table" and db.searches[realmKey()]
  return type(list) == "table" and #list or 0
end

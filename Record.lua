local ADDON, NS = ...

-- Every item search the game answers - ours (Search, Sweep, Sell, Buy) and the default auction house window's - into
-- AHDealsDB.searches[realm], one line per answer (3.12.2026). Unlike the replicate scan it tells each auction's id, bid
-- and owners. tools/ahdata.py reads the lines into the table searches.
--
-- line:  t|I or C|itemID|rows in the answer|row;row;...  (the answer as the game had it 1 s after its last update)
-- I row: auctionID,variant key,buyout,bid,minBid,quantity,time left band (0 short .. 3 very long),flags,owners
-- C row: auctionID,itemID:,unit price,,,quantity,seconds left,flags,owners
-- flags: m = ours, a = our account's; owners "a/b", "+n" at the end when the game named fewer than there are

local MAX_ROWS = 200      -- rows kept of one answer (the cheapest first)
local KEEP = 6000         -- lines kept per realm (archive.py copies the saved variables out before they go)
local SAME_FOR = 600      -- the same answer again within 10 minutes: not kept again

local A = C_AuctionHouse
local pending, last = {}, {}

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
  local l = last[tag]
  if l and l.body == body and now - l.t < SAME_FOR then return end
  last[tag] = { body = body, t = now }
  db.searches = type(db.searches) == "table" and db.searches or {}
  local rk = realmKey()
  local list = type(db.searches[rk]) == "table" and db.searches[rk] or {}
  db.searches[rk] = list
  list[#list + 1] = table.concat({ now, kind, id, n, body }, "|")
  if #list > KEEP + 500 then
    local keep = {}
    for i = #list - KEEP + 1, #list do keep[#keep + 1] = list[i] end
    db.searches[rk] = keep
  end
end

-- the answer comes in pages (UPDATED, then ADDED): kept once it has been still for a second
local function soon(kind, arg)
  if not arg or (kind == "I" and type(arg) ~= "table") then return end
  local tag = kind .. (kind == "C" and arg or (arg.itemID or "?") .. ":" .. tostring(arg.itemSuffix or "") .. ":" .. tostring(arg.itemLevel or ""))
  local p = pending[tag]
  if p then p.n = p.n + 1 else p = { n = 1 }; pending[tag] = p end
  local mine = p.n
  C_Timer.After(1, function()
    if pending[tag] ~= p or p.n ~= mine then return end
    pending[tag] = nil
    record(kind, arg, tag)
  end)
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

-- how many answers are kept (/ahdeals log)
function NS.SearchCount()
  local db = NS.DB and NS.DB()
  local list = db and type(db.searches) == "table" and db.searches[realmKey()]
  return type(list) == "table" and #list or 0
end

local ADDON, NS = ...

-- "/ahdeals filtertest [text]" (19.12.2026): does the server use a browse query's filters? One suffix (default "of the
-- Owl") searched straight (C_AuctionHouse.SendBrowseQuery) with each kind of filter in turn - none, quality, a level
-- range, item classes - every page of each; per query its rows and the rows that break its filter (white/grey, outside
-- the levels, another class). For the new sweep: a suffix split into item classes and level ranges is only worth it if
-- the server filters. Out: the chat and db.filterTest. While it runs Search.lua leaves the answers alone
-- (NS.FilterTesting).

local A = C_AuctionHouse
local E = Enum or {}
local function F(name) return E.AuctionHouseFilter and E.AuctionHouseFilter[name] end
local ARMOR, WEAPON = (E.ItemClass and E.ItemClass.Armor) or 4, (E.ItemClass and E.ItemClass.Weapon) or 2
local PAGES_MAX, WAIT, STEP_TIMEOUT = 4, 0.7, 8

local function variants()
  local v = {
    { name = "none" },
    { name = "levels 30-60", minLevel = 30, maxLevel = 60, lo = 30, hi = 60 },
    { name = "armor", classes = { { classID = ARMOR } }, class = ARMOR },
    { name = "armor/cloth", classes = { { classID = ARMOR, subClassID = 1 } }, class = ARMOR, sub = 1 },
    { name = "weapons", classes = { { classID = WEAPON } }, class = WEAPON },
  }
  local q = {}
  for _, n in ipairs({ "UncommonQuality", "RareQuality", "EpicQuality", "LegendaryQuality" }) do if F(n) then q[#q + 1] = F(n) end end
  if #q > 0 then table.insert(v, 2, { name = "green+", filters = q, minQ = 2 }) end
  return v
end

-- an item's required level and class (19.12.2026: no GetItemInfoInstant in this client; NS.ItemInfo knew no level of
-- 473 rows): GetItemInfo, or C_Item's - nil while the game has not loaded the item
local function itemFacts(id)
  local get = GetItemInfo or (C_Item and C_Item.GetItemInfo)
  if not get then return end
  local ok, _, _, _, _, req, _, _, _, _, _, _, classID, subID = pcall(get, id)
  if ok then return req, classID, subID end
end

local run -- { text, list, i, page, t, out = {} }
local function say(s) print("|cff33ff99AHDeals filtertest:|r " .. s) end

local function judge(v)
  local rows, low, lvl, cls, unknown = 0, 0, 0, 0, 0
  for _, r in ipairs(A.GetBrowseResults() or {}) do
    local k = r.itemKey
    if type(k) == "table" and k.itemID then
      rows = rows + 1
      local ok, info = pcall(A.GetItemKeyInfo, k)
      local q = ok and type(info) == "table" and info.quality
      if v.minQ and type(q) == "number" and q < v.minQ then low = low + 1 end
      local level, classID, subID = itemFacts(k.itemID)
      if (v.lo or v.class) and type(level) ~= "number" then unknown = unknown + 1
      else
        if v.lo and level > 0 and (level < v.lo or level > v.hi) then lvl = lvl + 1 end
        if v.class and (classID ~= v.class or (v.sub and subID ~= v.sub)) then cls = cls + 1 end
      end
    end
  end
  return rows, low, lvl, cls, unknown
end

local step
local function finish(v, note)
  -- (an error here must not leave NS.FilterTesting on: the sweep would ignore every answer)
  local ok, rows, low, lvl, cls, unknown = pcall(judge, v)
  if not ok then say(v.name .. ": " .. tostring(rows)); rows, low, lvl, cls, unknown = 0, 0, 0, 0, 0 end
  local line = string.format("%s: %d rows (%d pages%s)%s%s%s%s", v.name, rows, run.page, note or "",
    v.minQ and string.format(", %d white/grey", low) or "", v.lo and string.format(", %d outside the levels (%d unknown)", lvl, unknown) or "",
    v.class and string.format(", %d of another class (%d unknown)", cls, unknown) or "", "")
  say(line)
  run.out[#run.out + 1] = line
  run.i, run.page = run.i + 1, 0
  C_Timer.After(1.0, step)
end

step = function()
  if not run then return end
  local v = run.list[run.i]
  if not v then
    local d = NS.DB and NS.DB()
    if d then d.filterTest = { at = date("%d.%m %H:%M"), text = run.text, lines = run.out } end
    say("done.")
    run, NS.FilterTesting = nil, nil
    return
  end
  run.page, run.t, run.v = 1, GetTime(), v
  local q = { searchString = run.text, sorts = {}, filters = v.filters or {}, itemClassFilters = v.classes or {},
    minLevel = v.minLevel, maxLevel = v.maxLevel }
  local my = run
  if not pcall(A.SendBrowseQuery, q) then return finish(v, ", not sent") end
  C_Timer.After(STEP_TIMEOUT, function() if run == my and run.v == v and run.t then run.t = nil; finish(v, ", timed out") end end)
end

local ev = CreateFrame("Frame")
ev:RegisterEvent("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
pcall(ev.RegisterEvent, ev, "AUCTION_HOUSE_BROWSE_RESULTS_ADDED")
ev:RegisterEvent("AUCTION_HOUSE_CLOSED")
ev:SetScript("OnEvent", function(_, e)
  if not (run and run.t) then return end
  if e == "AUCTION_HOUSE_CLOSED" then say("stopped (the auction house closed)."); run, NS.FilterTesting = nil, nil; return end
  local v = run.v
  if A.HasFullBrowseResults and not A.HasFullBrowseResults() and run.page < PAGES_MAX then
    run.page = run.page + 1
    run.t = GetTime()
    C_Timer.After(WAIT, function() if run and run.v == v then pcall(A.RequestMoreBrowseResults) end end)
    return
  end
  run.t = nil
  finish(v)
end)

NS.FilterTest = function(text)
  if run then say("already running."); return end
  if not (AuctionHouseFrame and AuctionHouseFrame:IsShown()) then say("open the auction house first."); return end
  if NS.Sweeping and NS.Sweeping() then say("stop the sweep first."); return end
  text = text and text ~= "" and text or "of the Owl"
  run = { text = text, list = variants(), i = 1, page = 0, out = {} }
  NS.FilterTesting = true
  say(string.format("%s, %d queries ...", text, #run.list))
  step()
end

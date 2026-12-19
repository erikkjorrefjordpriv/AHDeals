local ADDON, NS = ...

-- "/ahdeals filtertest" (19.12.2026): what a browse query can do, and what it costs - for the new sweep's query set.
-- Each query below is sent straight (C_AuctionHouse.SendBrowseQuery), every page read; a page is asked for as soon as
-- the game's throttle is free, so the time per page is the real cost of one message. Per query: rows, pages, seconds
-- (and per page), rows that break its filter. Questions: several item classes in one query? a query with no text, only
-- a class? "of the" + Armor - how many pages, how long? does a query cost more than its pages (one page vs many)?
-- Out: the chat and db.filterTest. While it runs Search.lua leaves the answers alone (NS.FilterTesting).
-- (First version 19.12 08:44: the server applies levels, Armor, Armor/Cloth, Weapon exactly - "of the Owl".)

local A = C_AuctionHouse
local E = Enum or {}
local ARMOR, WEAPON = (E.ItemClass and E.ItemClass.Armor) or 4, (E.ItemClass and E.ItemClass.Weapon) or 2
local MISC, CLOTH, LEATHER, PLATE = 0, 1, 2, 4 -- Armor subclasses (Miscellaneous = rings, necks, trinkets, off-hands)
local PAGES_MAX, STEP_TIMEOUT, READY_WAIT = 40, 10, 1.5

local function variants()
  return {
    { name = "Tiger, no filter", text = "of the Tiger" },
    { name = "Tiger, Leather+Plate+Cloth+Weapon", text = "of the Tiger",
      classes = { { classID = ARMOR, subClassID = LEATHER }, { classID = ARMOR, subClassID = PLATE },
                  { classID = ARMOR, subClassID = CLOTH }, { classID = WEAPON } } },
    { name = "Tiger, Leather", text = "of the Tiger", classes = { { classID = ARMOR, subClassID = LEATHER } } },
    { name = "no text, Armor/Misc 54-60", text = "", classes = { { classID = ARMOR, subClassID = MISC } }, minLevel = 54, maxLevel = 60 },
    { name = "no text, Armor/Misc 5-23", text = "", classes = { { classID = ARMOR, subClassID = MISC } }, minLevel = 5, maxLevel = 23 },
    { name = "of the, Armor", text = "of the", classes = { { classID = ARMOR } } },
    { name = "Tiger, no filter (again)", text = "of the Tiger" },
  }
end

-- an item's required level and class (no GetItemInfoInstant in this client): nil while the game has not loaded it
local function itemFacts(id)
  local get = GetItemInfo or (C_Item and C_Item.GetItemInfo)
  if not get then return end
  local ok, _, _, _, _, req, _, _, _, _, _, _, classID, subID = pcall(get, id)
  if ok then return req, classID, subID end
end

local function allowed(v, classID, subID)
  if not v.classes then return true end
  for _, c in ipairs(v.classes) do
    if classID == c.classID and (c.subClassID == nil or subID == c.subClassID) then return true end
  end
  return false
end

local run -- { list, i, v, page, t0, tPage, times = {}, out = {} }
local function say(s) print("|cff33ff99AHDeals filtertest:|r " .. s) end

local function judge(v)
  local rows, lvl, cls, unknown, text = 0, 0, 0, 0, 0
  local want = v.text ~= "" and v.text:lower() or nil
  for _, r in ipairs(A.GetBrowseResults() or {}) do
    local k = r.itemKey
    if type(k) == "table" and k.itemID then
      rows = rows + 1
      local level, classID, subID = itemFacts(k.itemID)
      if type(level) ~= "number" then unknown = unknown + 1
      else
        if v.minLevel and level > 0 and (level < v.minLevel or level > v.maxLevel) then lvl = lvl + 1 end
        if not allowed(v, classID, subID) then cls = cls + 1 end
      end
      if want then
        local ok, info = pcall(A.GetItemKeyInfo, k)
        local name = ok and type(info) == "table" and info.itemName
        if type(name) == "string" and not name:lower():find(want, 1, true) then text = text + 1 end
      end
    end
  end
  return rows, lvl, cls, unknown, text
end

local step
-- when the throttle lets a message go: at once, else at its "ready" event (or READY_WAIT s, whichever first)
local waiting
local function whenReady(f)
  local ready = not A.IsThrottledMessageSystemReady or A.IsThrottledMessageSystemReady()
  if ready then f(); return end
  local done = false
  waiting = function() if not done then done = true; waiting = nil; f() end end
  C_Timer.After(READY_WAIT, function() if waiting then waiting() end end)
end

local function finish(v, note)
  local ok, rows, lvl, cls, unknown, text = pcall(judge, v)
  if not ok then say(v.name .. ": " .. tostring(rows)); rows, lvl, cls, unknown, text = 0, 0, 0, 0, 0 end
  local secs = GetTime() - run.t0
  local line = string.format("%s: %d rows, %d pages, %.2f s (%.2f s/page; pages %s)%s, %d outside the levels, %d of another class, %d without the text, %d unknown",
    v.name, rows, run.page, secs, secs / math.max(run.page, 1), table.concat(run.times, " "), note or "", lvl, cls, text, unknown)
  say(line)
  run.out[#run.out + 1] = line
  run.i, run.v = run.i + 1, nil
  whenReady(step)
end

step = function()
  if not run then return end
  local v = run.list[run.i]
  if not v then
    local d = NS.DB and NS.DB()
    if d then d.filterTest2 = { at = date("%d.%m %H:%M"), lines = run.out } end
    say("done.")
    run, NS.FilterTesting = nil, nil
    return
  end
  run.v, run.page, run.times = v, 1, {}
  run.t0 = GetTime()
  run.tPage = run.t0
  local q = { searchString = v.text, sorts = {}, filters = {}, itemClassFilters = v.classes or {},
    minLevel = v.minLevel, maxLevel = v.maxLevel }
  local my = run
  if not pcall(A.SendBrowseQuery, q) then return finish(v, ", not sent") end
  C_Timer.After(STEP_TIMEOUT, function()
    if run == my and run.v == v and run.page == 1 and #run.times == 0 then finish(v, ", no answer") end
  end)
end

local ev = CreateFrame("Frame")
for _, e in ipairs({ "AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", "AUCTION_HOUSE_BROWSE_RESULTS_ADDED", "AUCTION_HOUSE_BROWSE_FAILURE",
  "AUCTION_HOUSE_THROTTLED_SYSTEM_READY", "AUCTION_HOUSE_CLOSED" }) do pcall(ev.RegisterEvent, ev, e) end
ev:SetScript("OnEvent", function(_, e)
  if e == "AUCTION_HOUSE_THROTTLED_SYSTEM_READY" then if waiting then waiting() end; return end
  if not (run and run.v) then return end
  if e == "AUCTION_HOUSE_CLOSED" then say("stopped (the auction house closed)."); run, NS.FilterTesting = nil, nil; return end
  local v = run.v
  if e == "AUCTION_HOUSE_BROWSE_FAILURE" then return finish(v, ", the server refused it") end
  run.times[#run.times + 1] = string.format("%.2f", GetTime() - run.tPage)
  if A.HasFullBrowseResults and not A.HasFullBrowseResults() and run.page < PAGES_MAX then
    run.page = run.page + 1
    local my = run
    whenReady(function()
      if run == my and run.v == v then
        run.tPage = GetTime(); pcall(A.RequestMoreBrowseResults)
        local n = #run.times
        C_Timer.After(STEP_TIMEOUT, function() if run == my and run.v == v and #run.times == n then finish(v, ", a page did not come") end end)
      end
    end)
    return
  end
  finish(v)
end)

NS.FilterTest = function()
  if run then say("already running."); return end
  if not (AuctionHouseFrame and AuctionHouseFrame:IsShown()) then say("open the auction house first."); return end
  if NS.Sweeping and NS.Sweeping() then say("stop the sweep first."); return end
  run = { list = variants(), i = 1, page = 0, out = {}, times = {} }
  NS.FilterTesting = true
  say(string.format("%d queries, about a minute ...", #run.list))
  whenReady(step)
end

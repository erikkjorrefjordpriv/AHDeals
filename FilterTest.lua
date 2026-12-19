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

local PRICE = (E.AuctionHouseSortOrder and E.AuctionHouseSortOrder.Price) or 0
-- weapon subclasses (classic): axes, bows, guns, maces, polearms, swords, staves, fist, daggers, thrown, crossbows, wands
local WEAPON_SUBS = { 0, 1, 2, 3, 4, 5, 6, 7, 8, 10, 13, 15, 16, 18, 19 }
local function weapons()
  local t = {}
  for _, s in ipairs(WEAPON_SUBS) do t[#t + 1] = { classID = WEAPON, subClassID = s } end
  return t
end
local function plus(a, b) local t = {} for _, x in ipairs(a) do t[#t + 1] = x end for _, x in ipairs(b) do t[#t + 1] = x end return t end

-- v5 (19.12.2026 11:39 answered v4: page 1 the same 500 rows whatever ONE sort key says): the search box sends TWO keys
-- ("0/1r" in searchTimes: price, then key 1 reversed) - the server may want both. Page 1 alone, Owl and Tiger in turn
-- (no answer from a cache of the same text)
local function variants()
  local function s(a, ar, b, br) return { { sortOrder = a, reverseSort = ar }, { sortOrder = b, reverseSort = br } } end
  return {
    { name = "Owl p1, 0 + 1r (the box's)", text = "of the Owl", sorts = s(0, false, 1, true), pages = 1 },
    { name = "Tiger p1, 0r + 1r", text = "of the Tiger", sorts = s(0, true, 1, true), pages = 1 },
    { name = "Owl p1, 0r + 1r", text = "of the Owl", sorts = s(0, true, 1, true), pages = 1 },
    { name = "Tiger p1, 0 + 1r (the box's)", text = "of the Tiger", sorts = s(0, false, 1, true), pages = 1 },
    { name = "Owl p1, 0 + 1", text = "of the Owl", sorts = s(0, false, 1, false), pages = 1 },
    { name = "Tiger p1, 0 alone", text = "of the Tiger", sorts = { { sortOrder = 0, reverseSort = false } }, pages = 1 },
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
  local rows, lvl, cls, unknown, text, weap, up, down, first, last = 0, 0, 0, 0, 0, 0, 0, 0, nil, nil
  local prev, P = nil, {}
  local want = v.text ~= "" and v.text:lower() or nil
  for _, r in ipairs(A.GetBrowseResults() or {}) do
    local k = r.itemKey
    if type(k) == "table" and k.itemID then
      rows = rows + 1
      local p = r.minPrice
      if type(p) == "number" then
        first = first or p; last = p; P[#P + 1] = p
        if prev then if p > prev then up = up + 1 elseif p < prev then down = down + 1 end end
        prev = p
      end
      local level, classID, subID = itemFacts(k.itemID)
      if classID == WEAPON then weap = weap + 1 end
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
  table.sort(P)
  run.spread = #P > 0 and string.format("min %.2f median %.2f max %.2f g", P[1] / 1e4, P[math.ceil(#P / 2)] / 1e4, P[#P] / 1e4) or ""
  run.order = string.format("price %s..%s g, %d up %d down", first and string.format("%.2f", first / 1e4) or "?",
    last and string.format("%.2f", last / 1e4) or "?", up, down)
  run.weap = weap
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
  local line = string.format("%s: %d rows (%d weapons), %d pages, %.2f s%s, %s, %s",
    v.name, rows, run.weap or 0, run.page, secs, note or "", run.spread or "", run.order or "")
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
    if d then d.filterTest5 = { at = date("%d.%m %H:%M"), lines = run.out } end
    say("done.")
    run, NS.FilterTesting = nil, nil
    return
  end
  run.v, run.page, run.times = v, 1, {}
  run.t0 = GetTime()
  run.tPage = run.t0
  local q = { searchString = v.text, sorts = v.sorts or {}, filters = {}, itemClassFilters = v.classes or {},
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
  if A.HasFullBrowseResults and not A.HasFullBrowseResults() and run.page < (v.pages or PAGES_MAX) then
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

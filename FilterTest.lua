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

-- "/ahdeals filtertest boxes": the boxes searched once each, as the box sweep would (two sort keys: price ascending;
-- page 1 only): per box its rows, whether page 1 held them all, its last (dearest) price against the analysis' cut, the
-- rows of ticked suffixes; at the end the whole pass's seconds. Out: db.boxTest.
-- the B95 boxes (analysis 19.12.2026, v2 after the 13:10 test: 25 one-page boxes; the AH ignores one-letter words, so "of the b"
-- was "of the"; cut nil = the box fits one page, ~95 % of the deal profit in-sample): text, class groups, levels, price cut g
local BOXES = {
  { "of the Tiger", { "Misc", "Cloth", "Leather", "Plate", "W1h", "Staff" }, 5, 60, 10.36 },
  { "of the", { "Misc" }, 5, 60, 1.29 },
  { "of", { "Misc", "Cloth", "Ranged" }, 55, 60, 3.96 },
  { "of the", { "Cloth", "Leather", "Staff" }, 10, 29, 0.22 },
  { "of Agility", { "Misc", "Leather", "Mail", "W1h", "Ranged" }, 10, 60, 10.36 },
  { "wrath", { "Misc", "Cloth", "Mail", "Plate" }, 15, 54, 1.51 },
  { "of the", { "Leather", "Plate", "Staff" }, 30, 60, 0.94 },
  { "of Healing", { "Misc", "Cloth", "Leather", "Plate", "Shield", "Staff", "Ranged" }, 5, 60, 4.65 },
  { "of Power", { "Misc", "Cloth", "Leather", "Mail", "Plate", "W1h", "W2h", "Staff" }, 5, 60, 2.09 },
  { "of Magic", { "Misc", "Cloth", "Leather", "Shield", "W1h", "Staff" }, 5, 60, 8.83 },
  { "of the", { "Misc", "Mail", "Plate", "Shield" }, 55, 60, 6.41 },
  { "of the", { "Mail" }, 35, 49, 1.51 },
  { "of the Sorcerer", { "Misc", "Cloth", "Leather", "Shield", "W1h", "Staff" }, 5, 60, 2.45 },
  { "wrath", { "Misc", "Cloth", "Plate", "Ranged" }, 45, 60, 27.11 },
  { "of the", { "Misc", "Mail", "Plate", "Shield" }, 45, 49, 2.45 },
  { "of Strength", { "Misc", "Cloth", "Leather", "Mail", "Plate", "Shield", "W2h" }, 5, 60, 2.09 },
  { "of the", { "Misc", "Plate", "Shield" }, 50, 54, 3.38 },
  { "of the Monkey", { "Misc", "Cloth", "Leather", "Mail", "W1h" }, 5, 60, 3.96 },
  { "of the", { "Plate", "Shield" }, 30, 44, 1.78 },
  { "of", { "Misc", "Cloth", "Staff" }, 5, 14, 0.42 },
  { "of the", { "Mail", "Staff" }, 20, 34, 0.68 },
  { "of Healing", { "Mail", "Plate", "Ranged" }, 5, 60, nil },
  { "of the Bandit", { "Misc", "Cloth", "Leather", "W1h", "Ranged" }, 5, 60, nil },
  { "of the", { "Leather", "Mail", "Shield" }, 5, 19, 0.42 },
  { "of the", { "Cloth", "Leather" }, 20, 29, 0.42 },
}
local SUFFIXES = { "of the Tiger", "of Agility", "of the Sorcerer", "of Healing", "of Shadow Wrath", "of the Gorilla", "of the Bear", "of the Monkey", "of Magic", "of the Bandit", "of the Prophet", "of Frozen Wrath", "of Power", "of the Knight", "of the Falcon", "of the Eagle", "of the Defender", "of Holy Wrath", "of the Physician", "of the Beast", "of the Elder", "of Strength", "of the Champion", "of Arcane Wrath", "of Fiery Wrath", "of the Wolf", "of the Owl", "of the Channeler", "of Intellect" }
local GROUP = { Misc = { { ARMOR, 0 } }, Cloth = { { ARMOR, 1 } }, Leather = { { ARMOR, 2 } }, Mail = { { ARMOR, 3 } },
  Plate = { { ARMOR, 4 } }, Shield = { { ARMOR, 6 } }, W1h = { { WEAPON, 0 }, { WEAPON, 4 }, { WEAPON, 7 }, { WEAPON, 13 }, { WEAPON, 15 } },
  W2h = { { WEAPON, 1 }, { WEAPON, 5 }, { WEAPON, 6 }, { WEAPON, 8 } }, Staff = { { WEAPON, 10 } },
  Ranged = { { WEAPON, 2 }, { WEAPON, 3 }, { WEAPON, 16 }, { WEAPON, 18 }, { WEAPON, 19 } } }
-- green and better, as the search box sends them (searchTimes "f 8/9/10/11/12"; 19.12.2026 13:07 the boxes without it:
-- "of the b" / "of the p" full of white items?)
local QUALITY = { 8, 9, 10, 11, 12 }
local function boxVariants()
  local list = {}
  for i, b in ipairs(BOXES) do
    local classes = {}
    for _, g in ipairs(b[2]) do for _, c in ipairs(GROUP[g]) do classes[#classes + 1] = { classID = c[1], subClassID = c[2] } end end
    list[#list + 1] = { name = string.format("box %d %s [%s] %d-%d", i, b[1], table.concat(b[2], "+"), b[3], b[4]), text = b[1],
      classes = classes, minLevel = b[3], maxLevel = b[4], cut = b[5], pages = 1, box = true, filters = QUALITY,
      sorts = { { sortOrder = PRICE, reverseSort = false }, { sortOrder = 1, reverseSort = true } } }
  end
  return list
end
local function ticked(name)
  if type(name) ~= "string" then return false end
  for _, s in ipairs(SUFFIXES) do if name:sub(-#s) == s then return true end end
  return false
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
  local tick = 0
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
      if v.box then
        local ok, info = pcall(A.GetItemKeyInfo, k)
        if ok and type(info) == "table" and ticked(info.itemName) then tick = tick + 1 end
        if ok and type(info) == "table" and type(info.quality) == "number" and info.quality <= 1 then run.low = (run.low or 0) + 1 end
      end
    end
  end
  table.sort(P)
  run.spread = #P > 0 and string.format("min %.2f median %.2f max %.2f g", P[1] / 1e4, P[math.ceil(#P / 2)] / 1e4, P[#P] / 1e4) or ""
  run.order = string.format("price %s..%s g, %d up %d down", first and string.format("%.2f", first / 1e4) or "?",
    last and string.format("%.2f", last / 1e4) or "?", up, down)
  run.weap, run.tick, run.last = weap, tick, #P > 0 and P[#P] or nil
  run.full = not A.HasFullBrowseResults or A.HasFullBrowseResults()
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
  local line = v.box and string.format("%s: %d rows%s, %d ticked, %d grey/white, dearest %.2f g (cut %s), %.2f s%s, %d of another class, %d outside the levels",
      v.name, rows, run.full and "" or " (MORE PAGES)", run.tick or 0, run.low or 0, (run.last or 0) / 1e4, v.cut and string.format("%.2f", v.cut) or "none", secs, note or "", cls, lvl)
    or string.format("%s: %d rows (%d weapons), %d pages, %.2f s%s, %s, %s",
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
    local key = run.boxes and "boxTest" or "filterTest5"
    if d then d[key] = { at = date("%d.%m %H:%M"), lines = run.out, secs = GetTime() - run.start } end
    say(string.format("done: %d queries in %.1f s.", #run.list, GetTime() - run.start))
    run, NS.FilterTesting = nil, nil
    return
  end
  run.v, run.page, run.times, run.low = v, 1, {}, 0
  run.t0 = GetTime()
  run.tPage = run.t0
  local q = { searchString = v.text, sorts = v.sorts or {}, filters = v.filters or {}, itemClassFilters = v.classes or {},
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

NS.FilterTest = function(arg)
  if run then say("already running."); return end
  if not (AuctionHouseFrame and AuctionHouseFrame:IsShown()) then say("open the auction house first."); return end
  if NS.Sweeping and NS.Sweeping() then say("stop the sweep first."); return end
  local boxes = arg == "boxes"
  run = { list = boxes and boxVariants() or variants(), i = 1, page = 0, out = {}, times = {}, boxes = boxes, start = GetTime() }
  NS.FilterTesting = true
  say(string.format("%d queries, about a minute ...", #run.list))
  whenReady(step)
end

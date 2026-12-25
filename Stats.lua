local ADDON, NS = ...

-- Stats: the Stats page (beside Deals and Sell) and the status bar under all three pages (8.12.2026).
-- All of it comes from the log (db.log: posted, sold, expired, bought - the last 14 days, AHDeals.lua NS.Log) and our
-- own auctions as last read at the auction house (db.owned).
-- Profit is counted when an item sells: what the sale brought after the cut and the deposit it gave back, less what its
-- units cost when bought (the oldest bought first; an item not bought - looted, made, bought before the log - costs
-- nothing), less the deposits paid in the period (an expired auction keeps its deposit).
local St = {}
NS.Stats = St

local BAR_H = 22 -- the status bar's height (AHDeals.lua makes the window this much taller)
St.BAR_H = BAR_H
local CUT = 0.05 -- the auction house's cut of a sale
local MAIL_LIFE = 30 * 86400 -- an auction house mail runs out 30 days after it came (the log keeps when it runs out)
local MAIL_DELAY = 3600 -- the gold of a sale comes an hour after it
local LIST_ROWS = 7
-- the steps of the margin chart: a sale's profit (after the cut) against what its units cost, up to (not with) the
-- third value. Picked from the log (8.12.2026, 1547 sales of bought items: the middle one +307 %, a quarter under
-- +211 %, a quarter over +501 %): 1 / 3 / 32 / 40 / 20 / 5 % of the sales in these steps
local MARGIN = { { "loss", "Sold for less than it cost, after the cut", 0 },
  { "0-100", "Profit up to 100% of the cost (sold for up to 2 x what it cost)", 1 },
  { "100-250", "Profit 100-250% of the cost (sold for 2-3.5 x what it cost)", 2.5 },
  { "250-500", "Profit 250-500% of the cost (sold for 3.5-6 x what it cost)", 5 },
  { "500-1k", "Profit 500-1000% of the cost (sold for 6-11 x what it cost)", 10 },
  { "1k+", "Profit over 1000% of the cost (sold for 11 x or more what it cost)", math.huge } }

local GREEN, RED, GOLD, BLUE, GREY = { 0.30, 0.78, 0.40 }, { 0.86, 0.32, 0.28 }, { 0.95, 0.75, 0.25 },
  { 0.35, 0.60, 0.92 }, { 0.62, 0.55, 0.78 }

-- money, short: 1234g, 12.5g, 45s, 7c (plain), and the coin's colour (1 gold, 2 silver, 3 copper)
local function amount(c)
  c = math.floor(math.abs(c or 0) + 0.5)
  if c >= 1000000 then return math.floor(c / 10000 + 0.5) .. "g", 1 end
  if c >= 10000 then return (string.format("%.1f", c / 10000):gsub("%.0$", "")) .. "g", 1 end
  if c >= 100 then return math.floor(c / 100) .. "s", 2 end
  return c .. "c", 3
end
local COIN = { "|cffffd700", "|cffc7c7cf", "|cffeda55f" }
local function gold(c)
  local s, u = amount(c)
  return COIN[u] .. s .. "|r"
end
local function signed(c)
  return ((c or 0) < 0 and "|cffff5a4a-" or "|cff4ee36a+") .. amount(c) .. "|r"
end
local function minus(c) return ((c or 0) < 0 and "-" or "") .. amount(c) end
local function label(s) return "|cffffd100" .. s .. "|r" end
local function pct(a, b) return b > 0 and math.floor(a / b * 100 + 0.5) or 0 end
local function hoursText(h)
  if h < 1 then return math.max(1, math.floor(h * 60 + 0.5)) .. " min" end
  if h < 10 then return (string.format("%.1f", h):gsub("%.0$", "")) .. " h" end
  if h < 48 then return math.floor(h + 0.5) .. " h" end
  return (string.format("%.1f", h / 24):gsub("%.0$", "")) .. " days"
end

-- when a mail came (the time it runs out less 30 days), else when it was logged
local function arrivalOf(e)
  local t, m = tonumber(e[2]) or 0, tonumber(e[9])
  if m then
    local came = m - MAIL_LIFE
    if came <= t + 600 and came > t - MAIL_LIFE then return came end
  end
  return t
end
-- when a log entry happened: a sale an hour before its mail, an expiry or a purchase when its mail came, a post when logged
local function whenOf(e)
  local k = e[1]
  if k == "S" then return arrivalOf(e) - MAIL_DELAY end
  if k == "E" or k == "C" or k == "B" then return arrivalOf(e) end
  return tonumber(e[2]) or 0
end
-- local midnight of the day of t, back days before (-1: the next)
local function dayStart(t, back)
  local d = date("*t", t)
  return time({ year = d.year, month = d.month, day = d.day - (back or 0), hour = 0, min = 0, sec = 0 })
end

-- the log, read once per change -----------------------------------------------------------------------------------
-- sales  { when, brought after the cut, deposit back, cost of its units, name, key, units, units with a cost, bought }
-- buys   { when, paid, units }
-- posts  { when, deposit, name }
-- ends   { when, sold, name, price bin (under/over/none, nil) }
-- keyOf  the key of an item by its name
-- Q      the units bought and not sold, by key: { h = the first with units left, { cost each, units left, when,
--        its purchase in hist } ... }
-- hist   every purchase and sale, in order (History.lua): { kind = "B", when, name, key, qty, paid, soldQty, soldNet
--        (what its units sold for after the cut), soldAt } and { kind = "S", when, name, key, qty, net (after the cut),
--        gross, cut, back (deposit), cost, known (units with a cost), bought (when the first was bought) }
-- 25.12.2026: only the rows added since are read when the log has just grown (all 30,000 before, at each post and
-- purchase: 82 ms every 2 s while posting) - the lists go on in a new table, so what is kept by it (summaryOf) is made anew
local cache
local ID_BACK = 2000 -- a post learns its auction's id minutes later: so many rows back are asked again
local function readLog()
  local db = NS.DB and NS.DB()
  if not (db and NS.RealmKey) then return nil end
  local rk = NS.RealmKey()
  local log = type(db.log) == "table" and type(db.log[rk]) == "table" and db.log[rk] or {}
  local n = #log
  if cache and cache.rk == rk and cache.n == n and cache.last == log[n] then return cache end
  local Q, byName, open = {}, {}, {}
  local sales, buys, posts, ends, deposits, hist = {}, {}, {}, {}, {}, {}
  local first
  local from, c = 1, cache
  if c and c.rk == rk and c.log == log and c.n > 0 and n > c.n and log[c.n] == c.last and log[1] == c.row1 then
    Q, byName, open, first, from = c.Q, c.keyOf, c.open, c.first, c.n + 1
    sales, buys, posts, ends, deposits, hist = c.sales, c.buys, c.posts, c.ends, c.deposits, c.hist
    for i = math.max(1, c.n - ID_BACK), c.n do
      local e = log[i]
      if e[1] == "P" and e[13] then deposits[e[13]] = tonumber(e[8]) or 0 end
    end
  end
  cache = nil -- (an error half way: read all of it again)
  for i = from, n do
    local e = log[i]
    local kind, key, name = e[1], e[3] or nil, e[4] or nil
    local qty = math.max(1, tonumber(e[5]) or 1)
    local a, b, c = tonumber(e[6]) or 0, tonumber(e[7]) or 0, tonumber(e[8]) or 0
    local when = whenOf(e)
    first = first or when
    if kind == "B" then
      if not key and name then key = byName[name] end
      local rec = { kind = "B", when = when, name = name or "?", key = key, qty = qty, paid = a, soldQty = 0, soldNet = 0 }
      hist[#hist + 1] = rec
      if key then
        if name then byName[name] = key end
        local q = Q[key]
        if not q then q = { h = 1 }; Q[key] = q end
        q[#q + 1] = { a / qty, qty, when, rec }
      end
      buys[#buys + 1] = { when, a, qty }
    elseif kind == "P" then
      posts[#posts + 1] = { when, c, name }
      if e[13] then deposits[e[13]] = c end
      if name then
        if key and not byName[name] then byName[name] = key end
        open[name] = open[name] or {}
        table.insert(open[name], e)
      end
    elseif kind == "S" then
      if not key and name then key = byName[name] end
      local cost, known, bought, need = 0, 0, nil, qty
      local q = key and Q[key]
      while q and need > 0 and q.h <= #q do
        local u = q[q.h]
        local take = math.min(need, u[2])
        cost, known, need = cost + take * u[1], known + take, need - take
        bought = bought or u[3]
        u[2] = u[2] - take
        if u[2] <= 0 then q.h = q.h + 1 end
        local rec = u[4] -- the purchase: what its units sold for
        if rec then
          rec.soldQty, rec.soldNet, rec.soldAt = rec.soldQty + take, rec.soldNet + (a - c) * take / qty, when
        end
      end
      sales[#sales + 1] = { when, a - c, b, cost, name or "?", key, qty, known, bought }
      hist[#hist + 1] = { kind = "S", when = when, name = name or "?", key = key, qty = qty, net = a - c, gross = a,
                          cut = c, back = b, cost = cost, known = known, bought = bought }
    end
    -- a sold or expired mail ends the first open post of its name (as sellCurve in AHDeals.lua); a cancel too
    if (kind == "S" or kind == "E") and name then
      local pe = open[name] and table.remove(open[name], 1)
      local bin
      if pe then
        local r = pe[11]
        if type(r) == "number" then bin = r <= 0 and "none" or r <= 1.0001 and "under" or "over" end
      end
      ends[#ends + 1] = { when, kind == "S", name, bin }
    elseif kind == "C" and name and open[name] then
      table.remove(open[name], 1)
    end
  end
  cache = { rk = rk, n = n, last = log[n], log = log, Q = Q, sales = sales, buys = buys, posts = posts, ends = ends,
            deposits = deposits, first = first, keyOf = byName, hist = hist, open = open, row1 = log[1] }
  return cache
end
St.ReadLog = readLog -- (History.lua)

-- the cost of qty units of a key not sold yet (after the units already taken), without taking them from Q
local function peek(Q, key, qty, taken)
  local q = key and Q[key]
  if not q then return 0, 0 end
  local skip = taken[key] or 0
  taken[key] = skip + qty
  local cost, known = 0, 0
  for i = q.h, #q do
    local avail = q[i][2]
    if skip >= avail then skip = skip - avail
    else
      avail, skip = avail - skip, 0
      local take = math.min(qty, avail)
      cost, known, qty = cost + take * q[i][1], known + take, qty - take
      if qty <= 0 then break end
    end
  end
  return cost, known
end

-- a period ---------------------------------------------------------------------------------------------------------
-- Today by hour, or the last 7 / 14 days by day: { from, to, label, name } each
local function columns(days)
  local now, cols = time(), {}
  if days == 1 then
    local t0 = dayStart(now)
    for h = 0, 23 do
      cols[#cols + 1] = { from = t0 + h * 3600, to = t0 + (h + 1) * 3600, label = h % 3 == 0 and tostring(h) or nil,
                          name = string.format("Today %02d:00 - %02d:00", h, (h + 1) % 24) }
    end
  else
    for i = days - 1, 0, -1 do
      local from = dayStart(now, i)
      cols[#cols + 1] = { from = from, to = dayStart(now, i - 1), label = date(days <= 7 and "%a %d" or "%d/%m", from),
                          name = date("%A %d %B", from) }
    end
  end
  return cols
end

local function summary(L, days)
  local cols = columns(days)
  local from, to = cols[1].from, cols[#cols].to
  for _, col in ipairs(cols) do col.sold, col.back, col.cost, col.dep, col.bought, col.n, col.nb = 0, 0, 0, 0, 0, 0, 0 end
  local function colOf(t)
    if t < from or t >= to then return nil end
    for i = #cols, 1, -1 do if t >= cols[i].from then return cols[i] end end
  end
  local s = { cols = cols, days = days, sold = 0, back = 0, cost = 0, dep = 0, n = 0, free = 0, bought = 0, nb = 0,
              S = 0, E = 0, hours = {}, byBin = {}, items = {},
              margin = {}, mn = 0 }
  for i = 1, #MARGIN do s.margin[i] = { 0, 0 } end
  local items, waits = s.items, {}
  local function item(name)
    local it = items[name]
    if not it then it = { name = name, n = 0, E = 0, sold = 0, back = 0, cost = 0, dep = 0 }; items[name] = it end
    return it
  end
  for _, x in ipairs(L.sales) do
    local col = colOf(x[1])
    if col then
      col.sold, col.back, col.cost, col.n = col.sold + x[2], col.back + x[3], col.cost + x[4], col.n + 1
      s.sold, s.back, s.cost, s.n = s.sold + x[2], s.back + x[3], s.cost + x[4], s.n + 1
      if x[8] < x[7] then s.free = s.free + 1 end
      if x[9] and x[8] >= x[7] and x[1] >= x[9] then waits[#waits + 1] = (x[1] - x[9]) / 3600 end
      -- the margin of a sale whose units all have a cost: what it made after the cut over what it cost (the deposit
      -- comes back with a sale), in the steps of MARGIN
      if x[8] >= x[7] and x[4] > 0 then
        local r, i = (x[2] - x[4]) / x[4], 1
        while i < #MARGIN and r >= MARGIN[i][3] do i = i + 1 end
        local g = s.margin[i]
        g[1], g[2], s.mn = g[1] + 1, g[2] + x[2] - x[4], s.mn + 1
      end
      local h = tonumber(date("%H", x[1])) or 0
      s.hours[h] = (s.hours[h] or 0) + 1
      local it = item(x[5])
      it.n, it.sold, it.back, it.cost = it.n + 1, it.sold + x[2], it.back + x[3], it.cost + x[4]
      it.key = it.key or x[6]
    end
  end
  for _, x in ipairs(L.posts) do
    local col = colOf(x[1])
    if col then
      col.dep, s.dep = col.dep + x[2], s.dep + x[2]
      if x[3] then local it = item(x[3]); it.dep = it.dep + x[2] end
    end
  end
  for _, x in ipairs(L.buys) do
    local col = colOf(x[1])
    if col then col.bought, col.nb, s.bought, s.nb = col.bought + x[2], col.nb + 1, s.bought + x[2], s.nb + 1 end
  end
  for _, x in ipairs(L.ends) do
    if x[1] >= from and x[1] < to then
      if x[2] then s.S = s.S + 1 else s.E = s.E + 1; local it = item(x[3]); it.E = it.E + 1 end
      if x[4] then
        local g = s.byBin[x[4]] or { 0, 0 }
        s.byBin[x[4]] = g
        g[1], g[2] = g[1] + 1, g[2] + (x[2] and 1 or 0)
      end
    end
  end
  for _, col in ipairs(cols) do col.profit = col.sold + col.back - col.cost - col.dep end
  for _, it in pairs(items) do it.profit = it.sold + it.back - it.cost - it.dep end
  s.profit = s.sold + s.back - s.cost - s.dep
  table.sort(waits)
  s.wait = #waits > 0 and waits[math.floor((#waits + 1) / 2)] or nil
  return s
end

-- a period's summary, kept 30 s (and until the log changes)
local sumCache = {}
local function summaryOf(L, days)
  local c, now = sumCache[days], time()
  if c and c.L == L and now - c.t < 30 then return c.s end
  local s = summary(L, days)
  sumCache[days] = { L = L, t = now, s = s }
  return s
end

-- the profit by item type, level range or suffix: the period's items summed in groups -------------------------------
local KIND_NAME = { cloth = "Cloth", leather = "Leather", mail = "Mail", plate = "Plate", cloak = "Cloak",
  shield = "Shield", ["1h"] = "1h", ["2h"] = "2h", ranged = "Ranged", staff = "Staff", wand = "Wand" }
local JEWEL_NAME = { neck = "Amulet", ring = "Ring", trinket = "Trinket", ["off-hand"] = "Off-hand", shirt = "Shirt" }
local MAX_GROUPS = 12 -- bars: more groups, and the ones nearest 0 go together in "Rest"

-- an item's group: its name, its place (level ranges keep their order) and the label under its bar
local function groupOf(by, key, name)
  if by == "suffix" then
    local sfx = (key and NS.SuffixName and NS.SuffixName(key)) or (name and name:match("^.+ (of .+)$"))
    if not sfx then return "No suffix", nil, "none" end
    return sfx, nil, (sfx:gsub("^of the ", ""):gsub("^of ", ""))
  end
  local id = key and tonumber(tostring(key):match("^(%d+)"))
  if not (id and NS.ItemMeta) then return "Not known", 99, "?" end
  local kind, level, _, slot = NS.ItemMeta(id)
  if by == "level" then
    local band = NS.LevelBand and NS.LevelBand(level)
    local a, b = tostring(band):match("^(%d+)-(%d+)$")
    if not a then return "No required level", 98, "none" end
    local lab = a == b and a or band
    return "Level " .. lab, tonumber(a), lab
  end
  local t = kind == "jewelry" and (JEWEL_NAME[slot] or "Jewelry") or KIND_NAME[kind]
  if not t then
    local instant = (C_Item and C_Item.GetItemInfoInstant) or GetItemInfoInstant
    t = instant and select(2, instant(id)) or nil
    if type(t) ~= "string" or t == "" then t = "Other" end
  end
  return t, nil, t
end

local function addTo(g, it)
  g.sold, g.back, g.cost, g.dep = g.sold + it.sold, g.back + it.back, g.cost + it.cost, g.dep + it.dep
  g.n, g.E, g.items = g.n + it.n, g.E + it.E, g.items + (it.items or 1)
end
local function newGroup(name, order, lab)
  return { name = name, order = order, label = lab, sold = 0, back = 0, cost = 0, dep = 0, n = 0, E = 0, items = 0 }
end

-- the groups of a period, for the profit chart: level ranges in order, the rest by profit (the best first)
local function groups(s, L, by)
  local byName, list = {}, {}
  for name, it in pairs(s.items) do
    local gname, order, lab = groupOf(by, it.key or L.keyOf[name], name)
    local g = byName[gname]
    if not g then g = newGroup(gname, order, lab); byName[gname] = g; list[#list + 1] = g end
    addTo(g, it)
    if not g.best or it.profit > g.best.profit then g.best = it end
    if not g.worst or it.profit < g.worst.profit then g.worst = it end
  end
  for _, g in ipairs(list) do g.profit = g.sold + g.back - g.cost - g.dep end
  if by == "level" then
    table.sort(list, function(a, b) return a.order < b.order end)
    return list
  end
  local rest
  if #list > MAX_GROUPS then
    table.sort(list, function(a, b) return math.abs(a.profit) > math.abs(b.profit) end)
    rest = newGroup("The rest", nil, "rest")
    for i = #list, MAX_GROUPS, -1 do addTo(rest, list[i]); list[i] = nil end
    rest.profit = rest.sold + rest.back - rest.cost - rest.dep
  end
  table.sort(list, function(a, b)
    if a.profit ~= b.profit then return a.profit > b.profit end
    return a.name < b.name
  end)
  list[#list + 1] = rest
  return list
end

-- our auctions now --------------------------------------------------------------------------------------------------
-- As read at the auction house (db.owned), less those the mail has told about since (each sold / expired / cancelled
-- mail that came after the read ends one auction of its name) and those whose time has run out since.
-- { at, n active, cost, value (after the cut), unknown (with no cost), sold, incoming (after the cut, with the deposit
-- back), ended }; { none = true } before the first read; nil before the saved variables are loaded
function St.Now()
  local db = NS.DB and NS.DB()
  local L = readLog()
  if not (db and L) then return nil end
  local own = type(db.owned) == "table" and db.owned[L.rk]
  if type(own) ~= "table" or type(own.list) ~= "table" then return { none = true } end
  local now, at = time(), tonumber(own.t) or 0
  local list = {}
  for id, v in pairs(own.list) do
    local key, name, qty, each, status, left = tostring(v):match("^(.-)|(.-)|(%d+)|(%d+)|(%d+)|(%d*)$")
    if key then
      list[#list + 1] = { id = id, key = key, name = name, qty = math.max(1, tonumber(qty) or 1),
                          each = tonumber(each) or 0, sold = status == "1", left = tonumber(left) }
    end
  end
  local log = L.log
  for i = #log, 1, -1 do
    local e = log[i]
    if (tonumber(e[2]) or 0) < at then break end
    local kind, name = e[1], e[4]
    if name and (kind == "S" or kind == "E" or kind == "C") and arrivalOf(e) >= at - 60 then
      local best, score = nil, -1
      for _, o in ipairs(list) do
        if not o.gone and o.name == name then
          local sc = ((kind == "S") == o.sold) and 2 or 0
          if kind == "S" and math.abs(o.each * o.qty - (tonumber(e[6]) or 0)) <= o.qty then sc = sc + 1 end
          if sc > score then best, score = o, sc end
        end
      end
      if best then best.gone = true end
    end
  end
  local r = { at = at, n = 0, cost = 0, value = 0, unknown = 0, sold = 0, incoming = 0, ended = 0 }
  local taken = {}
  for _, o in ipairs(list) do -- (the sold ones take the oldest units bought)
    if not o.gone and o.sold then
      r.sold = r.sold + 1
      r.incoming = r.incoming + o.each * o.qty * (1 - CUT) + (L.deposits[o.id] or 0)
      peek(L.Q, o.key, o.qty, taken)
    end
  end
  for _, o in ipairs(list) do
    if not o.gone and not o.sold then
      if o.left and at + o.left < now then r.ended = r.ended + 1
      else
        r.n = r.n + 1
        r.value = r.value + o.each * o.qty * (1 - CUT)
        local cost, known = peek(L.Q, o.key, o.qty, taken)
        r.cost = r.cost + cost
        if known < o.qty then r.unknown = r.unknown + 1 end
      end
    end
  end
  return r
end

-- charts ------------------------------------------------------------------------------------------------------------
-- bars { v, label, text (above the bar), color, tip(tooltip) }; o { max, fmt (the axis), empty (text when all is 0) }
local function column(c)
  local col = CreateFrame("Button", nil, c)
  local hl = col:CreateTexture(nil, "HIGHLIGHT"); hl:SetColorTexture(1, 1, 1, 0.07); hl:SetAllPoints()
  col.bar = col:CreateTexture(nil, "ARTWORK")
  col.cap = col:CreateTexture(nil, "ARTWORK", nil, 1) -- a lighter edge at the bar's end
  col.val = col:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  col.lab = col:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  col:SetScript("OnEnter", function(self)
    if not self.tip then return end
    GameTooltip:SetOwner(self, "ANCHOR_TOP")
    self.tip(GameTooltip)
    GameTooltip:Show()
  end)
  col:SetScript("OnLeave", function() GameTooltip:Hide() end)
  return col
end

local function setChart(c, bars, o)
  o = o or {}
  local n = #bars
  local L, T, B, R = c.L, c.T, c.B, c.R
  local pw, ph = c:GetWidth() - L - R, c:GetHeight() - T - B
  local hi, lo = o.max or 0, 0
  for _, b in ipairs(bars) do hi, lo = math.max(hi, b.v), math.min(lo, b.v) end
  local empty = true
  for _, b in ipairs(bars) do if b.v ~= 0 then empty = false end end
  if hi <= lo then hi = lo + 1 end
  local span = hi - lo
  local zero = B + ph * (-lo / span)
  local fmt = o.fmt or tostring
  c.zero:ClearAllPoints()
  c.zero:SetPoint("BOTTOMLEFT", c, "BOTTOMLEFT", L, zero); c.zero:SetPoint("BOTTOMRIGHT", c, "BOTTOMRIGHT", -R, zero)
  c.top:ClearAllPoints()
  c.top:SetPoint("BOTTOMLEFT", c, "BOTTOMLEFT", L, B + ph); c.top:SetPoint("BOTTOMRIGHT", c, "BOTTOMRIGHT", -R, B + ph)
  c.yHi:ClearAllPoints(); c.yHi:SetPoint("RIGHT", c, "BOTTOMLEFT", L - 4, B + ph)
  c.yHi:SetText(empty and "" or fmt(hi))
  c.yLo:ClearAllPoints(); c.yLo:SetPoint("RIGHT", c, "BOTTOMLEFT", L - 4, B)
  c.yLo:SetText((lo < 0 and not empty) and fmt(lo) or "")
  c.yZero:ClearAllPoints(); c.yZero:SetPoint("RIGHT", c, "BOTTOMLEFT", L - 4, zero)
  c.yZero:SetText((not empty and (lo == 0 or (zero - B > 10 and B + ph - zero > 10))) and "0" or "")
  local slot = pw / math.max(1, n)
  local bw = math.max(2, math.min(slot - (slot > 8 and 4 or 1), o.barMax or 30))
  for i = 1, math.max(n, #c.cols) do
    local col, b = c.cols[i], bars[i]
    if b then
      if not col then col = column(c); c.cols[i] = col end
      col:ClearAllPoints()
      col:SetSize(slot, ph + T)
      col:SetPoint("BOTTOMLEFT", c, "BOTTOMLEFT", L + (i - 1) * slot, B)
      local px = math.abs(b.v) / span * ph
      local rgb = b.color or o.color or GOLD
      col.bar:SetColorTexture(rgb[1], rgb[2], rgb[3], b.dim and 0.35 or 0.8)
      col.cap:SetColorTexture(math.min(1, rgb[1] + 0.3), math.min(1, rgb[2] + 0.3), math.min(1, rgb[3] + 0.3), b.dim and 0.5 or 1)
      col.bar:ClearAllPoints(); col.cap:ClearAllPoints(); col.val:ClearAllPoints(); col.lab:ClearAllPoints()
      if px < 0.5 then col.bar:Hide(); col.cap:Hide()
      else
        col.bar:SetSize(bw, px); col.cap:SetSize(bw, 1)
        if b.v >= 0 then
          col.bar:SetPoint("BOTTOM", col, "BOTTOM", 0, zero - B); col.cap:SetPoint("TOP", col.bar, "TOP")
        else
          col.bar:SetPoint("TOP", col, "BOTTOM", 0, zero - B); col.cap:SetPoint("BOTTOM", col.bar, "BOTTOM")
        end
        col.bar:Show(); col.cap:Show()
      end
      col.val:SetPoint("BOTTOM", col, "BOTTOM", 0, zero - B + (b.v > 0 and px or 0) + 2)
      col.val:SetText(b.text or "")
      col.lab:SetPoint("TOP", col, "BOTTOM", 0, -3)
      col.lab:SetWidth(n <= 16 and slot - 2 or 0); col.lab:SetWordWrap(false) -- a long name cut, not over the next
      col.lab:SetText(b.label or "")
      col.tip = b.tip
      col:Show()
    elseif col then col:Hide() end
  end
  c.empty:SetText(empty and (o.empty or "Nothing yet") or "")
end

local function newChart(parent, w, h, left)
  local c = CreateFrame("Frame", nil, parent)
  c:SetSize(w, h)
  c.L, c.T, c.B, c.R = left or 30, 14, 15, 4
  local bg = c:CreateTexture(nil, "BACKGROUND")
  bg:SetColorTexture(1, 1, 1, 0.035)
  bg:SetPoint("TOPLEFT", c, "TOPLEFT", c.L, -2); bg:SetPoint("BOTTOMRIGHT", c, "BOTTOMRIGHT", -c.R, c.B)
  c.zero = c:CreateTexture(nil, "ARTWORK", nil, 2); c.zero:SetColorTexture(1, 1, 1, 0.3); c.zero:SetHeight(1)
  c.top = c:CreateTexture(nil, "ARTWORK", nil, 1); c.top:SetColorTexture(1, 1, 1, 0.08); c.top:SetHeight(1)
  c.yHi = c:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  c.yLo = c:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  c.yZero = c:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  c.empty = c:CreateFontString(nil, "OVERLAY", "GameFontDisable")
  c.empty:SetPoint("CENTER", c, "CENTER", c.L / 2, 0)
  c.cols = {}
  c.Set = setChart
  return c
end

-- the Stats page ----------------------------------------------------------------------------------------------------
local page

-- what the page shows: the period (1 today, 7, 14 days), the profit chart (day, type, level, suffix), the small chart
-- (hour, margin, price), the list (worst or best)
local function prefs()
  local db = NS.DB and NS.DB()
  if not db then return { days = 7, mode = "hour", profit = "day" } end
  if type(db.statsView) ~= "table" then db.statsView = { days = 7, mode = "hour", profit = "day" } end
  local p = db.statsView
  if p.mode ~= "margin" and p.mode ~= "price" then p.mode = "hour" end -- "length" until 8.12.2026
  if p.profit ~= "type" and p.profit ~= "level" and p.profit ~= "suffix" then p.profit = "day" end
  return p
end

local function itemIcon(key)
  local id = key and tonumber(tostring(key):match("^(%d+)"))
  if not id then return nil, nil end
  local icon = (C_Item and C_Item.GetItemIconByID and C_Item.GetItemIconByID(id)) or (GetItemIcon and GetItemIcon(id))
  local q = C_Item and C_Item.GetItemQualityByID and C_Item.GetItemQualityByID(id)
  if not q and GetItemInfo then q = select(3, GetItemInfo(id)) end
  local qc = q and ITEM_QUALITY_COLORS and ITEM_QUALITY_COLORS[q]
  return icon, qc
end
-- for History.lua: the same money, days and icons
St.ItemIcon, St.Gold, St.Signed, St.DayStart, St.Pct = itemIcon, gold, signed, dayStart, pct

local function tipMoney(tt, text, c, sign)
  tt:AddDoubleLine(text, sign and signed(c) or gold(c), 0.85, 0.85, 0.85, 1, 1, 1)
end

local function refresh()
  if not (page and page:IsShown()) then return end
  local L = readLog()
  if not L then return end
  local p = prefs()
  local days = p.days
  local s = summaryOf(L, days)
  for d, b in pairs(page.periods) do b:SetEnabled(d ~= days) end
  for m, b in pairs(page.modes) do b:SetEnabled(m ~= p.mode) end
  for m, b in pairs(page.views) do b:SetEnabled(m ~= p.profit) end
  page.note:SetText(L.first and ("From your auction house mail, kept 14 days - since " .. date("%d %b", L.first)) or "")

  -- the four numbers
  local T = page.tiles
  T[1].value:SetText(signed(s.profit))
  local roi = s.cost > 0 and string.format("ROI %d%%", math.floor(s.profit / s.cost * 100 + 0.5)) or ""
  local perDay = days > 1 and (minus(s.profit / days) .. " a day") or ""
  T[1].sub:SetText(roi .. ((roi ~= "" and perDay ~= "") and "  ·  " or "") .. perDay)
  T[2].value:SetText(tostring(s.n))
  T[2].sub:SetText(gold(s.sold) .. ((s.S + s.E) > 0 and string.format("  ·  %d%% sold", pct(s.S, s.S + s.E)) or ""))
  T[3].value:SetText(tostring(s.nb))
  T[3].sub:SetText(gold(s.bought) .. " spent")
  T[4].value:SetText(s.wait and hoursText(s.wait) or "-")
  T[4].sub:SetText("buy to sale, the middle one")
  page.s = s

  -- profit per day (per hour today), or by item type, level range or suffix
  local bars = {}
  if p.profit ~= "day" then
    for i, g in ipairs(groups(s, L, p.profit)) do
      bars[i] = { v = g.profit, label = g.label, text = minus(g.profit), color = g.profit >= 0 and GREEN or RED,
        tip = function(tt)
          tt:AddLine(g.name, 1, 0.82, 0)
          tipMoney(tt, string.format("Sold %d, after the cut", g.n), g.sold)
          tipMoney(tt, "Deposits back", g.back)
          tipMoney(tt, "What the sold items cost", -g.cost, true)
          tipMoney(tt, "Deposits paid", -g.dep, true)
          tipMoney(tt, "Profit", g.profit, true)
          if g.E > 0 then tt:AddLine(string.format("Expired %d times", g.E), 0.9, 0.5, 0.4) end
          if g.best and g.best.profit > 0 then
            tt:AddDoubleLine("Best: " .. g.best.name, signed(g.best.profit), 0.6, 0.6, 0.6, 1, 1, 1)
          end
          if g.worst and g.worst.profit < 0 then
            tt:AddDoubleLine("Worst: " .. g.worst.name, signed(g.worst.profit), 0.6, 0.6, 0.6, 1, 1, 1)
          end
          tt:AddLine(string.format("%d different items", g.items), 0.5, 0.5, 0.5)
        end }
    end
    page.chart:Set(bars, { fmt = minus, empty = "No sales in this period yet" })
    page.chartTitle:SetText(p.profit == "type" and "Profit by item type" or p.profit == "level" and "Profit by level range"
      or "Profit by suffix")
  end
  for i, col in ipairs(p.profit == "day" and s.cols or {}) do
    bars[i] = { v = col.profit, label = col.label, color = col.profit >= 0 and GREEN or RED, tip = function(tt)
      tt:AddLine(col.name, 1, 0.82, 0)
      tipMoney(tt, string.format("Sold %d, after the cut", col.n), col.sold)
      tipMoney(tt, "Deposits back", col.back)
      tipMoney(tt, "What the sold items cost", -col.cost, true)
      tipMoney(tt, "Deposits paid", -col.dep, true)
      tipMoney(tt, "Profit", col.profit, true)
      tt:AddLine(" ")
      tt:AddDoubleLine(string.format("Bought %d", col.nb), gold(col.bought), 0.6, 0.6, 0.6, 0.8, 0.8, 0.8)
      tt:AddLine("(a purchase counts when it sells)", 0.5, 0.5, 0.5)
    end }
  end
  if p.profit == "day" then
    page.chart:Set(bars, { fmt = minus, empty = "No sales in this period yet" })
    page.chartTitle:SetText(days == 1 and "Profit per hour, today" or "Profit per day")
  end

  -- the small chart
  local small, o = {}, { max = 100, fmt = function(v) return math.floor(v + 0.5) .. "%" end, empty = "Nothing ended in this period yet" }
  local function share(g, text, what)
    local n, sold = g and g[1] or 0, g and g[2] or 0
    return { v = n > 0 and sold / n * 100 or 0, text = n > 0 and (pct(sold, n) .. "%") or "", label = text, dim = n < 10,
      tip = function(tt)
        tt:AddLine(what, 1, 0.82, 0)
        tt:AddLine(string.format("%d ended: %d sold, %d expired (%d%% sold)", n, sold, n - sold, pct(sold, n)), 1, 1, 1)
        if n < 10 then tt:AddLine("Few auctions yet: a rough figure.", 0.6, 0.6, 0.6) end
      end }
  end
  if p.mode == "margin" then
    page.smallTitle:SetText("Margin, % of cost")
    for i, m in ipairs(MARGIN) do
      local g = s.margin[i]
      small[i] = { v = s.mn > 0 and g[1] / s.mn * 100 or 0, text = g[1] > 0 and (pct(g[1], s.mn) .. "%") or "",
        label = m[1], color = i == 1 and RED or GOLD,
        tip = function(tt)
          tt:AddLine(m[2], 1, 0.82, 0)
          tt:AddLine(string.format("%d sold (%d%% of the sales with a known cost)", g[1], pct(g[1], s.mn)), 1, 1, 1)
          tipMoney(tt, "Profit, before deposits", g[2], true)
        end }
    end
    o = { fmt = o.fmt, empty = "No sales of bought items in this period yet" }
  elseif p.mode == "price" then
    page.smallTitle:SetText("Sold by price")
    small[1] = share(s.byBin.under, "cheapest", "Posted at or under the cheapest other auction")
    small[2] = share(s.byBin.over, "above", "Posted above the cheapest other auction")
    small[3] = share(s.byBin.none, "alone", "Posted with no other auction of it")
  else
    page.smallTitle:SetText("Sales by hour")
    local most = 0
    for h = 0, 23 do most = math.max(most, s.hours[h] or 0) end
    for h = 0, 23 do
      local v = s.hours[h] or 0
      small[#small + 1] = { v = v, label = h % 3 == 0 and tostring(h) or nil, color = v == most and v > 0 and GREEN or GOLD,
        tip = function(tt)
          tt:AddLine(string.format("%02d:00 - %02d:00", h, (h + 1) % 24), 1, 0.82, 0)
          tt:AddLine(string.format("%d sold (%d%% of the period's sales)", v, pct(v, s.n)), 1, 1, 1)
        end }
    end
    o = { fmt = tostring, empty = "No sales in this period yet" }
  end
  page.small:Set(small, o)

  -- the best (or worst) items
  local list = {}
  for _, it in pairs(s.items) do
    if p.worst then
      if (it.E > 0 or it.n > 0) and it.profit < 0 then list[#list + 1] = it end
    elseif it.n > 0 then list[#list + 1] = it end
  end
  table.sort(list, function(a, b)
    if a.profit ~= b.profit then
      if p.worst then return a.profit < b.profit end
      return a.profit > b.profit
    end
    return a.name < b.name
  end)
  page.listTitle:SetText(p.worst and "Worst items" or "Best items")
  page.listToggle:SetText(p.worst and "Best" or "Worst")
  for i, row in ipairs(page.rows) do
    local it = list[i]
    row.it = it
    if it then
      local icon, qc = itemIcon(it.key)
      row.icon:SetTexture(icon or "Interface\\Icons\\INV_Misc_QuestionMark")
      row.name:SetText(it.name)
      if qc then row.name:SetTextColor(qc.r, qc.g, qc.b) else row.name:SetTextColor(1, 1, 1) end
      row.n:SetText(it.n > 0 and (it.n .. " sold") or (it.E .. " exp."))
      row.profit:SetText(signed(it.profit))
      row:Show()
    else row:Hide() end
  end
  page.listEmpty:SetText(#list == 0 and (p.worst and "Nothing at a loss" or "No sales in this period yet") or "")
end
St.Refresh = refresh

local function smallButton(parent, text, width, onClick)
  local b = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
  b:SetSize(width, 18); b:SetText(text)
  b:SetNormalFontObject(GameFontNormalSmall); b:SetHighlightFontObject(GameFontHighlightSmall)
  b:SetDisabledFontObject(GameFontDisableSmall)
  b:SetScript("OnClick", onClick)
  return b
end

local function hoverTip(f, fill)
  f:EnableMouse(true)
  f:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_TOP")
    fill(GameTooltip)
    GameTooltip:Show()
  end)
  f:SetScript("OnLeave", function() GameTooltip:Hide() end)
end

-- a tooltip on a button, also while it is grey (the view shown)
local function tipOn(b, text)
  b:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_TOP")
    GameTooltip:AddLine(text, 1, 1, 1, true)
    GameTooltip:Show()
  end)
  b:SetScript("OnLeave", function() GameTooltip:Hide() end)
  if b.SetMotionScriptsWhileDisabled then b:SetMotionScriptsWhileDisabled(true) end
end

local function build(win)
  page = CreateFrame("Frame", nil, win)
  page:SetAllPoints(win.body or win)
  page:Hide()

  -- the period
  page.periods = {}
  local x = 8
  for _, pd in ipairs({ { 1, "Today", 60 }, { 7, "7 days", 60 }, { 14, "14 days", 64 } }) do
    local b = CreateFrame("Button", nil, page, "UIPanelButtonTemplate")
    b:SetSize(pd[3], 22); b:SetPoint("TOPLEFT", x, -30); b:SetText(pd[2])
    b:SetScript("OnClick", function() prefs().days = pd[1]; refresh() end)
    page.periods[pd[1]] = b
    x = x + pd[3] + 4
  end
  page.note = page:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  page.note:SetPoint("TOPRIGHT", page, "TOPRIGHT", -12, -36)

  -- the four numbers
  local defs = {
    { "Profit", GREEN, function(tt)
      local s = page.s
      if not s then return end
      tt:AddLine("Profit", 1, 0.82, 0)
      tt:AddLine("Counted when an item sells: what it brought, less what it cost when bought, less the deposits.", 1, 1, 1, true)
      tipMoney(tt, "Sold, after the 5% cut", s.sold)
      tipMoney(tt, "Deposits back", s.back)
      tipMoney(tt, "What the sold items cost", -s.cost, true)
      tipMoney(tt, "Deposits paid", -s.dep, true)
      tipMoney(tt, "Profit", s.profit, true)
      if s.free > 0 then
        tt:AddLine(string.format("%d of the sales had no purchase in the log (looted, made, or bought before it): no cost counted.",
          s.free), 0.6, 0.6, 0.6, true)
      end
    end },
    { "Sold", GOLD, function(tt)
      tt:AddLine("Sold", 1, 0.82, 0)
      tt:AddLine("Auctions sold and what they brought after the auction house's cut. % sold: of the auctions that ended "
        .. "in the period, the share that sold (the rest expired).", 1, 1, 1, true)
    end },
    { "Bought", BLUE, function(tt)
      tt:AddLine("Bought", 1, 0.82, 0)
      tt:AddLine("What you bought at the auction house in the period. It counts in the profit when it sells.", 1, 1, 1, true)
    end },
    { "Time to sell", GREY, function(tt)
      tt:AddLine("Time to sell", 1, 0.82, 0)
      tt:AddLine("From buying an item to selling it, for the items sold in the period: half sold faster, half slower.",
        1, 1, 1, true)
    end },
  }
  page.tiles = {}
  local tw = 141
  for i, d in ipairs(defs) do
    local t = CreateFrame("Frame", nil, page)
    t:SetSize(tw, 50); t:SetPoint("TOPLEFT", 8 + (i - 1) * (tw + 6), -58)
    local bg = t:CreateTexture(nil, "BACKGROUND"); bg:SetColorTexture(1, 1, 1, 0.045); bg:SetAllPoints()
    local edge = t:CreateTexture(nil, "BORDER"); edge:SetColorTexture(d[2][1], d[2][2], d[2][3], 0.9)
    edge:SetPoint("TOPLEFT"); edge:SetPoint("BOTTOMLEFT"); edge:SetWidth(2)
    t.title = t:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall"); t.title:SetPoint("TOPLEFT", 9, -5)
    t.title:SetText(d[1])
    t.value = t:CreateFontString(nil, "OVERLAY", "GameFontHighlightLarge"); t.value:SetPoint("TOPLEFT", 9, -18)
    t.sub = t:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall"); t.sub:SetPoint("BOTTOMLEFT", 9, 5)
    t.sub:SetWidth(tw - 14); t.sub:SetJustifyH("LEFT"); t.sub:SetWordWrap(false)
    hoverTip(t, d[3])
    page.tiles[i] = t
  end

  -- profit per day
  page.chartTitle = page:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  page.chartTitle:SetPoint("TOPLEFT", 10, -116)
  page.views = {}
  local viewTips = {
    day = "Profit per day (per hour for Today).",
    type = "Profit by the kind of item: cloth, leather, rings, 1h ... The ones nearest 0 go together when there are many.",
    level = "Profit by the items' required level.",
    suffix = "Profit by suffix (of the Bear ...). The ones nearest 0 go together when there are many.",
  }
  local views = { { "day", "Day" }, { "type", "Type" }, { "level", "Level" }, { "suffix", "Suffix" } }
  for i, m in ipairs(views) do
    local b = smallButton(page, m[2], 48, function() prefs().profit = m[1]; refresh() end)
    b:SetPoint("TOPRIGHT", page, "TOPRIGHT", -8 - (#views - i) * 50, -114)
    tipOn(b, viewTips[m[1]])
    page.views[m[1]] = b
  end
  page.chart = newChart(page, 584, 128, 40)
  page.chart:SetPoint("TOPLEFT", 8, -132)

  -- the small chart: when things sell, the margin of the sales, and how much sells by price
  page.smallTitle = page:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  page.smallTitle:SetPoint("TOPLEFT", 10, -270)
  page.modes = {}
  local modeTips = {
    hour = "When your auctions sold, by the hour of the day (from the mail: an hour before the gold came).",
    margin = "How much the sales of bought items made over what they cost, after the cut: the share of the sales in "
      .. "each step. Loss: sold for less than it cost.",
    price = "The share of your auctions that sold, by their price against the cheapest other auction when posted.",
  }
  for i, m in ipairs({ { "hour", "Hour" }, { "margin", "Margin" }, { "price", "Price" } }) do
    local b = smallButton(page, m[2], 48, function() prefs().mode = m[1]; refresh() end)
    b:SetPoint("TOPLEFT", 148 + (i - 1) * 50, -268)
    tipOn(b, modeTips[m[1]])
    page.modes[m[1]] = b
  end
  page.small = newChart(page, 288, 140, 30)
  page.small:SetPoint("TOPLEFT", 8, -290)

  -- the best (or worst) items of the period
  page.listTitle = page:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  page.listTitle:SetPoint("TOPLEFT", 308, -270)
  page.listToggle = smallButton(page, "Worst", 56, function()
    local p = prefs()
    p.worst = not p.worst or nil
    refresh()
  end)
  page.listToggle:SetPoint("TOPRIGHT", page, "TOPRIGHT", -8, -268)
  page.rows = {}
  for i = 1, LIST_ROWS do
    local row = CreateFrame("Button", nil, page)
    row:SetSize(288, 19); row:SetPoint("TOPLEFT", 304, -292 - (i - 1) * 20)
    if i % 2 == 0 then
      local z = row:CreateTexture(nil, "BACKGROUND"); z:SetColorTexture(1, 1, 1, 0.03); z:SetAllPoints()
    end
    local hl = row:CreateTexture(nil, "HIGHLIGHT"); hl:SetColorTexture(1, 1, 1, 0.08); hl:SetAllPoints()
    row.icon = row:CreateTexture(nil, "ARTWORK"); row.icon:SetSize(16, 16); row.icon:SetPoint("LEFT", 3, 0)
    row.name = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    row.name:SetPoint("LEFT", 24, 0); row.name:SetWidth(156); row.name:SetJustifyH("LEFT"); row.name:SetWordWrap(false)
    row.n = row:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    row.n:SetPoint("RIGHT", -66, 0); row.n:SetWidth(46); row.n:SetJustifyH("RIGHT")
    row.profit = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    row.profit:SetPoint("RIGHT", -4, 0); row.profit:SetWidth(60); row.profit:SetJustifyH("RIGHT")
    row:SetScript("OnEnter", function(self)
      local it = self.it
      if not it then return end
      GameTooltip:SetOwner(self, "ANCHOR_LEFT")
      GameTooltip:AddLine(it.name, 1, 0.82, 0)
      tipMoney(GameTooltip, string.format("Sold %d, after the cut", it.n), it.sold)
      if it.n > 0 then tipMoney(GameTooltip, "  each", it.sold / it.n) end
      tipMoney(GameTooltip, "Deposits back", it.back)
      tipMoney(GameTooltip, "What it cost", -it.cost, true)
      tipMoney(GameTooltip, "Deposits paid", -it.dep, true)
      tipMoney(GameTooltip, "Profit", it.profit, true)
      if it.E > 0 then GameTooltip:AddLine(string.format("Expired %d times", it.E), 0.9, 0.5, 0.4) end
      GameTooltip:Show()
    end)
    row:SetScript("OnLeave", function() GameTooltip:Hide() end)
    page.rows[i] = row
  end
  page.listEmpty = page:CreateFontString(nil, "OVERLAY", "GameFontDisable")
  page.listEmpty:SetPoint("TOP", page, "TOPLEFT", 448, -340)

  local acc = 0
  page:SetScript("OnUpdate", function(_, el)
    acc = acc + el
    if acc >= 5 then acc = 0; refresh() end
  end)
  page:SetScript("OnShow", function() acc = 0; refresh() end)
end

function St.Show(win, show)
  if not page then
    if not show then return end
    build(win)
  end
  if show then page:Show() else page:Hide() end
end

-- the status bar ----------------------------------------------------------------------------------------------------
local bar
local function updateBar()
  if not bar then return end
  local ok, r = pcall(St.Now)
  if not ok then
    bar.left:SetText("|cffff5a4aStats: " .. tostring(r) .. "|r"); bar.mid:SetText(""); bar.right:SetText("")
    return
  end
  local L = r and readLog()
  local today = L and summaryOf(L, 1)
  local dot = "  |cff6a6050·|r  "
  if not r then
    bar.left:SetText(""); bar.mid:SetText("")
  elseif r.none then
    bar.left:SetText("|cff9d9d9dOpen the auction house once to read your auctions.|r"); bar.mid:SetText("")
  else
    bar.left:SetText(label("Active") .. " " .. r.n .. dot .. label("Cost") .. " " .. gold(r.cost) .. dot
      .. label("Value") .. " " .. gold(r.value))
    bar.mid:SetText(label("Sold") .. " " .. r.sold .. dot .. label("Incoming") .. " " .. gold(r.incoming))
  end
  bar.right:SetText(today and (label("Today") .. " " .. signed(today.profit)) or "")
  bar.r, bar.today = r, today
end
St.UpdateBar = updateBar

function St.BuildBar(win)
  if bar then return end
  bar = CreateFrame("Button", nil, win)
  bar:SetPoint("BOTTOMLEFT", win, "BOTTOMLEFT", 0, 0); bar:SetPoint("BOTTOMRIGHT", win, "BOTTOMRIGHT", 0, 0)
  bar:SetHeight(BAR_H)
  local bg = bar:CreateTexture(nil, "BACKGROUND", nil, 1); bg:SetColorTexture(0.12, 0.105, 0.08, 1); bg:SetAllPoints()
  local line = bar:CreateTexture(nil, "BORDER"); line:SetColorTexture(0.45, 0.38, 0.2, 0.9); line:SetHeight(1)
  line:SetPoint("TOPLEFT"); line:SetPoint("TOPRIGHT")
  local hl = bar:CreateTexture(nil, "HIGHLIGHT"); hl:SetColorTexture(1, 1, 1, 0.04); hl:SetAllPoints()
  bar.left = bar:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall"); bar.left:SetPoint("LEFT", 9, 0)
  bar.mid = bar:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall"); bar.mid:SetPoint("LEFT", bar.left, "RIGHT", 22, 0)
  bar.right = bar:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall"); bar.right:SetPoint("RIGHT", -9, 0)
  bar:SetScript("OnClick", function() if NS.ShowView then NS.ShowView("stats") end end)
  -- (dragging the bar moves the window, as dragging the window does)
  bar:RegisterForDrag("LeftButton")
  bar:SetScript("OnDragStart", function() win:StartMoving() end)
  bar:SetScript("OnDragStop", function()
    local stop = win:GetScript("OnDragStop")
    if stop then stop(win) else win:StopMovingOrSizing() end
  end)
  bar:SetScript("OnEnter", function(self)
    local r, td = self.r, self.today
    GameTooltip:SetOwner(self, "ANCHOR_TOP")
    GameTooltip:AddLine("Your auctions", 1, 0.82, 0)
    if r and not r.none then
      GameTooltip:AddLine("As read at the auction house at " .. date("%H:%M", r.at) .. ", less what the mail has told since.",
        0.7, 0.7, 0.7, true)
      GameTooltip:AddDoubleLine("Active auctions", tostring(r.n), 1, 1, 1, 1, 1, 1)
      tipMoney(GameTooltip, "  bought for", r.cost)
      tipMoney(GameTooltip, "  bring if all sell (after the 5% cut)", r.value)
      tipMoney(GameTooltip, "  profit if all sell", r.value - r.cost, true)
      if r.unknown > 0 then
        GameTooltip:AddLine(string.format("  %d with no purchase in the log (looted, made, or bought over 14 days ago): "
          .. "no cost counted.", r.unknown), 0.6, 0.6, 0.6, true)
      end
      GameTooltip:AddDoubleLine("Sold, gold on its way", r.sold .. "  " .. gold(r.incoming), 1, 1, 1, 1, 1, 1)
      GameTooltip:AddLine("  (after the cut, with the deposit back; until the mail is taken)", 0.6, 0.6, 0.6)
      if r.ended > 0 then
        GameTooltip:AddLine(string.format("%d ran out since: sold or expired - the mailbox will tell.", r.ended), 0.6, 0.6, 0.6, true)
      end
    elseif r and r.none then
      GameTooltip:AddLine("Not read yet: open the auction house.", 1, 1, 1)
    end
    if td then GameTooltip:AddDoubleLine("Profit today", signed(td.profit), 1, 1, 1, 1, 1, 1) end
    GameTooltip:AddLine("Click: the Stats page.", 0.5, 0.5, 0.5)
    GameTooltip:Show()
  end)
  bar:SetScript("OnLeave", function() GameTooltip:Hide() end)
  local acc = 2
  bar:SetScript("OnUpdate", function(_, el)
    acc = acc + el
    if acc >= 2 then acc = 0; updateBar() end
  end)
  bar:SetScript("OnShow", function() acc = 2 end)
end

local ADDON, NS = ...

-- How fast an auction goes on the market (AHDealsMarket in Market.lua, made by tools/market.py from the archived scans,
-- scaled to our own sales): the rate per hour at its price against the cheapest other auction of the item - the item's
-- own when it was seen long enough, else its segment (the role of its suffix x kind x 10 levels, or wider).
-- nil without Market.lua: AHDeals then uses the curve of our own posts (sellCurve).
local LIMITS = { 1.0001, 1.05, 1.25 }
function NS.MarketRate(key, item, ratio)
  local M = AHDealsMarket
  if type(M) ~= "table" or type(M.seg) ~= "table" then return nil end
  local rate, how = key and type(M.item) == "table" and M.item[key], "item"
  if not rate then
    if not item then return nil end
    local sfx = item.sfx
    local role = not sfx and "no suffix" or (sfx:match("Protection$") and "resist") or (M.role and M.role[sfx]) or "other"
    local kind = item.kind or "?"
    local band = NS.LevelBand and NS.LevelBand(item.level) or "?" -- (the level bands all share)
    rate = M.seg[role .. "|" .. kind .. "|" .. band] or M.seg[role .. "|" .. kind] or M.seg[role] or M.seg["*"]
    how = "its segment"
  end
  if not rate then return nil end
  local i = (not ratio or ratio <= LIMITS[1]) and 1 or ratio <= LIMITS[2] and 2 or ratio <= LIMITS[3] and 3 or 4
  return rate * (M.pos and M.pos[i] or 1), how
end

-- What a post of `hours` costs as a share of the vendor price: the median of our own posts (deposit / vendor price each),
-- nil with fewer than 5 of them. vendorOf(key) = the vendor price.
local depCache
function NS.DepositFactor(log, vendorOf, hours)
  -- (the log, its length and its last entry: at its cap the length stays the same - 5.12.2026: the first factor of a
  -- session was kept all of it)
  if depCache and depCache.log == log and depCache.n == #log and depCache.last == log[#log] and depCache.h == hours then
    return depCache.f
  end
  local r = {}
  for i = #log, math.max(1, #log - 600), -1 do
    local e = log[i]
    if e[1] == "P" and e[3] and tonumber(e[8]) and e[8] > 0 and tonumber(e[7]) == hours then
      local v = vendorOf(e[3])
      if v and v > 0 then r[#r + 1] = e[8] / v / math.max(1, tonumber(e[5]) or 1) end
    end
  end
  table.sort(r)
  local f = #r >= 5 and r[math.floor((#r + 1) / 2)] or nil
  depCache = { log = log, n = #log, last = log[#log], h = hours, f = f }
  return f
end

-- The market's usual cheapest price of an item (AHDealsMarket.fair: the median of its lowest price over the scans of the
-- last 7 days it was in, 5 and more) - nil when not known
function NS.MarketFair(key)
  local M = AHDealsMarket
  return key and type(M) == "table" and type(M.fair) == "table" and M.fair[key] or nil
end

local ADDON, NS = ...

-- 10.12.2026 (the private PLAN.md, "Planen efter två agentomgångar", step 2). Two things, both by the item key:
--
-- 1. No more of a key we cannot sell (NS.BuyBlocked): with HELD_FAILED_MAX or more units of it held - out at the
--    auction house or back from it, not sold - that have each run out at least once, nothing more of it is bought.
--    (3-8.12: 19 of 2,044 purchases were made like that; they netted 0.21 g each against 1.04 g with none held.)
--    The units are read from the trade log (NS.Held): a purchase adds one, a post sends one out (one that came back
--    first), a run-out mail brings the one longest out back with a failure more, a sale takes one away (the one at
--    that price, else the one longest out).
--
-- 2. The shadow log (db.shadowLog, the last SHADOW_KEEP lines - tools/ahdata.py keeps them, table slog): what a buy
--    rule that follows how the key sells would have said, next to what today's rule said. It decides nothing.
--      factor = clamp(0.52 + 0.55 x share, 0.50, 0.92) - 0.08 from 4 g - 0.05 when the value is not "high"
--               - 0.10 x units held / max(1, its sales a day / 2)
--      share  = (sold + 2) / (sold + ran out near its sold price + 4), the last 7 days (AHDealsPrices.k7)
--      buy when 0.95 x value x factor - price >= max(Min profit, SHADOW_X x price)
--    A line: "time|R or A|auctionID|key|price|value|sure|time left|k7|held/failed|cheaper than the value/all|
--    factor %|today|shadow"
--      R  a row of the search list not looked up: turned down by Min ROI (today 0; only when the shadow rule would
--         buy), by the block above (today b) or as a key that seldom sells (today s, 3. below); auctionID 0, no time
--         left, no counts
--      A  a key of a look-up whose cheapest auction leaves Min profit: today 1 (a deal), 0 (not), b (blocked) or s
--         (a deal but for 3. below)
--    k7 is the price list's "sold/ran out near its price/ran out/sold, any age/hours listed" as it was then, so any
--    other rule (sold per hour listed) can be tried on the same lines afterwards. Each row and auction once a session.
--
-- 3. A purchase must pay for the time it takes (NS.SlowProfit, 12.12.2026 - the owner: "remove the slow posts, so that
--    we can buy the ones that sell fast instead", and of a threshold of 10 s or 15 s: "arbitrary numbers to me - there
--    ought to be a model for it"). The model, each number measured on our own log of 8-12.12:
--      a second of play earns TIME_GOLD: 5,500-6,200 g of profit in 21 hours of sessions, 0.07 g
--      a purchase takes BUY_SEC 2.5 s of it, a post POST_SEC 2 s with its mail
--      share  = (sold + 1) / (sold + ran out + 3), the key's last 7 days (AHDealsPrices.k7, its 1st and 3rd number)
--      posts  = 1 / clamp(SHARE_Q0 + SHARE_Q1 x share, 0.50, 0.92): the posts a unit of the key takes, 1.8 at a share
--               under 15 %, 1.1 at 55 % and over (3,487 units)
--      kept   = clamp(SHARE_R0 + SHARE_R1 x share, 0.45, 1.15): the profit made of the profit planned - half of it
--               at a share under 15 %, all of it at 50 %
--      buy when the profit x kept >= TIME_GOLD x (BUY_SEC + POST_SEC x posts), and Min profit as before
--    That is 28 s at a share of 80 %, 36 s at 50 %, 47 s at 33 % (and a key with no auctions), 61 s at 20 %, 78 s at
--    10 %. Units under it earned 0.04-0.07 g a second of our time, units of fast keys 0.10-0.13. Replayed on the
--    units of 8-11.12: a quarter of the purchases, 530 g a week of 7,300, 2.5 hours a week - 213 g an hour, under the
--    252 an hour of play earns. Only keys with a suffix (the price list has the 7 days of no other). What it turns
--    down is in the shadow log as today "s". (The same day's first rule: 10 s / share.)

local HELD_FAILED_MAX = 2 -- units of the key that ran out, from which nothing more of it is bought
local HELD_DAYS = 7 -- a unit nothing was heard of for so long is not held any more (sold, vendored, sent away)
-- 15.12.2026 (the owner: "which ones to be careful with buying again"): a unit we bought here and sold to a vendor
-- blocks its key for VENDOR_BLOCK_DAYS from that sale (none are bought to be vendored in practice - every one is a
-- flip that failed). Loot and units not bought here do not count. Lifted early when the key's 7 days, all of them
-- after the sale, show it selling again: VENDOR_LIFT_SOLD sales or more and no fewer than ran out near its price.
local VENDOR_BLOCK_DAYS, VENDOR_LIFT_SOLD = 14, 3
local SHADOW_KEEP, SHADOW_X = 8000, 0.25
local MAIL_DAYS = 30 * 86400 -- a mail runs out 30 days after it was sent

-- our units of each key -------------------------------------------------------------------------------------------
local held = { n = -1 } -- { n, last, at, map = { key = { held, failed } } }

local function build(L)
  local now = time()
  local units, xs, vend = {}, {}, {} -- vend: key = the last sale to a vendor of a unit we bought; xs: the sales seen at the auction house (X) not met by their mail (S) yet
  for i = 1, #L do
    local e = L[i]
    local kind, t, k = e[1], tonumber(e[2]) or 0, e[3]
    if k then
      local U = units[k]
      if not U then U = {}; units[k] = U end
      local q = math.max(1, tonumber(e[5]) or 1)
      if kind == "B" then
        for _ = 1, q do U[#U + 1] = { f = 0, s = 0, t = t, b = true } end -- s: 0 not posted yet, 1 out, 2 back
      elseif kind == "P" then
        local price = tonumber(e[6]) or 0
        for _ = 1, q do
          local u
          for j = 1, #U do if U[j].s == 2 then u = U[j]; break end end
          if not u then for j = 1, #U do if U[j].s == 0 then u = U[j]; break end end end
          if not u then u = { f = 0 }; U[#U + 1] = u end -- (one we did not buy here)
          u.s, u.t, u.p = 1, t, price
        end
      elseif kind == "E" then
        for _ = 1, q do
          local u
          for j = 1, #U do if U[j].s == 1 and (not u or U[j].t < u.t) then u = U[j] end end
          if u then u.s, u.f, u.t = 2, u.f + 1, t end
        end
      elseif kind == "V" then -- sold to a vendor (14.12.2026): one in the bags - back from the AH first, the oldest
        for _ = 1, q do
          local at
          for want = 2, 0, -2 do
            for j = 1, #U do
              if U[j].s == want and (not at or (U[j].t or 0) < (U[at].t or 0)) then at = j end
            end
            if at then break end
          end
          if at then
            if U[at].b then vend[k] = math.max(vend[k] or 0, t) end -- (one we bought: blocks the key)
            table.remove(U, at)
          end
        end
      elseif kind == "X" or kind == "S" then
        local skip = false
        if kind == "X" then
          local x = xs[k]
          if not x then x = {}; xs[k] = x end
          x[#x + 1] = t
        else -- the mail of a sale already seen: sent an hour after it
          local m = tonumber(e[9]) or 0
          local ev, x = m > 0 and m - MAIL_DAYS or t, xs[k]
          if x then
            for j = 1, #x do
              if math.abs(ev - x[j]) <= 7200 then table.remove(x, j); skip = true; break end
            end
          end
        end
        if not skip then
          local price = tonumber(e[6]) or 0
          for _ = 1, q do
            local at
            for want = 1, 0, -1 do -- one out; else one we thought was back, or not posted
              for j = 1, #U do
                local u = U[j]
                if (want == 1) == (u.s == 1) then
                  if want == 1 and price > 0 and u.p and math.abs(u.p - price) <= 1 then at = j; break end
                  if not at or (u.t or 0) < (U[at].t or 0) then at = j end
                end
              end
              if at then break end
            end
            if at then table.remove(U, at) end
          end
        end
      end
    end
  end
  local map, cut = {}, now - HELD_DAYS * 86400
  for k, U in pairs(units) do
    local n, failed, bags = 0, 0, 0 -- bags: bought by us, not out on the auction house
    for j = 1, #U do
      if (U[j].t or 0) >= cut then
        n = n + 1
        if U[j].f >= 1 then failed = failed + 1 end
        if U[j].b and U[j].s ~= 1 then bags = bags + 1 end
      end
    end
    if n > 0 then map[k] = { n, failed, nil, bags } end
  end
  local vcut = now - VENDOR_BLOCK_DAYS * 86400
  for k, t in pairs(vend) do
    if t >= vcut then
      map[k] = map[k] or { 0, 0 }
      map[k][3] = t
    end
  end
  return map
end

-- the units of a key we bought here that are in the bags by the log, read afresh (Vendor.lua: what it may sell)
function NS.HeldBags(key)
  local db = NS.DB and NS.DB()
  local L = db and type(db.log) == "table" and NS.RealmKey and db.log[NS.RealmKey()]
  if type(L) ~= "table" or not key then return 0 end
  local n = #L
  if not held.map or held.n ~= n or held.last ~= L[n] then held = { n = n, last = L[n], at = GetTime(), map = build(L) } end
  local h = held.map[key]
  return h and h[4] or 0
end

-- the units of a key we hold, and how many of them ran out at least once (read again when the log has grown, every
-- 30 s at most: the sweep asks for every row)
function NS.Held(key)
  local db = NS.DB and NS.DB()
  local L = db and type(db.log) == "table" and NS.RealmKey and db.log[NS.RealmKey()]
  if type(L) ~= "table" or not key then return 0, 0 end
  local n = #L
  if not held.map or ((held.n ~= n or held.last ~= L[n]) and GetTime() - (held.at or -99) >= 30) then
    held = { n = n, last = L[n], at = GetTime(), map = build(L) }
  end
  local h = held.map[key]
  if not h then return 0, 0 end
  return h[1], h[2], h[3]
end

-- when a unit of the key we bought was last sold to a vendor (nil: not in VENDOR_BLOCK_DAYS, or it sells again)
function NS.Vendored(key)
  local _, _, vt = NS.Held(key)
  if not vt then return nil end
  if time() - vt >= 7 * 86400 then -- the key's 7 days all after the sale
    local sold, near = NS.Key7(key)
    if sold >= VENDOR_LIFT_SOLD and sold >= near then return nil end
  end
  return vt
end

function NS.BuyBlocked(key)
  if not key then return false end
  local _, failed = NS.Held(key)
  return failed >= HELD_FAILED_MAX or NS.Vendored(key) ~= nil
end

-- the shadow rule ---------------------------------------------------------------------------------------------------
-- the key's last 7 days in the market (the private pricing.py, key7): sold, ran out near its sold price, ran out -
-- those three of the auctions whose whole time has passed - sold of any age, hours listed; the text itself
local function key7(key)
  local P = AHDealsPrices
  local s = P and type(P.k7) == "table" and P.k7[key]
  if type(s) ~= "string" then return 0, 0, 0, 0, 0, "" end
  local a, b, c, d, e = s:match("^(%d+)|(%d+)|(%d+)|(%d+)|(%d+)")
  return tonumber(a) or 0, tonumber(b) or 0, tonumber(c) or 0, tonumber(d) or 0, tonumber(e) or 0, (s:gsub("|", "/"))
end
NS.Key7 = key7

-- factor, the key's 7 days as text, units held, of them failed
local function factor(key, v, conf)
  local sold, near, _, soldAll, _, text = key7(key)
  local n, failed = NS.Held(key)
  local share = (sold + 2) / (sold + near + 4)
  local f = math.min(0.92, math.max(0.50, 0.52 + 0.55 * share))
  if v >= 40000 then f = f - 0.08 end
  if conf ~= "high" then f = f - 0.05 end
  f = f - 0.10 * n / math.max(1, soldAll / 7 / 2)
  return f, text, n, failed
end
NS.ShadowFactor = factor

local seenRow, seenAuc, nSeen = {}, {}, 0
local function line(s)
  local db = NS.DB and NS.DB()
  if type(db) ~= "table" then return end
  if type(db.shadowLog) ~= "table" then db.shadowLog = {} end
  local L = db.shadowLog
  L[#L + 1] = s
  if #L > SHADOW_KEEP + 500 then
    local drop = #L - SHADOW_KEEP
    for i = 1, #L - drop do L[i] = L[i + drop] end
    for i = #L, #L - drop + 1, -1 do L[i] = nil end
  end
  nSeen = nSeen + 1
  if nSeen > 20000 then seenRow, seenAuc, nSeen = {}, {}, 0 end
end
local function on() -- only with the price list's 7 days: the shared list (Base.lua) has none
  local P = AHDealsPrices
  return P and type(P.k7) == "table"
end

-- what a purchase of the key must leave at least: Min profit, or what the time it takes earns elsewhere (3. above);
-- and that share (nil: not judged - no suffix, or no price list with the 7 days)
-- (NS.SlowNeed: what the rule asks, always - for the shadow log; NS.SlowProfit: that only when PRM.SLOW_ON is 1, else
-- Min profit. 12.12.2026: off, shadow only, until the simulator - tools - has tried it against today's rules)
function NS.SlowProfit(key, minProfit)
  if not (NS.P and NS.P.SLOW_ON == 1) then return minProfit or 0, nil end
  return NS.SlowNeed(key, minProfit)
end
function NS.SlowNeed(key, minProfit)
  minProfit = minProfit or 0
  if not (key and on() and tostring(key):find("::[1-9]")) then return minProfit, nil end
  local P = NS.P
  if not (P and P.TIME_GOLD) then return minProfit, nil end
  local sold, _, ran = key7(key)
  local share = (sold + 1) / (sold + ran + 3)
  local posts = 1 / math.min(0.92, math.max(0.50, P.SHARE_Q0 + P.SHARE_Q1 * share))
  local kept = math.min(1.15, math.max(0.45, P.SHARE_R0 + P.SHARE_R1 * share))
  return math.max(minProfit, P.TIME_GOLD * (P.BUY_SEC + P.POST_SEC * posts) / kept), share
end

-- a row of the search list not looked up; today: "0" Min ROI, "b" the block, "s" a key that seldom sells (turned
-- down), "S" one the rule would turn down while it is off (looked up all the same)
function NS.ShadowRow(key, price, v, conf, minProfit, today)
  if not (key and price and v and price > 0 and on()) then return end
  local id = key .. "@" .. price
  if seenRow[id] then return end
  local f, text, n, failed = factor(key, v, conf)
  local yes = 0.95 * v * f - price >= math.max(minProfit or 0, SHADOW_X * price)
  if today == "0" and not yes then return end
  seenRow[id] = true
  line(string.format("%d|R|0|%s|%.0f|%.0f|%s||%s|%d/%d||%.0f|%s|%d", time(), key, price, v, tostring(conf or "?"):sub(1, 1), text,
    n, failed, 100 * f, today, yes and 1 or 0))
end

-- a key of a look-up: all = its auctions, the cheapest first ({ id, unit, left })
function NS.ShadowAuction(key, all, v, conf, minProfit, today)
  local a = all and all[1]
  if not (key and a and a.id and v and on()) or seenAuc[a.id] then return end
  local price = a.unit
  if not price or price <= 0 or 0.95 * v - price < (minProfit or 0) then return end
  seenAuc[a.id] = true
  local f, text, n, failed = factor(key, v, conf)
  local under = 0
  for i = 2, #all do if all[i].unit < v then under = under + 1 end end
  line(string.format("%d|A|%s|%s|%.0f|%.0f|%s|%s|%s|%d/%d|%d/%d|%.0f|%s|%d", time(), tostring(a.id), key, price, v,
    tostring(conf or "?"):sub(1, 1), tostring(a.left or ""), text, n, failed, under, #all, 100 * f, today,
    (0.95 * v * f - price >= math.max(minProfit or 0, SHADOW_X * price)) and 1 or 0))
end

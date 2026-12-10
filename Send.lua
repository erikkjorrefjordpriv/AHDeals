local ADDON, NS = ...

-- One sender for AHDeals' queries (10.12.2026, after AHLab's throttle test - the private PLAN.md). The game's throttle
-- takes one message at a time: answered ~0.12 s after it is sent (evenings ~0.4 s), free again ~0.52 s after the
-- answer. A message sent while it is busy the game queues - one: a second sent then makes it drop the first (9.12.2026:
-- the page 2 asked for at once at the answer of page 1, then a look-up sent the frame the throttle freed - 3 of 51 pages
-- lost). So nothing of ours waits in the game's queue: the sweep's suffix searches, its pages 2, its look-ups and the
-- look-ups for a purchase come here and go the moment the throttle is free (its AUCTION_HOUSE_THROTTLED_SYSTEM_READY,
-- else the frame it is seen free) with nothing of the game's own queued (after a purchase it sends one of its own) - one
-- at a time, the most urgent first. (AHLab, 10.12.2026 morning: 0.64 s from one answer to the next that way, against
-- 0.74 s with the throttle checked every 0.2 s as before - none queued, none dropped.) What is sent by a click
-- (PlaceBid, posting) goes at once as before - the game wants the click.

NS.PRIO = { buy = 1, show = 1, more = 2, lookup = 3, sell = 3, browse = 4 }

local A = C_AuctionHouse
local QUEUED_MAX = 2 -- s: a message the game queued counts that long at most (its SENT / DROPPED missed)
local queuedT        -- GetTime() of the game's last AUCTION_HOUSE_THROTTLED_MESSAGE_QUEUED, until it is sent or dropped
local sent = 0       -- AUCTION_HOUSE_THROTTLED_MESSAGE_SENT so far

-- the throttle free, and nothing of the game's own waiting for it
NS.Free = function()
  if A and A.IsThrottledMessageSystemReady and not A.IsThrottledMessageSystemReady() then return false end
  return not (queuedT and GetTime() - queuedT < QUEUED_MAX)
end

local jobs, seq = {}, 0
local f = CreateFrame("Frame")
f:Hide()

local function order(x, y)
  if x.prio ~= y.prio then return x.prio < y.prio end
  return x.n < y.n
end

local pumping = false
local function pump(dt)
  if pumping then return end
  pumping = true
  dt = dt or 0
  for _ = 1, 10 do -- (a job that sends nothing lets the next go at once - ten at most a frame)
    local j = jobs[1]
    if not j then break end
    local capped = j.cap and GetTime() - j.t >= j.cap
    if not (NS.Free() or capped) then
      for _, x in ipairs(jobs) do x.wThr = x.wThr + dt end
      break
    end
    -- held (a click to come - the sweep's holds): the jobs after it wait as well, the throttle stays free for it
    if j.hold and not capped and j.hold() then j.wHold = j.wHold + dt; break end
    table.remove(jobs, 1)
    local before = sent
    local ok, err = pcall(j.fn, j.wThr, j.wHold)
    if not ok and geterrorhandler then geterrorhandler()(err) end
    table.sort(jobs, order) -- (it may have added a job)
    if sent ~= before or not NS.Free() then break end -- one sent: the next when the throttle is free again
  end
  pumping = false
  if jobs[1] then f:Show() else f:Hide() end
end

-- fn(seconds waited for the throttle, seconds held) once the throttle is free and it is its turn: by prio (NS.PRIO),
-- then the order they came; hold() true: not yet (and nothing after it); cap: s after which it goes regardless. One job
-- per id: a newer one replaces it. fn may run at once, inside this call.
NS.WhenFree = function(id, prio, fn, hold, cap)
  for i = #jobs, 1, -1 do if jobs[i].id == id then table.remove(jobs, i) end end
  seq = seq + 1
  jobs[#jobs + 1] = { id = id, prio = prio or NS.PRIO.lookup, fn = fn, hold = hold, cap = cap, t = GetTime(), n = seq,
    wThr = 0, wHold = 0 }
  table.sort(jobs, order)
  pump(0)
end
NS.SendWaiting = function() return jobs[1] ~= nil end

f:SetScript("OnUpdate", function(_, elapsed) pump(elapsed) end)
for _, e in ipairs({ "AUCTION_HOUSE_THROTTLED_SYSTEM_READY", "AUCTION_HOUSE_THROTTLED_MESSAGE_QUEUED",
  "AUCTION_HOUSE_THROTTLED_MESSAGE_SENT", "AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED", "AUCTION_HOUSE_CLOSED" }) do
  pcall(f.RegisterEvent, f, e)
end
f:SetScript("OnEvent", function(_, e)
  if e == "AUCTION_HOUSE_THROTTLED_MESSAGE_QUEUED" then queuedT = GetTime()
  elseif e == "AUCTION_HOUSE_THROTTLED_MESSAGE_SENT" then queuedT, sent = nil, sent + 1
  elseif e == "AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED" then queuedT = nil
  elseif e == "AUCTION_HOUSE_CLOSED" then queuedT = nil; jobs = {}; f:Hide(); return end
  if e == "AUCTION_HOUSE_THROTTLED_SYSTEM_READY" and jobs[1] then pump(0) end
end)

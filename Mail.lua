local ADDON, NS = ...

-- Mail: when the mailbox opens, everything the auction house sent is taken, one mail after the other (as the game's own
-- "Open All" does): the auctions bought, the gold of those sold, the auctions expired or cancelled, the bids returned.
-- Never a player's mail, never one with cash on delivery. Hold Shift while opening the mailbox to leave it all as it is.
-- Before each take the inbox is logged (NS.ScanInbox), so the sale log and the price trial miss nothing; a mail gone from
-- the inbox is forgotten (NS.MailForget), so the next one just like it is logged too. Mails that come in while the
-- mailbox is open (the game shows at most 50 at a time) are taken as they come.

local STEP, WAIT, TRIES = 0.15, 1.5, 3 -- s between two takes; s to wait for the inbox to answer one; tries of one mail

local open, skip, run, tries -- tries: of each mail this visit (by subject, money and items)

local SUBJECTS = { "AUCTION_EXPIRED_MAIL_SUBJECT", "AUCTION_REMOVED_MAIL_SUBJECT", "AUCTION_OUTBID_MAIL_SUBJECT",
                   "AUCTION_SOLD_MAIL_SUBJECT", "AUCTION_WON_MAIL_SUBJECT" }
local pats
local function patterns()
  if pats then return pats end
  pats = { "^Auction expired: .+$", "^Auction cancelled: .+$", "^Outbid on .+$", "^Auction successful: .+$",
           "^Auction won: .+$" }
  for _, k in ipairs(SUBJECTS) do
    local f = _G[k]
    if type(f) == "string" and f ~= "" and NS.SubjectPattern then pats[#pats + 1] = NS.SubjectPattern(f) end
  end
  return pats
end

-- the money and the items in mail i, if the auction house sent it (nil: a player's, cash on delivery, or empty)
local function fromAH(i)
  local _, _, _, subject, cash, cod, _, items, _, _, _, _, isGM = GetInboxHeaderInfo(i)
  cash, items = tonumber(cash) or 0, tonumber(items) or 0
  if isGM or (tonumber(cod) or 0) > 0 or (cash == 0 and items == 0) then return end
  local inv = GetInboxInvoiceInfo and GetInboxInvoiceInfo(i)
  local ah = inv == "buyer" or inv == "seller"
  if not ah and type(subject) == "string" then
    for _, p in ipairs(patterns()) do
      if subject:match(p) then ah = true; break end
    end
  end
  if ah then return cash, items, tostring(subject) .. "|" .. cash .. "|" .. items end
end

local function freeSlots()
  local n, C = 0, C_Container
  for bag = 0, NUM_BAG_SLOTS or 4 do
    local free, family
    if C and C.GetContainerNumFreeSlots then free, family = C.GetContainerNumFreeSlots(bag)
    elseif GetContainerNumFreeSlots then free, family = GetContainerNumFreeSlots(bag) end
    if free and (family or 0) == 0 then n = n + free end
  end
  return n
end

-- the auction mails of the inbox now against the most there were this visit: those gone are forgotten
local function settle(r)
  local found = NS.ScanInbox and NS.ScanInbox()
  if not found then return end
  local slack = NS.MAIL_SLACK or 600
  for sig, list in pairs(found) do
    for _, f in ipairs(list) do
      local hit
      for _, e in ipairs(r.most) do
        if e.sig == sig and math.abs(e.runsOut - f.runsOut) < slack then hit = e; break end
      end
      if hit then hit.n = math.max(hit.n, f.n) else r.most[#r.most + 1] = { sig = sig, runsOut = f.runsOut, n = f.n } end
    end
  end
  for _, e in ipairs(r.most) do
    local now = 0
    for _, f in ipairs(found[e.sig] or {}) do
      if math.abs(e.runsOut - f.runsOut) < slack then now = now + f.n end
    end
    for _ = now + 1, e.n do NS.MailForget(e.sig, e.runsOut) end
    e.n = math.min(e.n, now)
  end
end

local function done(r)
  if run ~= r then return end
  run = nil
  local left = 0
  for i = 1, GetInboxNumItems() or 0 do
    if fromAH(i) then left = left + 1 end
  end
  if r.mails == 0 and left == 0 then return end
  local got = GetMoney() - r.money0
  NS.msg(string.format("Mail: %d from the auction house taken in %.1f s - %d items%s%s", r.mails, GetTime() - r.t0,
    r.items, got > 0 and ", " .. NS.money(got) or "",
    left > 0 and string.format(" (%d left: %s)", left, r.full and "the bags are full" or "they could not be taken") or ""))
end

-- a mail the auction house sent that can be taken now: cash, items, the attachment to take (nil: money first)
local function takeable(i, free)
  local cash, items, id = fromAH(i)
  if not cash or (tries[id] or 0) >= TRIES then return end
  if cash > 0 then return cash, items, nil, id end
  if free < 1 then return nil, items end
  for at = ATTACHMENTS_MAX_RECEIVE or 16, 1, -1 do
    if GetInboxItem(i, at) then return cash, items, at, id end
  end
end

local step
local function await(r)
  r.wait = (r.wait or 0) + 1
  local w = r.wait
  C_Timer.After(WAIT, function()
    if run == r and r.wait == w then r.wait = nil; step() end
  end)
end

step = function()
  local r = run
  if not r or r.wait then return end
  if not open then run = nil; return end
  -- the last take not done yet on the server (as the game's own Open All waits - 19.12.2026, the owner: red "internal
  -- mail database error" / "item not found" all the time: the inbox's update came before the take was done, the next
  -- take went for a mail on its way out)
  if C_Mail and C_Mail.IsCommandPending and C_Mail.IsCommandPending() then
    C_Timer.After(STEP, function() if run == r then step() end end)
    return
  end
  settle(r)
  local free = freeSlots()
  for i = GetInboxNumItems() or 0, 1, -1 do
    local cash, items, at, id = takeable(i, free)
    if cash then
      tries[id] = (tries[id] or 0) + 1
      -- the last thing in the mail: the mail goes with it
      if tries[id] == 1 and ((cash > 0 and items == 0) or (cash == 0 and items == 1)) then r.mails = r.mails + 1 end
      if at then TakeInboxItem(i, at); r.items = r.items + 1 else TakeInboxMoney(i) end
      await(r)
      return
    elseif items then
      r.full = true
    end
  end
  done(r)
end

local function start()
  if run or not open or skip or not (GetInboxNumItems and TakeInboxMoney and TakeInboxItem) then return end
  local any, full, free = nil, 0, freeSlots()
  for i = 1, GetInboxNumItems() or 0 do
    local cash, items = takeable(i, free)
    if cash then any = true; break elseif items then full = full + 1 end
  end
  if not any then
    if full > 0 and not tries.full then
      tries.full = true
      NS.msg(string.format("Mail: %d from the auction house left - the bags are full.", full))
    end
    return
  end
  run = { t0 = GetTime(), money0 = GetMoney(), mails = 0, items = 0, most = {} }
  step()
end

local function answered() -- the inbox changed, or the game said no: on to the next take
  local r = run
  if r and r.wait then
    r.wait = nil
    C_Timer.After(STEP, function() if run == r then step() end end)
  end
end

local MAILINFO = Enum and Enum.PlayerInteractionType and Enum.PlayerInteractionType.MailInfo
local function opened()
  if open then return end
  open, skip, run, tries = true, IsShiftKeyDown(), nil, {}
  if skip then NS.msg("Mail: Shift held - nothing taken.") end
end
local function closed()
  open, run = false, nil
end

local ev = CreateFrame("Frame")
for _, e in ipairs({ "MAIL_SHOW", "MAIL_CLOSED", "MAIL_INBOX_UPDATE", "UI_ERROR_MESSAGE",
                     "PLAYER_INTERACTION_MANAGER_FRAME_SHOW", "PLAYER_INTERACTION_MANAGER_FRAME_HIDE" }) do
  pcall(ev.RegisterEvent, ev, e)
end
ev:SetScript("OnEvent", function(_, e, a)
  if e == "MAIL_SHOW" or (e == "PLAYER_INTERACTION_MANAGER_FRAME_SHOW" and MAILINFO and a == MAILINFO) then
    opened()
  elseif e == "MAIL_CLOSED" or (e == "PLAYER_INTERACTION_MANAGER_FRAME_HIDE" and MAILINFO and a == MAILINFO) then
    closed()
  elseif e == "MAIL_INBOX_UPDATE" then
    if run then answered() elseif open then C_Timer.After(STEP, start) end
  elseif e == "UI_ERROR_MESSAGE" then
    answered()
  end
end)

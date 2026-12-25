local ADDON, NS = ...

-- The units the Sell page gave up on ("sell to a vendor"), sold at a merchant with one click (25.12.2026, the owner: "when
-- items come back I only want to post, or sell to a vendor"; 78 sold one by one by hand 15.-23.12). A button under the
-- merchant's window, shown only when there are any: "Sell 8 given up (4g 10s)", BATCH a click at most - as many as the
-- merchant keeps for buying back - and "Undo" buys the last batch back.
-- What it sells: only a key the Sell page told to vendor in the last KEEP (db.giveUp, NS.GiveUp), no more units than it saw
-- in the bags and than our log has as bought by us and not out or sold (NS.HeldBags) - never loot or the player's own.
-- Green, not bound, not locked, in no equipment set, MAX_PRICE each at most; the slot is checked again right before each
-- sale. Using a bag item with no merchant open would wear it: the window is checked each time as well.
-- The sale is logged by the hook in AHDeals.lua ("V"); an undone one is taken out of the log again.

local KEEP, BATCH, MAX_PRICE, GREEN = 24 * 3600, 12, 50000, 2
local STEP, WAIT = 0.15, 3 -- s: between two sales; for the answer to a purchase back

local V = {}
NS.Vendor = V
local money, msg = NS.money, NS.msg
local sellB, undoB
local busy, last -- busy: selling or buying back; last: the last batch { t, { link, key, q, price } ... }

local function store()
  local db = NS.DB and NS.DB()
  if not db then return {} end
  local who = NS.RealmKey() .. "/" .. tostring(UnitName and UnitName("player") or "?")
  if type(db.giveUp) ~= "table" then db.giveUp = {} end
  if type(db.giveUp[who]) ~= "table" then db.giveUp[who] = {} end
  return db.giveUp[who]
end

-- the Sell page's word on a key: count units to a vendor (nil: not, or not any more)
function NS.GiveUp(key, count)
  local s = store()
  if count and count > 0 then s[key] = { time(), count } elseif s[key] then s[key] = nil end
end

local function shown() return type(MerchantFrame) == "table" and MerchantFrame:IsShown() and true or false end

-- link, count, price each of a slot that may be sold; nil otherwise
local function slotItem(bag, slot)
  local C = C_Container
  if not (C and C.GetContainerItemInfo) then return nil end
  local i = C.GetContainerItemInfo(bag, slot)
  if type(i) ~= "table" or not i.hyperlink or i.isLocked or i.isBound or i.hasNoValue or i.quality ~= GREEN then return nil end
  if C.GetContainerItemEquipmentSetInfo then
    local ok, inSet = pcall(C.GetContainerItemEquipmentSetInfo, bag, slot)
    if ok and inSet then return nil end
  end
  local f = (C_Item and C_Item.GetItemInfo) or GetItemInfo
  local price = f and tonumber((select(11, f(i.hyperlink))))
  if not price or price <= 0 or price > MAX_PRICE then return nil end
  return i.hyperlink, math.max(1, tonumber(i.stackCount) or 1), price
end

-- what there is to sell now: { { bag, slot, link, key, q, price } }, what it brings
local function list()
  local out, sum, left, now, s = {}, 0, {}, time(), store()
  if next(s) == nil then return out, 0 end
  for k, e in pairs(s) do
    if type(e) ~= "table" or now - (tonumber(e[1]) or 0) > KEEP then s[k] = nil end
  end
  for bag = 0, 4 do
    for slot = 1, (C_Container and C_Container.GetContainerNumSlots and C_Container.GetContainerNumSlots(bag)) or 0 do
      local link, q, price = slotItem(bag, slot)
      local key = link and NS.variantKey(link)
      if key and s[key] then
        if not left[key] then left[key] = math.min(tonumber(s[key][2]) or 0, NS.HeldBags and NS.HeldBags(key) or 0) end
        if q <= left[key] then
          left[key] = left[key] - q
          out[#out + 1] = { bag, slot, link, key, q, price }
          sum = sum + q * price
        end
      end
    end
  end
  return out, sum
end
V.List = list -- (for tests)

local function update()
  if not sellB then return end
  local L, sum = list()
  local open = shown()
  sellB:SetShown(open and #L > 0)
  sellB:SetText(string.format("Sell %d given up (%s)", #L, money(sum)))
  sellB:SetEnabled(not busy)
  undoB:SetShown(open and last ~= nil and #last > 0)
  undoB:SetText(string.format("Undo (%d)", last and #last or 0))
  undoB:SetEnabled(not busy)
end
V.Update = update

-- the V rows the hook logged for a unit bought back, out of the log again (else it blocks its key for 14 days, Rule.lua)
local function unlog(e, since)
  local db = NS.DB()
  local L = type(db.log) == "table" and db.log[NS.RealmKey()]
  for i = type(L) == "table" and #L or 0, 1, -1 do
    local r = L[i]
    if (tonumber(r[2]) or 0) < since then return end
    if r[1] == "V" and r[3] == e.key and (tonumber(r[5]) or 1) == e.q then table.remove(L, i); return end
  end
end

local function sell()
  if busy or not shown() then return end
  local L = list()
  if #L == 0 then update(); return end
  local n, i, batch = math.min(#L, BATCH), 0, { t = time() }
  busy = true; update()
  local function done()
    -- (what is still in its slot was not taken)
    local sold, sum = { t = batch.t }, 0
    for _, e in ipairs(batch) do
      local now = C_Container.GetContainerItemInfo(e.bag, e.slot)
      if not (type(now) == "table" and now.hyperlink == e.link) then
        sold[#sold + 1] = e; sum = sum + e.q * e.price
        local s = store()[e.key]
        if s then s[2] = (tonumber(s[2]) or 0) - e.q; if s[2] <= 0 then store()[e.key] = nil end end
      end
    end
    busy = nil
    if #sold > 0 then last = sold; msg(string.format("sold %d to the vendor for %s.", #sold, money(sum))) end
    if #sold < #batch then msg(string.format("%d not taken - click again.", #batch - #sold)) end
    update()
  end
  local function step()
    i = i + 1
    if i > n or not shown() then C_Timer.After(0.6, done); return end
    local e = L[i]
    local link, q, price = slotItem(e[1], e[2])
    if link == e[3] and q == e[5] and not (CursorHasItem and CursorHasItem()) then
      batch[#batch + 1] = { bag = e[1], slot = e[2], link = link, key = e[4], q = q, price = price }
      C_Container.UseContainerItem(e[1], e[2])
    end
    C_Timer.After(STEP, step)
  end
  step()
end

-- buys the last batch back, the newest first
local function undo()
  if busy or not shown() or not last or #last == 0 then return end
  if not (GetNumBuybackItems and GetBuybackItemLink and BuybackItem) then msg("This client cannot buy back - use the Buyback tab."); return end
  busy = true; update()
  local got, missed = 0, 0
  local function done()
    busy, last = nil, nil
    msg(string.format("bought %d back%s.", got, missed > 0 and string.format(" - %d not found, see the Buyback tab", missed) or ""))
    update()
  end
  local function step()
    local e = table.remove(last)
    if not e or not shown() then done(); return end
    local before, at = GetNumBuybackItems() or 0, nil
    for i = before, 1, -1 do if GetBuybackItemLink(i) == e.link then at = i; break end end
    if not at then missed = missed + 1; step(); return end
    BuybackItem(at)
    local t0 = GetTime()
    local function wait()
      if (GetNumBuybackItems() or 0) < before then got = got + 1; unlog(e, last.t); C_Timer.After(STEP, step)
      elseif GetTime() - t0 > WAIT then missed = missed + 1; done()
      else C_Timer.After(0.1, wait) end
    end
    C_Timer.After(0.1, wait)
  end
  step()
end
V.Sell, V.Undo = sell, undo -- (for tests)

local function build()
  if sellB or type(MerchantFrame) ~= "table" then return end
  local function button(name, width, click)
    local b = CreateFrame("Button", name, MerchantFrame, "UIPanelButtonTemplate")
    b:SetSize(width, 22); b:SetScript("OnClick", click)
    b:SetScript("OnLeave", function() GameTooltip:Hide() end)
    return b
  end
  sellB = button("AHDealsVendor", 210, sell)
  sellB:SetPoint("TOPRIGHT", MerchantFrame, "BOTTOMRIGHT", 0, -30) -- (under the window's tabs)
  sellB:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_BOTTOMRIGHT")
    GameTooltip:AddLine("AHDeals: not worth another try on the auction house", 1, 0.82, 0)
    local L = list()
    for i, e in ipairs(L) do
      if i > BATCH then GameTooltip:AddLine(string.format("... %d more with the next click", #L - BATCH), 0.6, 0.6, 0.6); break end
      GameTooltip:AddDoubleLine(e[3] .. (e[5] > 1 and " x" .. e[5] or ""), money(e[5] * e[6]), 1, 1, 1, 1, 1, 1)
    end
    GameTooltip:Show()
  end)
  undoB = button("AHDealsVendorUndo", 80, undo)
  undoB:SetPoint("RIGHT", sellB, "LEFT", -4, 0)
end

local ev = CreateFrame("Frame")
for _, e in ipairs({ "MERCHANT_SHOW", "MERCHANT_CLOSED", "BAG_UPDATE_DELAYED" }) do pcall(ev.RegisterEvent, ev, e) end
ev:SetScript("OnEvent", function(_, e)
  if e == "MERCHANT_SHOW" then build(); update(); C_Timer.After(0.3, update)
  elseif e == "MERCHANT_CLOSED" then last = nil; if not busy then update() end
  elseif sellB and not busy and shown() then update() end
end)

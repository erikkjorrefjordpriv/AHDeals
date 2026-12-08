local ADDON, NS = ...

-- History (8.12.2026, the owner: "a tab for history - bought / sold / all, time, price paid, sold for, profit, with
-- filters on price, name, date"): every purchase and sale of the log (db.log, kept 14 days), read as Stats.lua reads
-- it (NS.Stats.ReadLog): the units bought go out oldest first with the sales of their item, so a purchase knows what
-- its units sold for and a sale what its units cost. A sale's time is an hour before its mail came, a purchase's when
-- its mail came. Profit here is before deposits (a sale gets its deposit back; the Stats page counts all deposits).
local H = {}
NS.History = H

local ROWS, ROW_H = 16, 18
local LIST_Y = 102 -- the first row, from the page's top
local KIND = { B = "|cff6fa8ffB|r", S = "|cff5fdf7fS|r" }

-- the columns: title, justify, x, width
local COLS = {
  { "When", "LEFT", 8, 64 }, { "", "CENTER", 72, 14 }, { "Item", "LEFT", 108, 176 }, { "Qty", "RIGHT", 286, 28 },
  { "Paid", "RIGHT", 318, 66 }, { "Sold for", "RIGHT", 388, 66 }, { "Profit", "RIGHT", 458, 70 },
  { "ROI", "RIGHT", 532, 52 },
}
-- what a click on a column's title sorts by (nil last), and whether the first click sorts down
local SORT = {
  function(r) return r.when end, function(r) return r.kind end, function(r) return r.lname end,
  function(r) return r.qty end, function(r) return r.paid end, function(r) return r.sold end,
  function(r) return r.profit end, function(r) return r.roi end,
}
local FIRST_DESC = { true, false, false, true, true, true, true, true }

local page, rows, built, offset = nil, {}, nil, 0
local filter = { name = "", min = nil, max = nil } -- (the name and price boxes: not kept between sessions)

-- what the page shows: purchases, sales or both (bought, sold, all), the days (1 today, 7, 14), the sort
local function prefs()
  local db = NS.DB and NS.DB()
  local def = { kind = "all", days = 7, col = 1, desc = true }
  if not db then return def end
  if type(db.histView) ~= "table" then db.histView = def end
  return db.histView
end

-- the log's purchases and sales as rows: paid, sold for (after the cut), profit and ROI where known
local function buildRows(L)
  local out = {}
  for i, h in ipairs(L.hist or {}) do
    local r = { i = i, src = h, kind = h.kind, when = h.when, name = h.name, lname = h.name:lower(), key = h.key,
                qty = h.qty }
    if h.kind == "B" then
      r.paid = h.paid
      if h.soldQty > 0 then
        local base = h.paid * h.soldQty / h.qty -- what the units sold cost
        r.sold, r.profit = h.soldNet, h.soldNet - base
        r.roi = base > 0 and r.profit / base or nil
        r.partial = h.soldQty < h.qty
      end
      r.price = h.paid
    else
      r.paid = h.known > 0 and h.cost or nil
      r.sold, r.profit = h.net, h.net - h.cost
      r.roi = (h.known >= h.qty and h.cost > 0) and r.profit / h.cost or nil
      r.unsure = h.known < h.qty -- units with no purchase in the log: counted as free (as on the Stats page)
      r.price = h.net
    end
    out[#out + 1] = r
  end
  return out
end

local function whenText(t)
  if date("%Y%m%d", t) == date("%Y%m%d") then return date("%H:%M", t) end
  return date("%d/%m %H:%M", t)
end

local function money(c, grey)
  if not c then return "|cff606060-|r" end
  local s = NS.Stats.Gold(c)
  return grey and ("|cff909090" .. s:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "") .. "|r") or s
end

local function refresh()
  if not (page and page:IsShown() and NS.Stats) then return end
  local St = NS.Stats
  local L = St.ReadLog()
  if not L then return end
  local p = prefs()
  if L ~= built then rows, built = buildRows(L), L end
  for k, b in pairs(page.kinds) do b:SetEnabled(k ~= p.kind) end
  for d, b in pairs(page.periods) do b:SetEnabled(d ~= p.days) end

  -- the filters
  local from = St.DayStart(time(), p.days - 1)
  local q = filter.name:lower():match("^%s*(.-)%s*$")
  local list = {}
  for _, r in ipairs(rows) do
    if r.when >= from and (p.kind == "all" or (p.kind == "bought") == (r.kind == "B"))
      and (q == "" or r.lname:find(q, 1, true))
      and (not filter.min or r.price >= filter.min) and (not filter.max or r.price <= filter.max) then
      list[#list + 1] = r
    end
  end

  -- the order: a column's title (nil values last), then the newest first
  local key, desc = SORT[p.col] or SORT[1], p.desc
  table.sort(list, function(a, b)
    local x, y = key(a), key(b)
    if x == nil or y == nil then
      if x ~= nil then return true end
      if y ~= nil then return false end
    elseif x ~= y then
      if desc then return x > y end
      return x < y
    end
    if a.when ~= b.when then return a.when > b.when end
    return a.i > b.i
  end)
  for i, f in ipairs(page.headCells) do
    local arrow = p.col == i and (p.desc and " |TInterface\\Buttons\\Arrow-Down-Up:10:10|t"
      or " |TInterface\\Buttons\\Arrow-Up-Up:10:10|t") or ""
    f:SetText(COLS[i][1] .. arrow)
  end

  -- the rows
  offset = math.max(0, math.min(offset, #list - ROWS))
  for i, row in ipairs(page.rows) do
    local r = list[offset + i]
    row.r = r
    if r then
      local c = row.cell
      local icon, qc = St.ItemIcon(r.key)
      row.icon:SetTexture(icon or "Interface\\Icons\\INV_Misc_QuestionMark")
      c[1]:SetText(whenText(r.when))
      c[2]:SetText(KIND[r.kind])
      c[3]:SetText(r.name)
      if qc then c[3]:SetTextColor(qc.r, qc.g, qc.b) else c[3]:SetTextColor(1, 1, 1) end
      c[4]:SetText(r.qty)
      c[5]:SetText(money(r.paid))
      c[6]:SetText(money(r.sold, r.partial))
      c[7]:SetText(r.profit and (r.unsure and ("|cff909090" .. St.Signed(r.profit):gsub("|c%x%x%x%x%x%x%x%x", "")
        :gsub("|r", "") .. "|r") or St.Signed(r.profit)) or "|cff606060-|r")
      c[8]:SetText(r.roi and string.format("%d%%", math.floor(r.roi * 100 + 0.5)) or "|cff606060-|r")
      row:Show()
    else row:Hide() end
  end

  -- what the rows shown add up to
  local nb, ns, paid, got, profit = 0, 0, 0, 0, 0
  for _, r in ipairs(list) do
    if r.kind == "B" then
      nb, paid = nb + 1, paid + r.paid
      if p.kind == "bought" then got, profit = got + (r.sold or 0), profit + (r.profit or 0) end
    else
      ns, got, profit = ns + 1, got + r.sold, profit + r.profit
      if p.kind == "sold" then paid = paid + (r.paid or 0) end
    end
  end
  local t
  if p.kind == "bought" then
    t = string.format("%d bought for %s  ·  sold so far for %s  ·  profit on those %s", nb, St.Gold(paid), St.Gold(got),
      St.Signed(profit))
  elseif p.kind == "sold" then
    t = string.format("%d sold for %s  ·  they cost %s  ·  profit %s", ns, St.Gold(got), St.Gold(paid), St.Signed(profit))
  else
    t = string.format("%d bought for %s  ·  %d sold for %s  ·  profit of the sales %s", nb, St.Gold(paid), ns,
      St.Gold(got), St.Signed(profit))
  end
  page.sum:SetText(#list > 0 and t or "")
  page.empty:SetText(#list == 0 and ((q ~= "" or filter.min or filter.max) and "Nothing matches the filters"
    or "Nothing in this period") or "")
end
H.Refresh = refresh

-- a row's tooltip: the whole story of the purchase or the sale
local function rowTip(self)
  local r = self.r
  if not r then return end
  local St, h, tt = NS.Stats, r.src, GameTooltip
  local function line(text, c, sign) tt:AddDoubleLine(text, sign and St.Signed(c) or St.Gold(c), 0.85, 0.85, 0.85, 1, 1, 1) end
  tt:SetOwner(self, "ANCHOR_RIGHT")
  tt:AddLine(r.name, 1, 0.82, 0)
  tt:AddLine(date("%A %d %B %H:%M", r.when), 0.6, 0.6, 0.6)
  if r.kind == "B" then
    line(string.format("Bought %d", h.qty), h.paid)
    if h.qty > 1 then line("  each", h.paid / h.qty) end
    if h.soldQty > 0 then
      line(string.format("Sold %d of them, after the cut", h.soldQty), h.soldNet)
      line("Profit on those", r.profit, true)
      if h.soldAt then tt:AddLine("Last sold " .. date("%d %b %H:%M", h.soldAt), 0.6, 0.6, 0.6) end
    end
    if h.soldQty < h.qty then
      tt:AddLine(string.format("%d not sold yet (in the bags, posted, or gone another way)", h.qty - h.soldQty),
        0.6, 0.6, 0.6, true)
    end
  else
    line(string.format("Sold %d", h.qty), h.gross)
    line("Auction house cut", -h.cut, true)
    if h.back > 0 then tt:AddDoubleLine("Deposit back", St.Gold(h.back), 0.6, 0.6, 0.6, 0.8, 0.8, 0.8) end
    if h.known > 0 then
      line("What it cost", -h.cost, true)
      if h.bought then tt:AddLine("Bought " .. date("%d %b %H:%M", h.bought), 0.6, 0.6, 0.6) end
    end
    line("Profit", r.profit, true)
    if h.known < h.qty then
      tt:AddLine(string.format("%d of them had no purchase in the log (looted, made, or bought before it): counted as free.",
        h.qty - h.known), 0.6, 0.6, 0.6, true)
    end
  end
  tt:Show()
end

local function smallButton(text, width, onClick)
  local b = CreateFrame("Button", nil, page, "UIPanelButtonTemplate")
  b:SetSize(width, 22); b:SetText(text)
  b:SetScript("OnClick", onClick)
  return b
end

local function box(width, onChange)
  local eb = CreateFrame("EditBox", nil, page, "InputBoxTemplate")
  eb:SetSize(width, 20); eb:SetAutoFocus(false)
  eb:SetScript("OnTextChanged", function(self) onChange(self:GetText()); offset = 0; refresh() end)
  eb:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
  eb:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
  return eb
end

local function gold(text)
  local v = tonumber((tostring(text or ""):gsub(",", ".")))
  return (v and v > 0) and math.floor(v * 10000 + 0.5) or nil
end

local function build(win)
  page = CreateFrame("Frame", nil, win)
  page:SetAllPoints(win.body or win)
  page:Hide()

  -- purchases, sales or both; the days on the right
  page.kinds = {}
  local x = 8
  for _, k in ipairs({ { "bought", "Bought", 64 }, { "sold", "Sold", 56 }, { "all", "All", 48 } }) do
    local b = smallButton(k[2], k[3], function() prefs().kind = k[1]; offset = 0; refresh() end)
    b:SetPoint("TOPLEFT", x, -32)
    page.kinds[k[1]] = b
    x = x + k[3] + 4
  end
  page.periods = {}
  local periods = { { 1, "Today", 60 }, { 7, "7 days", 60 }, { 14, "14 days", 64 } }
  local right = -8
  for i = #periods, 1, -1 do
    local pd = periods[i]
    local b = smallButton(pd[2], pd[3], function() prefs().days = pd[1]; offset = 0; refresh() end)
    b:SetPoint("TOPRIGHT", page, "TOPRIGHT", right, -32)
    right = right - pd[3] - 4
    page.periods[pd[1]] = b
  end
  local kept = page:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  kept:SetPoint("RIGHT", page.periods[1], "LEFT", -10, 0); kept:SetText("the log keeps 14 days")

  -- the filters: the name, the price (what was paid for a purchase, what a sale brought)
  local nl = page:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
  nl:SetPoint("LEFT", page, "TOPLEFT", 10, -69); nl:SetText("Item")
  local nameBox = box(150, function(t) filter.name = t or "" end)
  nameBox:SetPoint("LEFT", nl, "RIGHT", 10, 0)
  local pl = page:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
  pl:SetPoint("LEFT", nameBox, "RIGHT", 22, 0); pl:SetText("Price")
  local minBox = box(44, function(t) filter.min = gold(t) end)
  minBox:SetPoint("LEFT", pl, "RIGHT", 10, 0)
  local dash = page:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  dash:SetPoint("LEFT", minBox, "RIGHT", 4, 0); dash:SetText("-")
  local maxBox = box(44, function(t) filter.max = gold(t) end)
  maxBox:SetPoint("LEFT", dash, "RIGHT", 9, 0)
  local g = page:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  g:SetPoint("LEFT", maxBox, "RIGHT", 3, 0); g:SetText("g")
  local function boxTip(b, text)
    b:SetScript("OnEnter", function(self)
      GameTooltip:SetOwner(self, "ANCHOR_TOP"); GameTooltip:AddLine(text, 1, 1, 1, true); GameTooltip:Show()
    end)
    b:SetScript("OnLeave", function() GameTooltip:Hide() end)
  end
  boxTip(nameBox, "Only items with this in their name.")
  boxTip(minBox, "The least price, in gold: what was paid for a purchase, what a sale brought after the cut. Empty: any.")
  boxTip(maxBox, "The most price, in gold. Empty: any.")

  -- the titles: a click sorts by it (again: the other way, a third time: the newest first)
  local function cells(parent, font)
    local t = {}
    for i, col in ipairs(COLS) do
      local f = parent:CreateFontString(nil, "OVERLAY", font)
      f:SetPoint("LEFT", parent, "LEFT", col[3], 0); f:SetWidth(col[4]); f:SetJustifyH(col[2]); f:SetWordWrap(false)
      t[i] = f
    end
    return t
  end
  local head = CreateFrame("Frame", nil, page)
  head:SetSize(592, 18); head:SetPoint("TOPLEFT", 4, -(LIST_Y - 18))
  page.headCells = cells(head, "GameFontNormalSmall")
  for i, col in ipairs(COLS) do
    if col[1] ~= "" then
      local hb = CreateFrame("Button", nil, head)
      hb:SetPoint("LEFT", head, "LEFT", col[3], 0); hb:SetSize(col[4], 18)
      hb:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
      hb:SetScript("OnClick", function()
        local p = prefs()
        if p.col == i then
          if p.desc == FIRST_DESC[i] then p.desc = not p.desc else p.col, p.desc = 1, true end
        else p.col, p.desc = i, FIRST_DESC[i] end
        offset = 0
        refresh()
      end)
    end
  end

  page.rows = {}
  for i = 1, ROWS do
    local row = CreateFrame("Button", nil, page)
    row:SetSize(592, ROW_H); row:SetPoint("TOPLEFT", 4, -LIST_Y - (i - 1) * ROW_H)
    if i % 2 == 0 then
      local z = row:CreateTexture(nil, "BACKGROUND"); z:SetColorTexture(1, 1, 1, 0.03); z:SetAllPoints()
    end
    local hl = row:CreateTexture(nil, "HIGHLIGHT"); hl:SetColorTexture(1, 1, 1, 0.1); hl:SetAllPoints()
    row.icon = row:CreateTexture(nil, "ARTWORK"); row.icon:SetSize(15, 15); row.icon:SetPoint("LEFT", 88, 0)
    row.cell = cells(row, "GameFontHighlightSmall")
    row:SetScript("OnEnter", rowTip)
    row:SetScript("OnLeave", function() GameTooltip:Hide() end)
    page.rows[i] = row
  end
  page.empty = page:CreateFontString(nil, "OVERLAY", "GameFontDisable")
  page.empty:SetPoint("TOP", page, "TOP", 0, -(LIST_Y + 60))
  page.sum = page:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  page.sum:SetPoint("BOTTOMLEFT", 10, 10); page.sum:SetPoint("BOTTOMRIGHT", -10, 10); page.sum:SetJustifyH("LEFT")

  local acc = 0
  page:SetScript("OnUpdate", function(_, el)
    acc = acc + el
    if acc >= 5 then acc = 0; refresh() end
  end)
end

function H.Show(win, show)
  if not page then
    if not show then return end
    build(win)
  end
  if show then page:Show(); refresh() else page:Hide() end
end

function H.Wheel(d) offset = offset - d * 3; refresh() end

local ADDON, NS = ...

-- The saved file must stay under Lua's limit of 262,143 different constants (strings and numbers): over it the game
-- cannot load it ("constant table overflow", 8.12.2026: 285,434 after the AH log went to 30,000 lines - 261,431 the
-- evening before) and the addon starts empty. So the biggest tables are written as a few strings: NS.PackDB at
-- PLAYER_LOGOUT puts each in db.packed[name] = { "{path},{entries}", ... } (Lua table text, PACK_W keys and values a
-- string at most; a table bigger than that gets strings of its own, by its path), NS.UnpackDB reads them back with
-- loadstring at ADDON_LOADED, before anything else. Only tables no tool reads from the file (the tools read values,
-- valueInfo, stats, log, snapshot, searches ...: tools/ahdata.py). And db.ahLog (ahdata.py reads it): its lines joined
-- by "~", AH_JOIN a string.
-- (8.12.2026, packed: 285,434 -> about 165,000 constants)
local PACK = { "hist", "sales", "track", "mailSeen", "suffix" }
local PACK_W, AH_JOIN = 20000, 500
-- the logs written as their lines joined by "~" (ahdata.py reads them): the AH log, and the shadow log of the buy rule
-- (10.12.2026, Rule.lua), and the expectation log of each unit bought (14.12.2026, AHDeals.lua NS.ExpLog)
-- (25.12.2026: and what the Sell page decided, Sell.lua sellLog)
local JOINED = { "ahLog", "shadowLog", "expLog", "sellLog" }

local fmt, floor, huge = string.format, math.floor, math.huge

local function num(v)
  if v ~= v or v == huge or v == -huge then return nil end
  if v == floor(v) and v > -2 ^ 53 and v < 2 ^ 53 then return fmt("%.0f", v) end
  return fmt("%.17g", v)
end

local function scalar(v)
  local t = type(v)
  if t == "string" then return (fmt("%q", v):gsub("\\\n", "\\n")) end -- (no line breaks in the text: the tools read lines)
  if t == "number" then return num(v) end
  if t == "boolean" then return v and "true" or "false" end
end

-- a table as Lua text into out (from out[n + 1]); the new n
local function ser(t, out, n)
  n = n + 1; out[n] = "{"
  for k, x in pairs(t) do
    local ks = scalar(k)
    if ks then
      if type(x) == "table" then
        n = n + 1; out[n] = "[" .. ks .. "]="
        n = ser(x, out, n)
        n = n + 1; out[n] = ","
      else
        local xs = scalar(x)
        if xs then n = n + 1; out[n] = "[" .. ks .. "]=" .. xs .. "," end
      end
    end
  end
  n = n + 1; out[n] = "}"
  return n
end

-- keys and values in a table (more than cap: cap + something)
local function weight(t, cap)
  local w = 0
  for _, x in pairs(t) do
    w = w + 1 + (type(x) == "table" and weight(x, cap - w) or 1)
    if w > cap then return w end
  end
  return w
end

local function packInto(t, path, chunks)
  local part, w = {}, 0
  local function flush()
    local out = {}
    local n = ser(path, out, 0)
    n = n + 1; out[n] = ","
    n = ser(part, out, n)
    chunks[#chunks + 1] = table.concat(out, "", 1, n)
    part, w = {}, 0
  end
  for k, x in pairs(t) do
    if scalar(k) then
      local xw = type(x) == "table" and weight(x, PACK_W) or 1
      if xw > PACK_W then
        local p = {}
        for i = 1, #path do p[i] = path[i] end
        p[#p + 1] = k
        packInto(x, p, chunks)
      else
        if w + xw > PACK_W then flush() end
        part[k], w = x, w + xw + 1
      end
    end
  end
  if w > 0 or #chunks == 0 then flush() end
end

local failed = {} -- names whose strings did not all read back: kept as they came, not written over

-- right before the game writes the file
NS.PackDB = function(db)
  local P = type(db.packed) == "table" and db.packed or {}
  for _, name in ipairs(PACK) do
    if failed[name] then
      db[name] = nil
    elseif type(db[name]) == "table" then
      local chunks = {}
      if pcall(packInto, db[name], {}, chunks) then P[name], db[name] = chunks, nil end
    end
  end
  db.packed = next(P) and P or nil
  for _, name in ipairs(JOINED) do
    local L = db[name]
    if type(L) == "table" and #L > 1 then
      local out, part = {}, {}
      for i = 1, #L do
        local s = L[i]
        if type(s) == "string" then part[#part + 1] = s:gsub("~", "-") end
        if #part >= AH_JOIN then out[#out + 1] = table.concat(part, "~"); part = {} end
      end
      if #part > 0 then out[#out + 1] = table.concat(part, "~") end
      db[name] = out
    end
  end
end

-- right after the game read the file
NS.UnpackDB = function(db)
  local P = type(db.packed) == "table" and db.packed or nil
  if P then
    for name, chunks in pairs(P) do
      if type(chunks) == "table" then
        local root, ok = type(db[name]) == "table" and db[name] or {}, true
        for _, s in ipairs(chunks) do
          local f = type(s) == "string" and loadstring("return " .. s)
          local good, path, part = false, nil, nil
          if f then good, path, part = pcall(f) end
          if good and type(path) == "table" and type(part) == "table" then
            local t = root
            for _, k in ipairs(path) do
              if type(t[k]) ~= "table" then t[k] = {} end
              t = t[k]
            end
            for k, x in pairs(part) do if t[k] == nil then t[k] = x end end
          else
            ok = false
          end
        end
        db[name] = root
        if ok then P[name] = nil else failed[name] = true end
      end
    end
    if next(P) == nil then db.packed = nil end
  end
  for _, name in ipairs(JOINED) do
    local L = db[name]
    if type(L) == "table" then
      local out, any = {}, false
      for _, s in ipairs(L) do
        if type(s) == "string" and s:find("~", 1, true) then
          any = true
          for x in s:gmatch("[^~]+") do out[#out + 1] = x end
        else
          out[#out + 1] = s
        end
      end
      if any then db[name] = out end
    end
  end
end

local ADDON, NS = ...

-- What sells fast: the demand for an item before any sale of it has been seen. Edit the tables below to your server -
-- they are only the starting point: every scan measures what really sells (AHDeals.lua, "sell rates") and that wins
-- over these numbers as it piles up.
--
-- Demand of an auction = the buyers of its kind of item at its level (class shares x what they wear at that level),
-- shared out over the auctions of that kind, slot and level band by how much each one's suffix is wanted - many
-- auctions of the same kind share the same buyers - against the average auction of the scan, times the rules at the
-- end that apply to it. 1 = an average auction, 2 = twice the buyers, 0.5 = half.

local D = {}
NS.Demand = D

-- the share of each class among the players buying gear (any numbers: only their ratios count)
D.CLASSES = { WARRIOR = 15, PALADIN = 9, HUNTER = 13, ROGUE = 11, PRIEST = 10, SHAMAN = 8, MAGE = 13, WARLOCK = 9, DRUID = 8 }

-- the armor each class wears, by required level { from, to }
D.ARMOR = {
  WARRIOR = { mail = { 1, 39 }, plate = { 40, 60 } },
  PALADIN = { mail = { 1, 39 }, plate = { 40, 60 } },
  HUNTER = { leather = { 1, 39 }, mail = { 40, 60 } },
  SHAMAN = { leather = { 1, 39 }, mail = { 40, 60 } },
  ROGUE = { leather = { 1, 60 } },
  DRUID = { leather = { 1, 60 } },
  MAGE = { cloth = { 1, 60 } },
  PRIEST = { cloth = { 1, 60 } },
  WARLOCK = { cloth = { 1, 60 } },
}
-- shields and off-hand items (held in the off hand)
D.SHIELD = { WARRIOR = 1, PALADIN = 1, SHAMAN = 1 }
D.OFFHAND = { MAGE = 1, PRIEST = 1, WARLOCK = 1, DRUID = 1, SHAMAN = 0.7, PALADIN = 0.5 }

-- the weapons each class uses ("kind:type"; staff and wand on their own)
D.WEAPONS = {
  ["1h:dagger"] = { ROGUE = 1, MAGE = 1, WARLOCK = 1, PRIEST = 0.7, DRUID = 0.7, WARRIOR = 0.5, HUNTER = 0.5, SHAMAN = 0.5 },
  ["1h:sword"] = { WARRIOR = 1, PALADIN = 1, ROGUE = 1, HUNTER = 0.5, MAGE = 0.5, WARLOCK = 0.5 },
  ["1h:axe"] = { WARRIOR = 1, PALADIN = 1, HUNTER = 1, SHAMAN = 1 },
  ["1h:mace"] = { WARRIOR = 1, PALADIN = 1, SHAMAN = 1, ROGUE = 0.7, PRIEST = 0.7, DRUID = 0.7 },
  ["1h:fist"] = { ROGUE = 1, WARRIOR = 0.7, HUNTER = 0.5, SHAMAN = 0.7, DRUID = 0.5 },
  ["2h:sword"] = { WARRIOR = 1, PALADIN = 1, HUNTER = 1 },
  ["2h:axe"] = { WARRIOR = 1, PALADIN = 1, HUNTER = 1, SHAMAN = 1 },
  ["2h:mace"] = { WARRIOR = 1, PALADIN = 1, SHAMAN = 1, DRUID = 1 },
  ["2h:polearm"] = { WARRIOR = 1, PALADIN = 1, HUNTER = 1 },
  ["ranged:bow"] = { HUNTER = 1, WARRIOR = 0.5, ROGUE = 0.5 },
  ["ranged:gun"] = { HUNTER = 1, WARRIOR = 0.5, ROGUE = 0.5 },
  ["ranged:crossbow"] = { HUNTER = 1, WARRIOR = 0.5, ROGUE = 0.5 },
  ["ranged:thrown"] = { WARRIOR = 0.5, ROGUE = 0.5 },
  staff = { MAGE = 1, PRIEST = 1, WARLOCK = 1, DRUID = 1, SHAMAN = 0.7, HUNTER = 0.5, WARRIOR = 0.3 },
  wand = { MAGE = 1, PRIEST = 1, WARLOCK = 1 },
}

-- how much each class wants a suffix (1 = wants it, 0.5 = sometimes); a class not named counts 0.1, an unknown
-- suffix 0.3 for everyone, an item without a suffix 0.5
D.SUFFIX = {
  ["of the Tiger"] = { ROGUE = 1, HUNTER = 1, WARRIOR = 1, DRUID = 0.5, SHAMAN = 0.5, PALADIN = 0.5 },
  ["of the Monkey"] = { ROGUE = 1, HUNTER = 1, WARRIOR = 0.7, DRUID = 0.5 },
  ["of the Bear"] = { WARRIOR = 1, PALADIN = 1, SHAMAN = 0.5, DRUID = 0.5 },
  ["of the Bandit"] = { ROGUE = 1, HUNTER = 1, DRUID = 0.5, WARRIOR = 0.5 },
  ["of the Beast"] = { WARRIOR = 1, ROGUE = 0.5, HUNTER = 0.5, PALADIN = 0.5, SHAMAN = 0.5 },
  ["of Agility"] = { ROGUE = 1, HUNTER = 1, DRUID = 0.5, WARRIOR = 0.5 },
  ["of Strength"] = { WARRIOR = 1, PALADIN = 1, SHAMAN = 0.5 },
  ["of Power"] = { ROGUE = 1, HUNTER = 1, WARRIOR = 1, PALADIN = 0.5, SHAMAN = 0.5 },
  ["of the Champion"] = { WARRIOR = 1, PALADIN = 1 },
  ["of the Soldier"] = { WARRIOR = 1, PALADIN = 0.5 },
  ["of the Defender"] = { WARRIOR = 1, PALADIN = 0.7 },
  ["of Defense"] = { WARRIOR = 0.7, PALADIN = 0.5 },
  ["of the Knight"] = { PALADIN = 1, WARRIOR = 0.3 },
  ["of the Gorilla"] = { PALADIN = 1, SHAMAN = 0.5 },
  ["of the Eagle"] = { MAGE = 0.7, WARLOCK = 0.7, PALADIN = 0.7, SHAMAN = 0.7, PRIEST = 0.5, DRUID = 0.5, HUNTER = 0.3 },
  ["of the Owl"] = { PRIEST = 1, MAGE = 0.7, DRUID = 0.7, SHAMAN = 0.5, PALADIN = 0.3 },
  ["of the Falcon"] = { HUNTER = 0.7, SHAMAN = 0.3 },
  ["of the Wolf"] = { HUNTER = 0.3, ROGUE = 0.2 },
  ["of the Whale"] = { PRIEST = 0.2, WARLOCK = 0.2 },
  ["of the Boar"] = { WARRIOR = 0.2, PALADIN = 0.2 },
  ["of Stamina"] = { WARLOCK = 0.3, WARRIOR = 0.3 },
  ["of Intellect"] = { MAGE = 0.5, PRIEST = 0.3, WARLOCK = 0.3, PALADIN = 0.3, SHAMAN = 0.3, DRUID = 0.3 },
  ["of Spirit"] = { PRIEST = 0.3 },
  ["of Healing"] = { PRIEST = 1, PALADIN = 1, DRUID = 1, SHAMAN = 1 },
  ["of the Prophet"] = { PRIEST = 1, DRUID = 0.7, SHAMAN = 0.7, PALADIN = 0.7 },
  ["of the Physician"] = { PALADIN = 1, PRIEST = 0.7, SHAMAN = 0.7, DRUID = 0.7 },
  ["of the Hierophant"] = { PRIEST = 0.7, DRUID = 0.5 },
  ["of the Elder"] = { PRIEST = 0.5, MAGE = 0.3, DRUID = 0.3, SHAMAN = 0.3 },
  ["of the Sorcerer"] = { MAGE = 1, WARLOCK = 1, PRIEST = 0.5, SHAMAN = 0.5, DRUID = 0.5 },
  ["of Magic"] = { MAGE = 1, WARLOCK = 1, PRIEST = 0.5, DRUID = 0.5, SHAMAN = 0.5 },
  ["of the Channeler"] = { MAGE = 0.5, WARLOCK = 0.5, PRIEST = 0.3 },
  ["of Shadow Wrath"] = { WARLOCK = 1, PRIEST = 0.7 },
  ["of Frozen Wrath"] = { MAGE = 1 },
  ["of Fiery Wrath"] = { MAGE = 0.8, WARLOCK = 0.8 },
  ["of Arcane Wrath"] = { MAGE = 0.6, DRUID = 0.6 },
  ["of Nature's Wrath"] = { DRUID = 0.5, SHAMAN = 0.7 },
  ["of Holy Wrath"] = { PALADIN = 0.5, PRIEST = 0.3 },
}
D.NOT_NAMED, D.UNKNOWN_SUFFIX, D.NO_SUFFIX = 0.1, 0.3, 0.5
-- (D.SUFFIX is only used for a suffix missing from D.SFX_STATS below.)

-- How much a class wants a suffix at a level = the suffix's size (D.SFX_SIZE) x its stats (D.SFX_STATS, shares of what
-- it gives) x what the class wants of each stat at that level (D.WEIGHTS); the best suffix of the class there = 1.
-- The stats are the game's own (db.sfxStats, 1.12.2026: "of the Bandit" = stamina, attack power and agility), the
-- shares counted in item budget (attack power half, spell damage 0.7-0.86, healing 0.45 of a stat point).
-- Not taken from the market: what a suffix is asked for depends as much on how many are listed (Bandit and Beast are
-- the most listed suffixes and cost no more than the average) as on how much it is wanted. Table per class and 5
-- levels: tools/class-suffixes.md.
D.SFX_STATS = {
  ["of Agility"] = { agi = 1 },
  ["of Arcane Protection"] = { res = 0.5, sta = 0.5 },
  ["of Arcane Wrath"] = { arcane = 1 },
  ["of Concentration"] = { mp5 = 1 },
  ["of Defense"] = { def = 1 },
  ["of Eluding"] = { agi = 0.5, dodge = 0.5 },
  ["of Fiery Wrath"] = { fire = 1 },
  ["of Fire Protection"] = { res = 0.5, sta = 0.5 },
  ["of Fire Resistance"] = { res = 1 },
  ["of Frost Protection"] = { res = 0.5, sta = 0.5 },
  ["of Frozen Wrath"] = { frost = 1 },
  ["of Healing"] = { heal = 0.62, sp = 0.38 },
  ["of Holy Wrath"] = { holy = 1 },
  ["of Intellect"] = { int = 1 },
  ["of Magic"] = { sp = 0.7, int = 0.3 },
  ["of Nature Protection"] = { res = 0.5, sta = 0.5 },
  ["of Nature's Wrath"] = { nature = 1 },
  ["of Power"] = { ap = 1 },
  ["of Regeneration"] = { hp5 = 1 },
  ["of Shadow Protection"] = { res = 0.5, sta = 0.5 },
  ["of Shadow Wrath"] = { shadow = 1 },
  ["of Spirit"] = { spi = 1 },
  ["of Stamina"] = { sta = 1 },
  ["of Strength"] = { str = 1 },
  ["of the Bandit"] = { sta = 0.49, ap = 0.29, agi = 0.22 },
  ["of the Bear"] = { sta = 0.5, str = 0.5 },
  ["of the Beast"] = { sta = 0.49, agi = 0.28, str = 0.23 },
  ["of the Boar"] = { spi = 0.5, str = 0.5 },
  ["of the Champion"] = { sta = 0.54, str = 0.31, def = 0.15 },
  ["of the Channeler"] = { sta = 0.5, spi = 0.27, sp = 0.23 },
  ["of the Defender"] = { sta = 0.56, sp = 0.24, def = 0.2 },
  ["of the Eagle"] = { int = 0.5, sta = 0.5 },
  ["of the Elder"] = { int = 0.5, spi = 0.29, sp = 0.21 },
  ["of the Falcon"] = { agi = 0.5, int = 0.5 },
  ["of the Gorilla"] = { int = 0.5, str = 0.5 },
  ["of the Hierophant"] = { sta = 0.45, spi = 0.24, heal = 0.19, sp = 0.11 },
  ["of the Knight"] = { sta = 0.5, str = 0.28, sp = 0.22 },
  ["of the Monkey"] = { agi = 0.5, sta = 0.5 },
  ["of the Owl"] = { int = 0.5, spi = 0.5 },
  ["of the Physician"] = { sta = 0.39, heal = 0.24, int = 0.22, sp = 0.16 },
  ["of the Prophet"] = { int = 0.44, spi = 0.25, heal = 0.19, sp = 0.12 },
  ["of the Sorcerer"] = { int = 0.5, sta = 0.28, sp = 0.22 },
  ["of the Tiger"] = { agi = 0.5, str = 0.5 },
  ["of the Whale"] = { spi = 0.5, sta = 0.5 },
  ["of the Wolf"] = { agi = 0.5, spi = 0.5 },
}
-- how much a suffix gives in all: suffixes with two stats give about half as much again as those with one, those
-- with three a bit more (measured on 180 items, 1.12.2026)
D.SFX_SIZE = {
  ["of Agility"] = 1,
  ["of Arcane Protection"] = 1.5,
  ["of Arcane Wrath"] = 1,
  ["of Concentration"] = 1,
  ["of Defense"] = 1,
  ["of Eluding"] = 1.5,
  ["of Fiery Wrath"] = 1,
  ["of Fire Protection"] = 1.5,
  ["of Fire Resistance"] = 1,
  ["of Frost Protection"] = 1.5,
  ["of Frozen Wrath"] = 1,
  ["of Healing"] = 1,
  ["of Holy Wrath"] = 1,
  ["of Intellect"] = 1,
  ["of Magic"] = 1.5,
  ["of Nature Protection"] = 1.5,
  ["of Nature's Wrath"] = 1,
  ["of Power"] = 1,
  ["of Regeneration"] = 1,
  ["of Shadow Protection"] = 1.5,
  ["of Shadow Wrath"] = 1,
  ["of Spirit"] = 1,
  ["of Stamina"] = 1,
  ["of Strength"] = 1,
  ["of the Bandit"] = 1.63,
  ["of the Bear"] = 1.5,
  ["of the Beast"] = 1.63,
  ["of the Boar"] = 1.5,
  ["of the Champion"] = 1.63,
  ["of the Channeler"] = 1.63,
  ["of the Defender"] = 1.63,
  ["of the Eagle"] = 1.5,
  ["of the Elder"] = 1.63,
  ["of the Falcon"] = 1.5,
  ["of the Gorilla"] = 1.5,
  ["of the Hierophant"] = 1.63,
  ["of the Knight"] = 1.63,
  ["of the Monkey"] = 1.5,
  ["of the Owl"] = 1.5,
  ["of the Physician"] = 1.63,
  ["of the Prophet"] = 1.63,
  ["of the Sorcerer"] = 1.63,
  ["of the Tiger"] = 1.5,
  ["of the Whale"] = 1.5,
  ["of the Wolf"] = 1.5,
}
D.RES_BASE = 0.05 -- what any class gives a resistance it has no weight for
-- what each class wants of each stat at levels 1, 20, 40 and 60 (attack power counts for hunters too: in classic it
-- also raises ranged attack power) (in between: on a line). Leveling first, dungeons
-- from about 20 (healing and defense grow), raids at 60 (resistances).
D.WEIGHTS = {
  WARRIOR = {
    [1] = { str = 1, sta = 0.6, agi = 0.5, ap = 0.8, crit = 0.5, spi = 0.1, dodge = 0.1, block = 0.1, hp5 = 0.2 },
    [20] = { str = 1, sta = 0.7, agi = 0.6, ap = 0.85, def = 0.2, crit = 0.6, block = 0.15, dodge = 0.2, hp5 = 0.15 },
    [40] = { str = 1, sta = 0.8, agi = 0.7, ap = 0.85, def = 0.4, crit = 0.7, block = 0.25, dodge = 0.3 },
    [60] = { str = 1, sta = 0.9, agi = 0.8, ap = 0.85, def = 0.6, crit = 0.8, block = 0.3, dodge = 0.4, res = 0.15 } },
  PALADIN = {
    [1] = { str = 1, sta = 0.6, int = 0.4, spi = 0.2, agi = 0.2, ap = 0.7, heal = 0.1, holy = 0.2, sp = 0.2, crit = 0.4 },
    [20] = { str = 0.9, sta = 0.7, int = 0.5, spi = 0.25, agi = 0.25, ap = 0.7, heal = 0.4, holy = 0.25, sp = 0.25, crit = 0.4, def = 0.1, mp5 = 0.3 },
    [40] = { str = 0.8, sta = 0.8, int = 0.6, spi = 0.2, agi = 0.3, ap = 0.6, heal = 0.7, holy = 0.25, sp = 0.3, crit = 0.4, def = 0.2, mp5 = 0.5 },
    [60] = { str = 0.8, sta = 0.8, int = 0.8, spi = 0.2, agi = 0.3, ap = 0.6, heal = 0.9, holy = 0.3, sp = 0.4, crit = 0.5, def = 0.3, mp5 = 0.7, res = 0.15 } },
  HUNTER = {
    [1] = { agi = 1, sta = 0.5, int = 0.3, spi = 0.2, ap = 0.75, str = 0.2, crit = 0.5 },
    [20] = { agi = 1, sta = 0.6, int = 0.4, spi = 0.2, ap = 0.75, str = 0.1, crit = 0.6 },
    [40] = { agi = 1, sta = 0.7, int = 0.5, spi = 0.15, ap = 0.75, crit = 0.7, mp5 = 0.2 },
    [60] = { agi = 1, sta = 0.7, int = 0.6, spi = 0.1, ap = 0.75, crit = 0.8, mp5 = 0.3, res = 0.15 } },
  ROGUE = {
    [1] = { agi = 1, str = 0.6, sta = 0.5, ap = 0.8, crit = 0.6, dodge = 0.3 },
    [20] = { agi = 1, str = 0.6, sta = 0.6, ap = 0.8, crit = 0.7, dodge = 0.3 },
    [40] = { agi = 1, str = 0.55, sta = 0.7, ap = 0.8, crit = 0.8, dodge = 0.35 },
    [60] = { agi = 1, str = 0.55, sta = 0.7, ap = 0.8, crit = 0.8, dodge = 0.35, res = 0.15 } },
  DRUID = {
    [1] = { int = 0.8, spi = 0.7, sta = 0.5, sp = 0.3, nature = 0.3, arcane = 0.2, heal = 0.2, str = 0.2, agi = 0.2 },
    [20] = { str = 0.7, agi = 0.6, sta = 0.7, int = 0.5, spi = 0.4, ap = 0.5, heal = 0.4, sp = 0.3, nature = 0.25, arcane = 0.2, crit = 0.3 },
    [40] = { str = 0.7, agi = 0.7, sta = 0.75, int = 0.55, spi = 0.4, ap = 0.55, heal = 0.6, sp = 0.3, nature = 0.25, arcane = 0.25, crit = 0.4, mp5 = 0.3 },
    [60] = { str = 0.6, agi = 0.7, sta = 0.7, int = 0.8, spi = 0.5, ap = 0.5, heal = 0.9, sp = 0.3, mp5 = 0.6, crit = 0.4, res = 0.15 } },
  SHAMAN = {
    [1] = { str = 0.7, sta = 0.6, int = 0.6, spi = 0.4, agi = 0.3, ap = 0.5, nature = 0.4, sp = 0.3, heal = 0.2 },
    [20] = { str = 0.8, sta = 0.7, int = 0.55, spi = 0.35, agi = 0.45, ap = 0.6, nature = 0.35, sp = 0.3, heal = 0.4, crit = 0.5 },
    [40] = { str = 0.8, sta = 0.75, int = 0.6, spi = 0.3, agi = 0.5, ap = 0.6, nature = 0.3, sp = 0.3, heal = 0.6, crit = 0.6, mp5 = 0.4 },
    [60] = { str = 0.7, sta = 0.75, int = 0.8, spi = 0.3, agi = 0.5, ap = 0.55, nature = 0.3, sp = 0.4, heal = 0.9, crit = 0.6, mp5 = 0.7, res = 0.15 } },
  MAGE = {
    [1] = { int = 1, spi = 0.7, sta = 0.6, sp = 0.9, fire = 0.8, frost = 0.8, arcane = 0.5 },
    [20] = { int = 1, spi = 0.55, sta = 0.7, sp = 1, fire = 0.8, frost = 0.9, arcane = 0.5, mp5 = 0.3 },
    [40] = { int = 1, spi = 0.4, sta = 0.75, sp = 1, fire = 0.85, frost = 0.9, arcane = 0.5, mp5 = 0.4, crit = 0.3 },
    [60] = { int = 1, spi = 0.35, sta = 0.8, sp = 1, fire = 0.9, frost = 0.85, arcane = 0.5, mp5 = 0.5, crit = 0.4, res = 0.2 } },
  WARLOCK = {
    [1] = { sta = 0.9, int = 0.7, spi = 0.6, sp = 0.9, shadow = 1, fire = 0.5 },
    [20] = { sta = 1, int = 0.7, spi = 0.45, sp = 1, shadow = 1, fire = 0.5, hp5 = 0.2 },
    [40] = { sta = 1, int = 0.7, spi = 0.35, sp = 1, shadow = 1, fire = 0.55, mp5 = 0.2 },
    [60] = { sta = 1, int = 0.75, spi = 0.3, sp = 1, shadow = 1, fire = 0.6, mp5 = 0.3, res = 0.2 } },
  PRIEST = {
    [1] = { int = 1, spi = 0.9, sta = 0.6, sp = 0.6, shadow = 0.5, holy = 0.4, heal = 0.4 },
    [20] = { int = 1, spi = 0.9, sta = 0.65, sp = 0.7, shadow = 0.7, holy = 0.3, heal = 0.6, mp5 = 0.4 },
    [40] = { int = 1, spi = 0.85, sta = 0.7, sp = 0.7, shadow = 0.7, holy = 0.25, heal = 0.85, mp5 = 0.6 },
    [60] = { int = 1, spi = 0.8, sta = 0.7, sp = 0.6, shadow = 0.6, holy = 0.2, heal = 1, mp5 = 0.8, res = 0.15 } },
}

local ANCHORS = { 1, 20, 40, 60 }
local wantCache, bestCache = {}, {}
-- what a class wants of each stat at a level
local function weightsAt(class, level)
  local w = D.WEIGHTS[class]
  if not w then return nil end
  level = math.max(1, math.min(60, math.floor(level or 30)))
  local lo, hi = 1, 60
  for _, a in ipairs(ANCHORS) do
    if a <= level then lo = a end
    if a >= level and hi == 60 then hi = a end
  end
  if hi < lo then hi = lo end
  local t = hi == lo and 0 or (level - lo) / (hi - lo)
  local out = {}
  for k, v in pairs(w[lo]) do out[k] = v * (1 - t) end
  for k, v in pairs(w[hi]) do out[k] = (out[k] or 0) + v * t end
  return out
end
D.WeightsAt = weightsAt
local function rawWant(w, sfx)
  local v = 0
  for k, share in pairs(D.SFX_STATS[sfx]) do v = v + share * (w[k] or (k == "res" and D.RES_BASE or 0)) end
  return v * (D.SFX_SIZE[sfx] or 1)
end
-- how much the class wants the suffix at the level, 0-1 (1 = its best suffix there); nil: suffix stats unknown
function D.Want(class, sfx, level)
  local stats = sfx and D.SFX_STATS[sfx]
  if not stats then return nil end
  level = math.max(1, math.min(60, math.floor(level or 30)))
  local ck = class .. level
  local w = wantCache[ck]
  if not w then
    w = weightsAt(class, level)
    if not w then return nil end
    wantCache[ck] = w
    local best = 0
    for name in pairs(D.SFX_STATS) do best = math.max(best, rawWant(w, name)) end
    bestCache[ck] = best > 0 and best or 1
  end
  return rawWant(w, sfx) / bestCache[ck]
end

-- suffixes that make an item a melee item (for the helmet rule)
D.MELEE = {
  ["of the Tiger"] = true, ["of the Monkey"] = true, ["of the Bear"] = true, ["of the Bandit"] = true,
  ["of the Beast"] = true, ["of Agility"] = true, ["of Strength"] = true, ["of Power"] = true,
  ["of the Champion"] = true, ["of the Soldier"] = true,
}

-- Rules on top of the class count: { why, factor, test(item) }. item = { kind, slot, level, quality, sfx, melee,
-- weapon } - kind: cloth, leather, mail, plate, cloak, shield, jewelry, 1h, 2h, ranged, staff, wand; slot: head,
-- shoulder, chest, waist, legs, feet, wrist, hands, neck, ring, trinket, off-hand, or the weapon type; quality:
-- 2 = green, 3 = blue. All rules that match count (their factors multiply).
-- The prices of 30.11.2026 (green suffix armor against all armor of the same level) back them: amulets 25-29 x3.4 and
-- x2 up to 44, rings 15-19 x3.3 and 20-24 x2.3, leather helmets 25-29 x2.8, melee helmets below 35 x2.4, shoulders 20-29
-- x1.3-1.7, plate chest/legs 40-49 and mail chest/legs 37-50 x1.3-1.6, hands/waist/wrist x0.3-0.85. Taken out: plate at
-- 40 x2 (1550 auctions at level 40 against 150-250 at 41-46, no faster sold) and mail around 40 x1.8 (level 40 x0.95).
D.RULES = {
  { "green weapon - dungeons and quests give better ones", 0.4,
    function(i) return i.weapon and i.quality == 2 end },
  { "ring or amulet - every class wears them, they sell like gold", 1.6,
    function(i) return i.slot == "neck" or i.slot == "ring" end },
  { "amulet below level 35 - quests give few", 2.0,
    function(i) return i.slot == "neck" and i.level < 35 end },
  { "one of the first rings (15-24)", 1.5,
    function(i) return i.slot == "ring" and i.level >= 15 and i.level <= 24 end },
  { "melee helmet below level 35", 1.7,
    function(i) return i.slot == "head" and i.level < 35 and i.melee end },
  { "one of the first leather helmets (25-29)", 1.5,
    function(i) return i.kind == "leather" and i.slot == "head" and i.level >= 25 and i.level <= 29 end },
  { "one of the first shoulders (20-29)", 1.2,
    function(i) return i.slot == "shoulder" and i.level >= 20 and i.level <= 29 end },
  { "plate chest or legs 40-50", 1.3,
    function(i) return i.kind == "plate" and (i.slot == "chest" or i.slot == "legs") and i.level >= 40 and i.level <= 50 end },
  { "mail chest or legs 37-50", 1.3,
    function(i) return i.kind == "mail" and (i.slot == "chest" or i.slot == "legs") and i.level >= 37 and i.level <= 50 end },
  { "hands, waist or wrist - cheap at every level", 0.7,
    function(i) return i.slot == "hands" or i.slot == "waist" or i.slot == "wrist" end },
  { "green near 60 - dungeon blues and raid gear instead", 0.6,
    function(i) return i.quality == 2 and i.level >= 52 end },
}

-- how much a class wears an item of this kind at its level: 0-1
function D.Wears(class, item)
  local kind, level = item.kind, item.level or 30
  if kind == "cloth" or kind == "leather" or kind == "mail" or kind == "plate" then
    local r = D.ARMOR[class] and D.ARMOR[class][kind]
    return r and level >= r[1] and level <= r[2] and 1 or 0
  elseif kind == "shield" then return D.SHIELD[class] or 0
  elseif kind == "jewelry" and item.slot == "off-hand" then return D.OFFHAND[class] or 0
  elseif kind == "cloak" or kind == "jewelry" then return 1
  elseif kind == "staff" or kind == "wand" then return D.WEAPONS[kind][class] or 0
  elseif item.weapon then
    local t = D.WEAPONS[kind .. ":" .. tostring(item.slot)]
    return t and t[class] or 0.2
  end
  return 0
end

-- What an item's stats are worth to a class at a level, in stat points: the game's stats (GetItemStats) x what a point
-- costs in item budget x what the class wants of it. Used to compare items of the same slot whatever their names
-- (1.12.2026: 13 Glyphed Mitts, +8 strength +7 agility, at 23s next to Sentinel Gloves of the Bandit posted at 79s).
D.STAT_KEY = { STRENGTH = "str", AGILITY = "agi", STAMINA = "sta", INTELLECT = "int", SPIRIT = "spi",
  ATTACK_POWER = "ap", SPELL_DAMAGE_DONE = "sp", SPELL_POWER = "sp", SHADOW_DAMAGE_DONE = "shadow",
  FIRE_DAMAGE_DONE = "fire", FROST_DAMAGE_DONE = "frost", ARCANE_DAMAGE_DONE = "arcane", NATURE_DAMAGE_DONE = "nature",
  HOLY_DAMAGE_DONE = "holy", SPELL_HEALING_DONE = "heal", MANA_REGENERATION = "mp5", DEFENSE_SKILL_RATING = "def",
  FIRE_RESISTANCE = "res", FROST_RESISTANCE = "res", NATURE_RESISTANCE = "res", SHADOW_RESISTANCE = "res",
  ARCANE_RESISTANCE = "res" }
D.STAT_COST = { ap = 0.5, sp = 0.86, shadow = 0.7, fire = 0.7, frost = 0.7, arcane = 0.7, nature = 0.7, holy = 0.7,
  heal = 0.45, mp5 = 2.5 } -- the rest 1
-- the game's stat table ({ ITEM_MOD_STRENGTH_SHORT = 8, ... }) as { str = 8, ... } in budget points; nil when empty
function D.Points(stats)
  if type(stats) ~= "table" then return nil end
  local out, any = {}, false
  for name, v in pairs(stats) do
    local k = D.STAT_KEY[(tostring(name):gsub("^ITEM_MOD_", ""):gsub("_SHORT$", ""))]
    if k and tonumber(v) then out[k] = (out[k] or 0) + tonumber(v) * (D.STAT_COST[k] or 1); any = true end
  end
  return any and out or nil
end
function D.Value(class, points, level)
  local w = D.WeightsAt(class, level)
  if not (w and points) then return 0 end
  local v = 0
  for k, x in pairs(points) do v = v + x * (w[k] or (k == "res" and D.RES_BASE or 0)) end
  return v
end

-- the players that use an item, weighted by how much they want its suffix; noFit: whatever its suffix (the buyers
-- of that kind of item at that level)
function D.Users(item, noFit)
  local total, n = 0, 0
  local wanted = item.sfx and D.SUFFIX[item.sfx]
  for class, share in pairs(D.CLASSES) do
    n = n + share
    local level = item.level or 30
    local wear = D.Wears(class, item)
    if wear > 0 then
      local fit
      if noFit then fit = 1
      elseif not item.sfx then fit = D.NO_SUFFIX
      elseif D.SFX_STATS[item.sfx] then fit = math.max(0.02, D.Want(class, item.sfx, level) or 0)
      elseif wanted then fit = wanted[class] or D.NOT_NAMED
      else fit = D.UNKNOWN_SUFFIX end
      total = total + share * wear * fit
    end
  end
  return n > 0 and total / n or 0
end

-- the rules that apply: factor, { why ... }
function D.Rules(item)
  local f, why = 1, {}
  for _, r in ipairs(D.RULES) do
    local ok, hit = pcall(r[3], item)
    if ok and hit then f = f * r[2]; why[#why + 1] = r[1] end
  end
  return f, why
end

-- Optional soulbound non-upgrade gear (sellSoulbound): decides whether a bound
-- armor piece or weapon is provably worse than what the character wears, for
-- every spec line the player set up in Forever Leveling BiS. It never prices
-- anything: a soulbound item cannot be auctioned, so its only value here is
-- the vendor price, and the review says so.
--
-- Provider: Forever Leveling BiS's public, versioned API (the global
-- ForeverLevelingBiS_API; reference: github.com/thunder426/ForeverLevelingBiS-API,
-- README "Current version: 8"). Version 6 or later is required, for:
--   GetSpec() -> spec, setup, classFile                                   (v2)
--   GetSpecLines() -> { { spec, setup, weights, compare, ... }, ... }     (v4)
--   GetGain(link, line, { carried = true }) -> gain | nil, loading        (v4)
--   ScoreItem(link, offHand, line) -> score | nil, loading                (v4)
--   GetBagArrow(link) -> "now" | "later" | "sixty" | nil  ("sixty" ignored) (v6)
--   GetWishLists() -> { { name, items = { { id, itemString }, ... } } }   (v6)
--   OnChanged(func), OnWishListChanged(func)                          (v1, v6)
--
-- Everything must answer, and answer "worse", or the item is held:
--   * an English client (the tooltip allowlist below is English text);
--   * the player's level is known and the item can be worn at it (gear for a
--     later level is protected), and Forever Leveling BiS shows no bag arrow
--     ("now", "later": an upgrade now or later; its level-60 "sixty" arrow
--     is ignored, as AVB judges gear for the current level only);
--   * the item is on no wish list (the character's or an Account list);
--   * every tooltip line is a recognised plain line: stats, armor, weapon
--     damage and speed, and plain "Equip:" stat lines (attack power, hit,
--     crit, dodge, parry, block, defense, mana or health per 5, spell power).
--     Use effects, procs, resistances, sockets, set bonuses, class
--     restrictions, flavor text and anything unrecognised hold, unless the
--     opt-in soulboundEffects is on: then those lines are listed in the
--     summary and the comparison key instead (the score may miss them);
--   * GetSpec answers this character's class, and GetSpecLines' main line is
--     that spec and weapon setup and is compared with the gear worn;
--   * the slots compared are worked out here from the item's equip location,
--     the main line's weapon setup and what is equipped: every one must hold
--     an item (an empty slot holds), be unlocked, and fit that setup (a
--     two-hander while dual wielding, or a one-hander while wielding a
--     two-hander, holds);
--   * GetGain with the exact bag link and { carried = true } is a finite
--     number below 0 on EVERY spec line: nil (cannot be worn, not gear,
--     filtered), loading, 0 (in the compared gear) or anything not a number
--     holds;
--   * on the main line, ScoreItem gives the item and each compared equipped
--     item (with its enchant and gems removed, so they do not count for it)
--     a finite score above 0, and the item scores strictly lower than every
--     one of them.
-- Nothing is cached: every evaluation asks again. The comparison is recorded
-- as a key (provider version, spec lines, gains, compared equipped links and
-- scores) that a review, a confirmation and each sale must match exactly.
-- What it cannot see: disenchanting, alt or transmog value, off-spec needs
-- that are not set up as spec lines, and anything the score leaves out.
-- Rings are compared with both finger slots, a neck with the neck slot.
-- The opt-in soulboundUnusable track (AssessUnusable) skips the score for a
-- type this class can never use (CAN_USE), checking wish lists only.
-- The opt-in soulboundFuture track (AssessFuture, 1.15.0) is an exception, not
-- a comparison: gear this character cannot wear for FUTURE_LEVELS more levels.
-- There "later" and "sixty" arrows, and rare gear with soulboundRare on, are
-- offered and marked as such (1.17.0); "now" still holds.
--
-- The opt-in soulboundIgnoreEnchants (1.10.0) judges an enchanted item without
-- its enchant or armor kit. The provider's answers, read from its 1.19.1
-- source (API version 8), not documented in its reference:
--   * ScoreItem and GetGain take the item's stats from the provider's own data
--     when the link shows the item's plain name, so the enchant is not read;
--     for an item missing there they use GetItemStats(link), and whether that
--     counts an enchant on Forever is unverified;
--   * { carried = true } finds owned copies by item ID and random suffix, not
--     by link, so both links stand for the same copy in the bags.
-- None of that is relied on: GetBagArrow and GetGain always get the exact bag
-- link and must clear it as for any item; only ScoreItem is asked without the
-- enchant, to compare the item with the equipped items without theirs. Only
-- link field 2 is emptied. The enchant itself must be the one tooltip line the
-- game marks as a permanent enchant, or the item holds; its text and ID are in
-- the review and the key.

local _, ns = ...

local Soulbound = {}
ns.Soulbound = Soulbound

Soulbound.MIN_VERSION = 6
Soulbound.GLOBAL = "ForeverLevelingBiS_API"

local SLOT_NAMES = {
  [1] = "head", [2] = "neck", [3] = "shoulder", [5] = "chest", [6] = "waist", [7] = "legs", [8] = "feet",
  [9] = "wrist", [10] = "hands", [11] = "finger 1", [12] = "finger 2", [15] = "back", [16] = "main hand",
  [17] = "off hand", [18] = "ranged",
}
Soulbound.SLOT_NAMES = SLOT_NAMES

local ARMOR_SLOTS = {
  INVTYPE_HEAD = 1, INVTYPE_SHOULDER = 3, INVTYPE_CHEST = 5, INVTYPE_ROBE = 5, INVTYPE_WAIST = 6,
  INVTYPE_LEGS = 7, INVTYPE_FEET = 8, INVTYPE_WRIST = 9, INVTYPE_HAND = 10, INVTYPE_CLOAK = 15,
}
local ONE_HAND = { INVTYPE_WEAPON = true, INVTYPE_WEAPONMAINHAND = true }
local OFF_WEAPON = { INVTYPE_WEAPON = true, INVTYPE_WEAPONOFFHAND = true }
local RANGED = { INVTYPE_RANGED = true, INVTYPE_RANGEDRIGHT = true, INVTYPE_THROWN = true }
-- Weapon setups (the reference's "Weapon setups" table).
local SETUPS = { twohand = true, dualwield = true, shield = true, held = true, onehand = true }
local MAIN_SETUPS = { dualwield = true, onehand = true, shield = true, held = true }
-- What a spec line is compared with (the reference's GetSpecLines table).
local COMPARES = { worn = true, bags = true, set = true }

local function finite(value)
  return type(value) == "number" and value == value and value ~= math.huge and value ~= -math.huge
end

local function fmt(value)
  return ("%.17g"):format(value)
end

local function short(value)
  return ("%.1f"):format(value)
end

local function secret(value)
  return type(issecretvalue) == "function" and issecretvalue(value)
end

-- ============================================================================
-- Provider
-- ============================================================================

-- Per API table: for each change signal, the token of the callback that was
-- registered successfully (nil until then). A callback whose token is no longer
-- current does nothing, so a retry after a failed or half-done registration can
-- never double up.
local listening = setmetatable({}, { __mode = "k" })
-- Per API table: what the last registration attempt of each signal said (for
-- /avb upgrade and the settings page): "missing" or the error text.
local failures = setmetatable({}, { __mode = "k" })
local registering = false
local SIGNALS = {
  { name = "OnChanged", reason = "Forever Leveling BiS answers changed" },
  { name = "OnWishListChanged", reason = "a wish list changed" },
}
Soulbound.SIGNALS = SIGNALS

--- The provider when it is present and new enough: api, version; else nil,
--- reason.
function Soulbound.Provider()
  local api = _G[Soulbound.GLOBAL]
  if type(api) ~= "table" then return nil, "Forever Leveling BiS is not loaded (its API was not found)" end
  local version = api.version == nil and 1 or api.version
  if not finite(version) then return nil, "Forever Leveling BiS reports no readable API version" end
  if version < Soulbound.MIN_VERSION then
    return nil, ("Forever Leveling BiS API version %s is too old (%d or later is needed)"):format(
      tostring(version), Soulbound.MIN_VERSION)
  end
  return api, version
end

--- Registers each change listener, only while soulbound selling is on (the
--- diagnostic never registers anything). A signal counts as registered only
--- after its registration call returned without an error; a missing or failed
--- one is tried again on the next call. Returns true when every signal is
--- registered for the current provider.
function Soulbound.Listen()
  if not (ns.db and ns.db.sellSoulbound) then return false end
  local api = Soulbound.Provider()
  if not api then return false end
  if registering then return false end -- a registration calling back into us
  local state = listening[api]
  if not state then
    state = {}
    listening[api] = state
  end
  local failed = failures[api]
  if not failed then
    failed = {}
    failures[api] = failed
  end
  registering = true
  for _, signal in ipairs(SIGNALS) do
    if not state[signal.name] and type(api[signal.name]) ~= "function" then
      failed[signal.name] = "missing"
    elseif not state[signal.name] then
      local token = {}
      local function callback()
        if state[signal.name] ~= token then return end -- superseded or never confirmed
        Soulbound.OnChanged(signal.reason)
      end
      -- Confirm the token before the call, so a provider that calls back at
      -- once is heard; withdraw it again when the call fails.
      state[signal.name] = token
      local ok, problem = pcall(api[signal.name], callback)
      if ok then
        failed[signal.name] = nil
      else
        state[signal.name] = nil
        failed[signal.name] = "failed: " .. tostring(problem)
      end
    end
  end
  registering = false
  return Soulbound.Listening(api)
end

--- Whether every change signal is registered for `api` (default: the current
--- provider), and the names of those that are not.
function Soulbound.Listening(api)
  api = api or Soulbound.Provider()
  if not api then return false, { "no provider" } end
  local state, missing = listening[api] or {}, {}
  for _, signal in ipairs(SIGNALS) do
    if not state[signal.name] then missing[#missing + 1] = signal.name end
  end
  return #missing == 0, missing
end

--- Each unregistered signal with why: "OnChanged (not tried yet)",
--- "OnChanged (missing)" or "OnChanged (failed: ...)". Empty when all are
--- registered or there is no provider.
function Soulbound.SignalProblems(api)
  api = api or Soulbound.Provider()
  if not api then return {} end
  local state, failed, out = listening[api] or {}, failures[api] or {}, {}
  for _, signal in ipairs(SIGNALS) do
    if not state[signal.name] then
      out[#out + 1] = ("%s (%s)"):format(signal.name, failed[signal.name] or "not tried yet")
    end
  end
  return out
end

--- Something that a soulbound comparison depends on changed (provider
--- answers, wish lists, equipped gear): a shown review goes stale and a
--- waiting confirmation is withdrawn. Only while soulbound selling is on.
function Soulbound.OnChanged(reason)
  if not (ns.db and ns.db.sellSoulbound) then return end
  if ns.Ui and ns.Ui.MarkStale then
    ns.Ui.MarkStale("Your equipped gear or gear scores changed. Press Refresh to review the current list.")
  end
  if ns.Seller and ns.Seller.InvalidateConfirmation then ns.Seller.InvalidateConfirmation(reason) end
  -- The settings page's provider line; coalesced, as bag changes can fire
  -- OnChanged often. Page.Refresh does nothing while the page is hidden and
  -- never overwrites a box being typed in.
  if not Soulbound.refreshQueued and ns.Settings and ns.Settings.Refresh and ns.Api and ns.Api.After then
    Soulbound.refreshQueued = true
    if not ns.Api.After(0.5, function()
      Soulbound.refreshQueued = false
      ns.Settings.Refresh()
    end) then
      Soulbound.refreshQueued = false
    end
  end
end

-- api[name](...) guarded: ok, results.
local function ask(api, name, ...)
  local fn = api[name]
  if type(fn) ~= "function" then return false, "missing" end
  return pcall(fn, ...)
end

-- ============================================================================
-- Tooltip allowlist (English)
-- ============================================================================

local SLOT_TEXT = {
  Head = true, Shoulder = true, Chest = true, Waist = true, Legs = true, Feet = true, Wrist = true,
  Hands = true, Back = true, ["Main Hand"] = true, ["Off Hand"] = true, ["One-Hand"] = true,
  ["Two-Hand"] = true, Ranged = true, Thrown = true, Finger = true, Neck = true,
}
local TYPE_TEXT = {
  Cloth = true, Leather = true, Mail = true, Plate = true, Shield = true, Axe = true, Sword = true,
  Mace = true, Dagger = true, ["Fist Weapon"] = true, Polearm = true, Staff = true, Bow = true, Gun = true,
  Crossbow = true, Wand = true, Thrown = true,
}
local PLAIN_LEFT = {
  Soulbound = true, ["Binds when picked up"] = true, ["Binds when equipped"] = true, Unique = true,
  ["Unique-Equipped"] = true, ["Sell Price:"] = true,
}
local STATS = { Strength = true, Agility = true, Stamina = true, Intellect = true, Spirit = true }
local LEFT_PATTERNS = {
  -- "+33 Armor": bonus armor, shown with a plus sign (live: Mantle of Woe,
  -- item 7750). Only a plus, digits, one space and "Armor".
  "^%d+ Armor$", "^%+%d+ Armor$", "^%d+ Block$", "^%d+ %- %d+ Damage$", "^%(%d+%.%d+ damage per second%)$",
  "^Durability %d+ / %d+$", "^Requires Level %d+$", "^Item Level %d+$",
  "^Equip: %+%d+ Attack Power%.$", "^Equip: %+%d+ ranged Attack Power%.$",
  "^Equip: Improves your chance to hit by %d+%%%.$",
  "^Equip: Improves your chance to get a critical strike by %d+%%%.$",
  "^Equip: Improves your chance to hit with spells by %d+%%%.$",
  "^Equip: Improves your chance to get a critical strike with spells by %d+%%%.$",
  "^Equip: Increases your chance to dodge an attack by %d+%%%.$",
  "^Equip: Increases your chance to parry an attack by %d+%%%.$",
  "^Equip: Increases your chance to block attacks with a shield by %d+%%%.$",
  "^Equip: Increases the block value of your shield by %d+%.$",
  "^Equip: Increased Defense %+%d+%.$",
  "^Equip: Restores %d+ [Mm]ana per 5 sec%.$", "^Equip: Restores %d+ [Hh]ealth per 5 sec%.$",
  "^Equip: Increases damage and healing done by magical spells and effects by up to %d+%.$",
  "^Equip: Increases healing done by spells and effects by up to %d+%.$",
}

local function plainLeft(text)
  if text == "" or PLAIN_LEFT[text] or SLOT_TEXT[text] then return true end
  local sign, stat = text:match("^([%+%-])%d+ (%a+)$")
  if sign and STATS[stat] then return true end
  for _, pattern in ipairs(LEFT_PATTERNS) do
    if text:match(pattern) then return true end
  end
  return false
end

local function plainRight(text)
  return text == "" or TYPE_TEXT[text] or text:match("^Speed %d+%.%d+$") ~= nil
end

-- The bag item's tooltip lines, checked readable (line 1 is `name`), or nil
-- and why not.
local function tooltipLines(item, name)
  if type(GetLocale) ~= "function" then return nil, "client language unavailable" end
  local okLocale, locale = pcall(GetLocale)
  if not okLocale or (locale ~= "enUS" and locale ~= "enGB") then
    return nil, "the tooltip check needs an English client"
  end
  if type(C_TooltipInfo) ~= "table" or type(C_TooltipInfo.GetBagItem) ~= "function" then
    return nil, "item tooltip unavailable"
  end
  local ok, data = pcall(C_TooltipInfo.GetBagItem, item.bag, item.slot)
  if not ok or type(data) ~= "table" or secret(data) or type(data.lines) ~= "table" or secret(data.lines) then
    return nil, "item tooltip unavailable"
  end
  local first = data.lines[1]
  if type(first) ~= "table" or secret(first) or first.leftText ~= name then
    return nil, "item tooltip missing or does not match the item"
  end
  if #data.lines < 2 then return nil, "item tooltip incomplete" end
  for index = 2, #data.lines do
    local line = data.lines[index]
    if type(line) ~= "table" or secret(line) then return nil, "item tooltip unreadable" end
    local left, right = line.leftText, line.rightText
    if secret(left) or secret(right) or (left ~= nil and type(left) ~= "string")
      or (right ~= nil and type(right) ~= "string") then
      return nil, "item tooltip unreadable"
    end
  end
  return data.lines
end

--- Returns true when every line of the bag item's tooltip is a recognised
--- plain line; false, the first line that is not, and every such line (the
--- item's effects, as far as this check can tell); or nil and why the tooltip
--- could not be read. `skip`: the index of an ignored enchant's line.
function Soulbound.PlainTooltip(item, name, skip)
  local lines, problem = tooltipLines(item, name)
  if not lines then return nil, problem end
  local effects = {}
  for index = 2, #lines do
    local left, right = lines[index].leftText, lines[index].rightText
    if index ~= skip then
      if left ~= nil and not plainLeft(left) then effects[#effects + 1] = left end
      if right ~= nil and not plainRight(right) then effects[#effects + 1] = right end
    end
  end
  if #effects > 0 then return false, ("tooltip line %q"):format(effects[1]), effects end
  return true
end

-- Enum.TooltipDataLineType.ItemEnchantmentPermanent (15 in Forever's
-- TooltipInfoSharedDocumentation.lua). Nil when the client does not name it:
-- the number is never assumed.
local function enchantLineType()
  local types = type(Enum) == "table" and Enum.TooltipDataLineType
  local value = type(types) == "table" and types.ItemEnchantmentPermanent
  return type(value) == "number" and value or nil
end

--- The enchant or armor kit that is set aside for a bag item whose link has
--- one (`extra`: Gear.Check's table with `enchant` and `plainLink`):
--- { id, link (without it), text, line }, or nil and why it cannot be
--- identified. The tooltip must mark exactly one line as a permanent enchant;
--- its wording is never guessed at.
function Soulbound.Enchant(item, info, extra)
  local lines, problem = tooltipLines(item, info.name)
  if not lines then return nil, problem end
  local wanted, found = enchantLineType(), nil
  if not wanted then return nil, "this client does not name an enchant line type" end
  for index = 2, #lines do
    local kind = lines[index].type
    if secret(kind) then return nil, "item tooltip unreadable" end
    if kind == wanted then
      if found then return nil, "the tooltip marks more than one enchant line" end
      found = index
    end
  end
  if not found then return nil, "the tooltip marks no line as the enchant (enchant " .. extra.enchant .. ")" end
  local text, right = lines[found].leftText, lines[found].rightText
  if text == nil or not text:find("%S") or (right ~= nil and right ~= "") then
    return nil, "the tooltip's enchant line is unreadable"
  end
  return { id = extra.enchant, link = extra.plainLink, text = text, line = found }
end

local function enchantNote(enchant)
  return ("ENCHANT IGNORED, lost if sold: %s (enchant %s)"):format(enchant.text, enchant.id)
end

local function enchantKey(enchant)
  return table.concat({ "enchant ignored", enchant.id, enchant.text, enchant.link }, "|")
end

-- ============================================================================
-- Equipped slots
-- ============================================================================

local function equipped(slot)
  if type(GetInventoryItemLink) ~= "function" then return nil, "equipped items cannot be read" end
  local ok, link = pcall(GetInventoryItemLink, "player", slot)
  if not ok then return nil, "equipped items cannot be read" end
  if link == nil then return false end
  if type(link) ~= "string" or secret(link) or not link:find("|Hitem:%d+") then
    return nil, "equipped item unreadable"
  end
  return link
end

local function slotLocked(slot)
  if type(IsInventoryItemLocked) ~= "function" then return nil end
  local ok, locked = pcall(IsInventoryItemLocked, slot)
  if not ok or (locked ~= nil and type(locked) ~= "boolean") then return nil end
  return locked == true
end

-- The equipped item's link with its enchant and gems removed (fields 2-6), so
-- they do not count in its favour.
function Soulbound.BaseLink(link)
  local out, n = link:gsub("|Hitem:(%d+):[^:|]*:[^:|]*:[^:|]*:[^:|]*:[^:|]*", "|Hitem:%1:::::", 1)
  if n ~= 1 then return nil end
  return out
end

-- The slots to compare: { { slot, offHand, link, equipLoc }, ... }; or nil and
-- a reason. `setup` is the main line's weapon setup.
local function slotsFor(equipLoc, setup)
  local wanted
  if ARMOR_SLOTS[equipLoc] then
    wanted = { { ARMOR_SLOTS[equipLoc], false } }
  elseif equipLoc == "INVTYPE_2HWEAPON" then
    if setup ~= "twohand" then return nil, "a two-hander, but the weapon setup is " .. setup end
    wanted = { { 16, false, need = { INVTYPE_2HWEAPON = true } } }
  elseif equipLoc == "INVTYPE_WEAPON" then
    if setup == "dualwield" then
      wanted = { { 16, false, need = ONE_HAND }, { 17, true, need = OFF_WEAPON } }
    elseif MAIN_SETUPS[setup] then
      wanted = { { 16, false, need = ONE_HAND } }
    else
      return nil, "a one-hander, but the weapon setup is " .. setup
    end
  elseif equipLoc == "INVTYPE_WEAPONMAINHAND" then
    if not MAIN_SETUPS[setup] then return nil, "a main-hand weapon, but the weapon setup is " .. setup end
    wanted = { { 16, false, need = ONE_HAND } }
  elseif equipLoc == "INVTYPE_WEAPONOFFHAND" then
    if setup ~= "dualwield" then return nil, "an off-hand weapon, but the weapon setup is " .. setup end
    wanted = { { 17, true, need = OFF_WEAPON } }
  elseif equipLoc == "INVTYPE_SHIELD" then
    if setup ~= "shield" and setup ~= "held" then return nil, "a shield, but the weapon setup is " .. setup end
    wanted = { { 17, false, need = { INVTYPE_SHIELD = true } } }
  elseif RANGED[equipLoc] then
    wanted = { { 18, false, need = RANGED } }
  elseif equipLoc == "INVTYPE_FINGER" then
    -- Worse than both rings worn, so it cannot replace either.
    wanted = { { 11, false, need = { INVTYPE_FINGER = true } }, { 12, false, need = { INVTYPE_FINGER = true } } }
  elseif equipLoc == "INVTYPE_NECK" then
    wanted = { { 2, false, need = { INVTYPE_NECK = true } } }
  else
    return nil, "no comparable slot for " .. tostring(equipLoc)
  end
  local out = {}
  for _, w in ipairs(wanted) do
    local slot = w[1]
    local link, problem = equipped(slot)
    if link == nil then return nil, problem end
    if link == false then return nil, "nothing is equipped in the " .. SLOT_NAMES[slot] .. " slot" end
    local locked = slotLocked(slot)
    if locked == nil then return nil, "cannot tell whether the " .. SLOT_NAMES[slot] .. " item is locked" end
    if locked then return nil, "the " .. SLOT_NAMES[slot] .. " item is locked (being moved)" end
    local info = ns.Api.ItemInfo(link)
    if not info or type(info.equipLoc) ~= "string" then
      return nil, "the " .. SLOT_NAMES[slot] .. " item's data is not cached"
    end
    if w.need and not w.need[info.equipLoc] then
      return nil, ("the %s holds %s, which does not fit this comparison"):format(SLOT_NAMES[slot], info.equipLoc)
    end
    out[#out + 1] = { slot = slot, offHand = w[2], link = link, equipLoc = info.equipLoc }
  end
  -- A two-hander leaves the off hand empty; anything there is another setup.
  if equipLoc == "INVTYPE_2HWEAPON" then
    local off, problem = equipped(17)
    if off == nil then return nil, problem end
    if off then return nil, "the off hand is not empty while comparing two-handers" end
  end
  return out
end

-- ============================================================================
-- Disenchanting
-- ============================================================================

Soulbound.ENCHANTING_SKILL_LINE = 333
Soulbound.DISENCHANT_SPELL = 13262

--- Whether this character can disenchant: true (an Enchanting profession, or
--- the Disenchant spell known), false (the profession list was read in full
--- and has no Enchanting), or nil and why it cannot tell. Soulbound gear
--- cannot go to another character, so only this character counts.
function Soulbound.Disenchanter()
  -- A known Disenchant spell is proof on its own (C_SpellBook.IsSpellKnown);
  -- "not known" proves nothing, as the spell ID is not verified on Forever.
  local spellBook = type(C_SpellBook) == "table" and C_SpellBook.IsSpellKnown
  if type(spellBook) == "function" then
    local ok, known = pcall(spellBook, Soulbound.DISENCHANT_SPELL)
    if ok and known == true then return true, "knows Disenchant" end
  end
  local okIdentity, identity, problem = pcall(ns.Craft.Identity)
  if not okIdentity or type(identity) ~= "table" then
    return nil, "professions unreadable (" .. tostring(okIdentity and problem or identity) .. ")"
  end
  if identity.source == "professions" and type(identity.list) == "table" then
    for _, p in ipairs(identity.list) do
      if p.skillLine == Soulbound.ENCHANTING_SKILL_LINE or p.key == "enchanting" then
        return true, "has Enchanting"
      end
    end
    return false, "no Enchanting among the professions"
  end
  if identity.source == "skilllines" and type(identity.ranks) == "table" then
    -- Skill line names are localized: only an English client can rule it out.
    local okLocale, locale = pcall(GetLocale)
    if not okLocale or (locale ~= "enUS" and locale ~= "enGB") then
      return nil, "skill lines can be read only on an English client"
    end
    if identity.ranks.enchanting ~= nil then return true, "has Enchanting" end
    return false, "no Enchanting among the skill lines"
  end
  return nil, "professions unreadable"
end

-- ============================================================================
-- Gear this class can never use
-- ============================================================================

local function result(code, detail, trace)
  return { ok = false, code = code, detail = detail, trace = trace }
end

-- A hold result when the item is on any wish list (or they cannot be read).
local function wishHold(api, itemID, trace)
  local okWish, lists = ask(api, "GetWishLists")
  if not okWish or type(lists) ~= "table" then return result("soulbound-unknown", "wish lists unreadable", trace) end
  for _, list in ipairs(lists) do
    if type(list) ~= "table" or type(list.items) ~= "table" then
      return result("soulbound-unknown", "wish lists unreadable", trace)
    end
    for _, wish in ipairs(list.items) do
      if type(wish) ~= "table" or not finite(wish.id) then
        return result("soulbound-unknown", "wish lists unreadable", trace)
      end
      if wish.id == itemID then
        return result("soulbound-wish", ("on the wish list %q"):format(tostring(list.name)), trace)
      end
    end
  end
  return nil
end

-- For each armor and weapon subclass, every class that can ever use it: the
-- proficiencies a class has or can train (WoW Classic, patch 1.12 trainers),
-- generous where in doubt (rogues and one-handed axes, druids and polearms,
-- as later patches allow those). A class missing from a list can never equip
-- that type, at any level, so this never mistakes "not trained yet" or "not
-- level 40 yet" (mail, plate) for "never". Anything not listed here (cloth,
-- jewellery, cloaks, fishing poles, unknown subclasses or classes) is never
-- treated as unusable. Keyed by the default subclass numbers
-- (Enum.ItemArmorSubclass / Enum.ItemWeaponSubclass).
local ALL_MELEE_RANGED = "WARRIOR HUNTER ROGUE"
Soulbound.CAN_USE = {
  armor = {
    [2] = "WARRIOR PALADIN HUNTER ROGUE SHAMAN DRUID", -- leather
    [3] = "WARRIOR PALADIN HUNTER SHAMAN", -- mail
    [4] = "WARRIOR PALADIN", -- plate
    [6] = "WARRIOR PALADIN SHAMAN", -- shield
  },
  weapon = {
    [0] = "WARRIOR PALADIN HUNTER ROGUE SHAMAN", -- one-handed axe
    [1] = "WARRIOR PALADIN HUNTER SHAMAN", -- two-handed axe
    [2] = ALL_MELEE_RANGED, -- bow
    [3] = ALL_MELEE_RANGED, -- gun
    [4] = "WARRIOR PALADIN ROGUE PRIEST SHAMAN DRUID", -- one-handed mace
    [5] = "WARRIOR PALADIN SHAMAN DRUID", -- two-handed mace
    [6] = "WARRIOR PALADIN HUNTER DRUID", -- polearm
    [7] = "WARRIOR PALADIN HUNTER ROGUE MAGE WARLOCK", -- one-handed sword
    [8] = "WARRIOR PALADIN HUNTER", -- two-handed sword
    [10] = "WARRIOR HUNTER PRIEST SHAMAN MAGE WARLOCK DRUID", -- staff
    [13] = "WARRIOR HUNTER ROGUE SHAMAN DRUID", -- fist weapon
    [15] = "WARRIOR HUNTER ROGUE PRIEST SHAMAN MAGE WARLOCK DRUID", -- dagger
    [16] = ALL_MELEE_RANGED, -- thrown
    [18] = ALL_MELEE_RANGED, -- crossbow
    [19] = "PRIEST MAGE WARLOCK", -- wand
  },
}
Soulbound.CLASSES = {
  WARRIOR = true, PALADIN = true, HUNTER = true, ROGUE = true, PRIEST = true, SHAMAN = true, MAGE = true,
  WARLOCK = true, DRUID = true,
}

--- Whether this character's class can never use the item's armor or weapon
--- type: true and a description, false, or nil and why it cannot tell.
function Soulbound.NeverUsable(info)
  local Api = ns.Api
  local kind = (info.classID == Api.CLASS.Armor and "armor") or (info.classID == Api.CLASS.Weapon and "weapon")
  local users = kind and Soulbound.CAN_USE[kind][info.subclassID]
  if not users then return false end
  if type(UnitClass) ~= "function" then return nil, "this character's class is unreadable" end
  local ok, _, classFile = pcall(UnitClass, "player")
  if not ok or type(classFile) ~= "string" or not Soulbound.CLASSES[classFile] then
    return nil, "this character's class is unreadable or not a known class"
  end
  for name in users:gmatch("%u+") do
    if name == classFile then return false end
  end
  return true, ("%s %s (subclass %d) can never be used by a %s"):format(kind,
    tostring(info.subclassName or "type"), info.subclassID, classFile:lower())
end

--- A soulbound item this class can never use (the opt-in unusable track):
--- no score is asked, but wish lists still hold it when Forever Leveling BiS
--- is loaded. Returns the same table shape as Assess; ok = nil when the
--- item is not of a never-usable type (the caller then compares it as usual).
--- `enchant`: as for Assess.
function Soulbound.AssessUnusable(item, info, enchant)
  local trace = {}
  local never, why = Soulbound.NeverUsable(info)
  if never == false then return { ok = nil, trace = trace } end
  if never == nil then return result("soulbound-unknown", why, trace) end
  trace[1] = why
  local key = { "unusable", item.link, why }
  local api = Soulbound.Provider()
  if api then
    local held = wishHold(api, item.itemID, trace)
    if held then return held end
    key[#key + 1] = "wish lists checked"
  else
    key[#key + 1] = "no wish lists (Forever Leveling BiS not loaded)"
  end
  local summary = "soulbound, this class can never use it (" .. why .. "); vendor only (no AH value), no score "
    .. "asked; another character could use it, but soulbound items cannot be traded"
  if enchant then
    summary = summary .. "; " .. enchantNote(enchant)
    key[#key + 1] = enchantKey(enchant)
  end
  return { ok = true, unusable = true, trace = trace, comparison = table.concat(key, "\n"), summary = summary }
end

-- ============================================================================
-- Gear that cannot be worn for many levels (opt-in exception)
-- ============================================================================

-- This track proves only when the item can be worn at the earliest. It says
-- nothing about its worth: the item may well be an upgrade at that level, so
-- every text calls it unscored and never a downgrade.

-- At least this many levels away; closer gear is judged as before (held).
Soulbound.FUTURE_LEVELS = 5

-- The Forever Leveling BiS bag arrows such gear may show, in words.
Soulbound.FUTURE_ARROWS = {
  later = "FLBiS BLUE ARROW: an UPGRADE over your current gear once you can wear it",
  sixty = "FLBiS GOLD ARROW: an UPGRADE over your current gear at level 60",
}

-- Armor types some classes learn only at a level, by armor subclass. The level
-- is MinLevel in the client table SkillRaceClassInfo of WoW Forever 1.60.1
-- (build 71619): Mail 413 for hunter and shaman, Plate Mail 293 for warrior
-- and paladin. That is client data, NOT checked in game, so it never counts
-- alone: the live client must also say the type is untrained (Untrained).
-- `spell` teaches the type (SpellEquippedItems); each class names a type it has
-- from level 1, whose spell must read as known before "not known" means anything.
local LEATHER_SPELL, MAIL_SPELL, PLATE_SPELL = 9077, 8737, 750
Soulbound.ARMOR_UNLOCK = {
  [3] = { level = 40, name = "Mail", spell = MAIL_SPELL,
    control = { HUNTER = LEATHER_SPELL, SHAMAN = LEATHER_SPELL } },
  [4] = { level = 40, name = "Plate", spell = PLATE_SPELL,
    control = { WARRIOR = MAIL_SPELL, PALADIN = MAIL_SPELL } },
}

-- Slots this track covers: those the comparison knows, except off-hand-only
-- weapons (a class without Dual Wield never wears one, at any level).
local function futureSlot(equipLoc)
  return ARMOR_SLOTS[equipLoc] or ONE_HAND[equipLoc] or RANGED[equipLoc] or equipLoc == "INVTYPE_2HWEAPON"
    or equipLoc == "INVTYPE_SHIELD" or equipLoc == "INVTYPE_FINGER" or equipLoc == "INVTYPE_NECK"
end

-- The highest level PLAYER_LEVEL_UP named this session: UnitLevel can still
-- give the old one during that event.
local levelSeen = 0

--- Records the level of a PLAYER_LEVEL_UP event.
function Soulbound.NoteLevel(level)
  if not secret(level) and ns.toInteger(level) and level > levelSeen then levelSeen = level end
end

-- The character's level, a whole number of 1 or more; nil and why otherwise,
-- and while the game scales it to another level.
local function playerLevel()
  if type(UnitLevel) ~= "function" then return nil, "player level unavailable" end
  local ok, level = pcall(UnitLevel, "player")
  if not ok or secret(level) or not ns.toInteger(level) or level < 1 then return nil, "player level unavailable" end
  if type(UnitEffectiveLevel) == "function" then
    local okScaled, scaled = pcall(UnitEffectiveLevel, "player")
    if not okScaled or secret(scaled) or scaled ~= level then
      return nil, "your level is changed by an effect, or unreadable"
    end
  end
  return math.max(level, levelSeen)
end

-- One yes/no answer about a known spell; nil when it gives neither.
local function spellKnown(spell)
  local fn = type(C_SpellBook) == "table" and C_SpellBook.IsSpellKnown
  if type(fn) ~= "function" then return nil end
  local ok, known = pcall(fn, spell)
  if not ok or secret(known) or type(known) ~= "boolean" then return nil end
  return known
end

-- Whether the live client says this character has not trained the armor type
-- `gate`: true and what said so; or nil and why that is not proven. Two
-- sources, and one clear "no" is needed while neither says "yes":
--   * the tooltip's slot line: isValidItemType (the game's red type text);
--   * the type's spell reads as not known while a type the class always has
--     reads as known (else the spell check proves nothing).
local function untrained(gate, class, lines)
  local types = type(Enum) == "table" and Enum.TooltipDataLineType
  local slotType = type(types) == "table" and types.EquipSlot
  local shown, valid = 0, nil
  for index = 2, #lines do
    local line = lines[index]
    if line.rightText == gate.name then
      shown = shown + 1
      if secret(line.type) or secret(line.isValidItemType) then return nil, "item tooltip unreadable" end
      if type(slotType) == "number" and line.type == slotType then valid = line.isValidItemType end
    end
  end
  if shown ~= 1 then return nil, ("the tooltip does not show it as %s"):format(gate.name) end
  local known = spellKnown(gate.spell)
  if valid == true or known == true then
    return nil, ("the game says you can already wear %s, which does not fit level %d"):format(gate.name:lower(),
      gate.level)
  end
  local by = {}
  if valid == false then by[#by + 1] = "tooltip" end
  if known == false and spellKnown(gate.control[class]) == true then by[#by + 1] = "spellbook" end
  if #by == 0 then return nil, ("cannot confirm that %s is untrained"):format(gate.name:lower()) end
  return true, table.concat(by, " and ")
end

--- A soulbound item this character cannot wear for FUTURE_LEVELS or more
--- levels (the opt-in future track). Same table shape as Assess; ok = nil when
--- the item is not that (the caller then compares it as usual). Whatever is
--- unclear about such an item holds. `extra`: Gear.Check's table.
function Soulbound.AssessFuture(item, info, extra)
  local trace = {}
  local function note(text) trace[#trace + 1] = text end
  local other = { ok = nil, trace = trace }
  local Api = ns.Api

  if Soulbound.NeverUsable(info) == true then return other end -- never, not later
  local okClass, _, class
  if type(UnitClass) == "function" then okClass, _, class = pcall(UnitClass, "player") end
  if not okClass or secret(class) or type(class) ~= "string" or not Soulbound.CLASSES[class] then
    return result("soulbound-unknown", "this character's class is unreadable or not a known class", trace)
  end
  local armor = info.classID == Api.CLASS.Armor
  -- Jewellery and cloth are for every class; a type in neither table (relics,
  -- fishing poles) may never be usable at all.
  if not (armor and (info.subclassID == 0 or info.subclassID == 1)
    or Soulbound.CAN_USE[armor and "armor" or "weapon"][info.subclassID]) then
    return other
  end

  local level, levelProblem = playerLevel()
  if not level then return result("soulbound-unknown", levelProblem, trace) end
  local required = info.minLevel
  if secret(required) or not ns.toInteger(required) or required < 0 then
    return result("soulbound-unknown", "required level unreadable", trace)
  end
  local gate = armor and Soulbound.ARMOR_UNLOCK[info.subclassID]
  if gate and (not gate.control[class] or level >= gate.level) then gate = nil end
  local unlock = math.max(required, gate and gate.level or 0)
  if unlock - level < Soulbound.FUTURE_LEVELS then return other end
  local away = unlock - level
  note(("not wearable before level %d (you are %d, %d levels away)"):format(unlock, level, away))

  -- Rare gear only with rare soulbound gear on, and then marked RARE wherever
  -- it is offered (1.17.0, owner's decision); epic and better never.
  local quality = item.quality
  if secret(quality) or not ns.toInteger(quality) then
    return result("soulbound-unknown", "item quality unreadable", trace)
  end
  if quality >= 4 then
    return result("soulbound-future", ("wearable from level %d; epic and better are never offered"):format(unlock),
      trace)
  end
  local rare = quality == 3
  if rare and not ns.db.soulboundRare then
    return result("soulbound-future", ("wearable from level %d; rare gear needs /avb soulbound rare on")
      :format(unlock), trace)
  end
  if not futureSlot(info.equipLoc) then
    return result("soulbound-config", "no comparable slot for " .. tostring(info.equipLoc), trace)
  end
  if extra and extra.enchant then
    return result("soulbound-enchant", "enchanted gear for a later level is always held", trace)
  end
  if info.setID ~= nil then
    return result("soulbound-effect", "part of an item set, or its set state is unreadable", trace)
  end

  -- The tooltip: plain lines only (also with effects on), and the same
  -- required level as the item's data.
  local plain, plainWhy = Soulbound.PlainTooltip(item, info.name)
  if not plain then return result("soulbound-effect", plainWhy, trace) end
  local lines, problem = tooltipLines(item, info.name)
  if not lines then return result("soulbound-unknown", problem, trace) end
  local shown
  for index = 2, #lines do
    local text = lines[index].leftText
    local needs = text and tonumber(text:match("^Requires Level (%d+)$"))
    if needs then
      if needs ~= required or shown then
        return result("soulbound-unknown", ("the tooltip and item data disagree about the required level (%d, %d)")
          :format(needs, required), trace)
      end
      shown = needs
    end
  end
  if required > level and not shown then
    return result("soulbound-unknown", ("the tooltip does not show required level %d"):format(required), trace)
  end

  local cause, proof = ("requires level %d"):format(required), "item data and tooltip"
  if gate then
    local proven, by = untrained(gate, class, lines)
    if not proven then return result("soulbound-unknown", by, trace) end
    note(("%s untrained: %s; level %d from client data, not checked in game"):format(gate.name, by, gate.level))
    if gate.level >= required then
      cause, proof = ("%ss learn %s at %d"):format(class:sub(1, 1) .. class:sub(2):lower(), gate.name:lower(),
        gate.level), by
    end
    proof = proof .. "|" .. by
  end

  -- Forever Leveling BiS must be there for its wish lists. Its answers can
  -- only hold the item, never prove anything here.
  local api, version = Soulbound.Provider()
  if not api then return result("soulbound-no-provider", version, trace) end
  local held = wishHold(api, item.itemID, trace)
  if held then return held end
  note(("on no wish list (Forever Leveling BiS API version %s)"):format(tostring(version)))
  local okArrow, arrow = ask(api, "GetBagArrow", item.link)
  if not okArrow then return result("soulbound-unknown", "GetBagArrow failed", trace) end
  -- "later" (blue: an upgrade once it can be worn) and "sixty" (gold: one at
  -- level 60) both fit "not wearable yet": offered with that said, not held
  -- (1.17.0, owner's decision). They show only with their switches on in
  -- Forever Leveling BiS. No arrow may also mean off or still loading, so it
  -- is no verdict. "now" contradicts the proof above, and anything else is not
  -- understood: both hold.
  if arrow ~= nil and (secret(arrow) or not Soulbound.FUTURE_ARROWS[arrow]) then
    if not secret(arrow) and arrow == "now" then
      return result("soulbound-upgrade", 'Forever Leveling BiS shows its "now" bag arrow', trace)
    end
    return result("soulbound-unknown", "Forever Leveling BiS shows an unknown bag arrow", trace)
  end
  if arrow then note(('Forever Leveling BiS shows its "%s" bag arrow'):format(arrow)) end
  local okGain, gain, loading = ask(api, "GetGain", item.link, 1, { carried = true })
  if not okGain then return result("soulbound-unknown", "GetGain failed", trace) end
  if loading == true then return result("soulbound-pending", "Forever Leveling BiS is still loading it", trace) end
  if gain ~= nil then
    return result("soulbound-unknown", "Forever Leveling BiS judges it as wearable now", trace)
  end

  local summary = ("soulbound, NOT WEARABLE before level %d (%s; you are %d, %d levels away); UNSCORED: not a proven "
    .. "downgrade, it may be an upgrade then; vendor only (no AH value)"):format(unlock, cause, level, away)
  if rare then summary = "RARE; " .. summary end
  if arrow then summary = summary .. "; " .. Soulbound.FUTURE_ARROWS[arrow] end
  return { ok = true, trace = trace,
    future = { unlock = unlock, level = level, away = away, cause = cause, rare = rare or nil, arrow = arrow },
    summary = summary,
    comparison = table.concat({ "future", item.link, class, tostring(info.classID), tostring(info.subclassID),
      info.equipLoc, "quality " .. quality, "level " .. level, "required " .. required, "unlock " .. unlock, cause,
      proof, "arrow " .. (arrow or "none"),
      "v" .. fmt(version), "on no wish list" }, "\n") }
end

-- ============================================================================
-- Assessment
-- ============================================================================

-- A narrow exception for manual review: a plain main-hand-capable one-hander
-- versus an equipped two-handed weapon with a confirmed empty off hand. The
-- provider's scores compare individual items, NOT alternate weapon sets.
local function weaponReviewSlot(item, info)
  if info.classID ~= 2 or not (info.equipLoc == "INVTYPE_WEAPON" or info.equipLoc == "INVTYPE_WEAPONMAINHAND")
    or (item.quality ~= 1 and item.quality ~= 2) then return nil end
  local main, off = equipped(16), equipped(17)
  if not main or off ~= false or slotLocked(16) ~= false then return nil end
  local worn = ns.Api.ItemInfo(main)
  if not worn or worn.classID ~= 2 or worn.equipLoc ~= "INVTYPE_2HWEAPON" or type(worn.name) ~= "string"
    or worn.name == "" then return nil end
  return { slot = 16, offHand = false, link = main, equipLoc = worn.equipLoc, name = worn.name }
end

--- Judges a bound gear stack (already through Gear.Check and the bound
--- check). Returns a table: ok (true only for a strict non-upgrade), code and
--- detail (why it holds), summary and comparison (when ok), trace (every step,
--- for /avb upgrade). `enchant` (Soulbound.Enchant's table): score the
--- item without it. `extra` is the verified gear link metadata from Gear.Check.
function Soulbound.Assess(item, info, enchant, extra)
  local trace = {}
  local function note(text) trace[#trace + 1] = text end

  local api, version = Soulbound.Provider()
  if not api then return result("soulbound-no-provider", version, trace) end
  note(("Forever Leveling BiS API version %s"):format(tostring(version)))

  local level = type(UnitLevel) == "function" and select(2, pcall(UnitLevel, "player")) or nil
  if not finite(level) then return result("soulbound-unknown", "player level unavailable", trace) end
  if not finite(info.minLevel) then return result("soulbound-unknown", "required level unreadable", trace) end
  if info.minLevel > level then
    return result("soulbound-future", ("needs level %d (you are %d)"):format(info.minLevel, level), trace)
  end

  -- GetItemInfo's setID (16th result, documented as a nilable number): nil
  -- is no item set; a set piece, or anything unreadable, holds.
  if info.setID ~= nil then
    if finite(info.setID) then
      return result("soulbound-effect", ("part of an item set (set %s): set bonuses are not scored"):format(
        tostring(info.setID)), trace)
    end
    return result("soulbound-unknown", "item set state unreadable", trace)
  end

  -- Only the score is asked without the enchant. GetBagArrow and GetGain
  -- always get the exact bag link, so the provider can match this very copy
  -- with an off-spec line's bags or equipment set.
  local scored = item.link
  if enchant then
    note(enchantNote(enchant))
    scored = enchant.link
  end

  local plain, why, effects = Soulbound.PlainTooltip(item, info.name, enchant and enchant.line)
  if plain == nil then return result("soulbound-effect", why, trace) end
  if plain == false and not ns.db.soulboundEffects then return result("soulbound-effect", why, trace) end
  if plain then
    effects = nil
    note("tooltip: only recognised plain lines")
  else
    note("tooltip lines a score may miss (gear with effects is on): " .. table.concat(effects, " / "))
  end

  local okSpec, spec, setup, classFile = ask(api, "GetSpec")
  local playerClass
  if type(UnitClass) == "function" then
    local okClass, _, file = pcall(UnitClass, "player")
    playerClass = okClass and file or nil
  end
  if not okSpec or type(spec) ~= "string" or type(setup) ~= "string" then
    return result("soulbound-unknown", "GetSpec gave no spec and weapon setup", trace)
  end
  if type(classFile) ~= "string" or type(playerClass) ~= "string" or classFile ~= playerClass then
    return result("soulbound-unknown", "GetSpec does not answer for this character's class", trace)
  end
  if not SETUPS[setup] then return result("soulbound-config", "unknown weapon setup " .. setup, trace) end
  note(("main spec %s, weapon setup %s (%s)"):format(spec, setup, classFile))

  local okLines, lines = ask(api, "GetSpecLines")
  if not okLines or type(lines) ~= "table" or #lines < 1 then
    return result("soulbound-unknown", "GetSpecLines gave no spec lines", trace)
  end
  for i, line in ipairs(lines) do
    if type(line) ~= "table" or type(line.spec) ~= "string" or line.spec == "" or type(line.setup) ~= "string"
      or type(line.compare) ~= "string" then
      return result("soulbound-unknown", ("spec line %d is unreadable"):format(i), trace)
    end
    if not SETUPS[line.setup] then
      return result("soulbound-config", ("spec line %d has an unknown weapon setup %q"):format(i, line.setup), trace)
    end
    if not COMPARES[line.compare] then
      return result("soulbound-config", ("spec line %d compares with an unknown %q"):format(i, line.compare), trace)
    end
  end
  -- GetSpecLines must list exactly its numbered lines (no holes, no extras).
  local count = 0
  for _ in pairs(lines) do count = count + 1 end
  if count ~= #lines then return result("soulbound-unknown", "GetSpecLines has unnumbered entries", trace) end
  local main = lines[1]
  if main.spec ~= spec or main.setup ~= setup then
    return result("soulbound-config", "the main spec line does not match GetSpec", trace)
  end
  if main.compare ~= "worn" then
    return result("soulbound-config", ("the main spec line compares with %q, not the gear worn"):format(main.compare),
      trace)
  end

  local slots, slotProblem = slotsFor(info.equipLoc, setup)
  local manual
  if not slots and not enchant and not effects and extra and not extra.suffix and not extra.upgrade then
    manual = weaponReviewSlot(item, info)
    if manual and not ns.db.soulboundWeaponReview then
      note("one-hander while you wear a two-hander: /avb soulbound weapons on lists it for your own review if it "
        .. "scores lower")
      manual = nil
    elseif manual then
      slots = { manual }
      note("one-hander while you wear a two-hander: single scores do not compare whole weapon setups")
    end
  end
  if not slots then return result("soulbound-config", slotProblem, trace) end

  -- The bag arrow is an extra guard only. AVB judges gear for the
  -- character's current level (owner's request, 1.8.2): Forever Leveling
  -- BiS's gold "sixty" arrow (no upgrade now, one at level 60) is ignored and
  -- its bag switches (GetBagSettings: Bag upgrades, Level 60) are not read.
  -- "now" and "later" hold; any other answer, or a failed call, holds as
  -- unknown. The arrow is nil while Bag upgrades is off or the item loads;
  -- that proves nothing and is not needed: an upgrade now is caught by
  -- GetGain (below 0 on every spec line) and ScoreItem below, gear for a
  -- later level by its required level above, and loading by GetGain.
  local okArrow, arrow = ask(api, "GetBagArrow", item.link)
  if not okArrow then return result("soulbound-unknown", "GetBagArrow failed", trace) end
  if arrow == "now" or arrow == "later" or (manual and arrow == "sixty") then
    return result("soulbound-upgrade", ("Forever Leveling BiS shows its %q bag arrow"):format(arrow), trace)
  elseif arrow == "sixty" then
    note('level-60 ("sixty") bag arrow ignored: AVB judges gear for your current level only')
  elseif arrow ~= nil then
    return result("soulbound-unknown", ("unrecognised bag arrow %q"):format(tostring(arrow)), trace)
  end

  local held = wishHold(api, item.itemID, trace)
  if held then return held end

  -- Every spec line: a strict, finite loss over its compared gear.
  local key = { "v" .. fmt(version), item.link, "main:" .. spec .. "/" .. setup }
  if manual then key[#key + 1] = "manual weapon review at level " .. fmt(level) end
  local gains = {}
  for i, line in ipairs(lines) do
    local ok, gain, loading = ask(api, "GetGain", item.link, i, { carried = true })
    local label = ("line %d (%s, %s)"):format(i, line.spec, line.setup)
    if not ok then return result("soulbound-unknown", label .. ": GetGain failed", trace) end
    if loading == true then return result("soulbound-pending", label .. " is still loading", trace) end
    if gain == nil then
      return result("soulbound-unknown", label .. " cannot judge it (cannot be worn, filtered or not gear)", trace)
    end
    if not finite(gain) then return result("soulbound-unknown", label .. ": gain is not a number", trace) end
    if gain >= 0 then
      return result("soulbound-upgrade", ("%s: gain %s is not below 0"):format(label, short(gain)), trace)
    end
    gains[i] = gain
    note(("%s, compared with %s: gain %s"):format(label, line.compare, short(gain)))
    key[#key + 1] = table.concat({ i, line.spec, line.setup, line.compare, tostring(line.weights), fmt(gain) }, "|")
  end

  -- The main line, recomputed here against the exact equipped items.
  local compared = {}
  for _, s in ipairs(slots) do
    local okMine, mine, loadingMine = ask(api, "ScoreItem", scored, s.offHand, 1)
    if not okMine then return result("soulbound-unknown", "ScoreItem failed for the item", trace) end
    if loadingMine == true then return result("soulbound-pending", "the item's score is still loading", trace) end
    -- 0 is a score (the item adds nothing the weights value); it can only be
    -- below an equipped item's positive score. Negative, nil or not a finite
    -- number holds. GetGain must still be below 0 on every line.
    if not finite(mine) or mine < 0 then
      return result("soulbound-unknown", "the item has no score of 0 or more", trace)
    end
    local base = Soulbound.BaseLink(s.link)
    if not base then return result("soulbound-unknown", "the equipped link is unreadable", trace) end
    local okTheirs, theirs, loadingTheirs = ask(api, "ScoreItem", base, s.offHand, 1)
    local name = SLOT_NAMES[s.slot]
    if not okTheirs then return result("soulbound-unknown", "ScoreItem failed for the " .. name .. " item", trace) end
    if loadingTheirs == true then
      return result("soulbound-pending", "the " .. name .. " item's score is still loading", trace)
    end
    if not finite(theirs) or theirs <= 0 then
      return result("soulbound-unknown", "the " .. name .. " item has no positive score", trace)
    end
    note(("%s: this %s vs equipped %s %s"):format(name, short(mine), s.link, short(theirs)))
    if mine >= theirs then
      return result("soulbound-upgrade", ("scores %s, not below the equipped %s item's %s"):format(short(mine), name,
        short(theirs)), trace)
    end
    compared[#compared + 1] = ("%s %s vs %s"):format(name, short(mine), short(theirs))
    key[#key + 1] = table.concat({ s.slot, tostring(s.offHand), s.link, fmt(mine), fmt(theirs) }, "|")
  end

  if manual then
    local summary = ("manual weapon review, vendor only: scores below your %s (%s); not a proven downgrade: you may "
      .. "want it with a shield or off hand"):format(manual.name, compared[1])
    return { ok = true, manualWeapon = true, summary = summary, comparison = table.concat(key, "\n"), trace = trace,
      slots = slots, gains = gains }
  end

  local summary = ("soulbound non-upgrade, vendor only (no AH value): %s/%s %s; gain below 0 on all %d spec "
    .. "line(s) (main %s)"):format(spec, setup, table.concat(compared, ", "), #lines, short(gains[1]))
  if effects then
    summary = summary .. "; HAS EFFECTS the score may not count: " .. table.concat(effects, " / ")
    key[#key + 1] = "effects|" .. table.concat(effects, "|")
  end
  if enchant then
    summary = summary .. "; " .. enchantNote(enchant)
    key[#key + 1] = enchantKey(enchant)
  end
  return { ok = true, summary = summary, comparison = table.concat(key, "\n"), trace = trace,
    slots = slots, gains = gains, effects = effects }
end

--- The whole soulbound judgement of a bag item that passed Gear.Check
--- (`extra`: its table), for the rules and /avb upgrade alike: Assess's table,
--- with `enchant` when one is set aside. An enchant or armor kit is set aside
--- (opt-in) only once it is identified; otherwise the item holds, unscored. A
--- type this class can never use passes without a score (opt-in), and so does
--- gear it cannot wear for many levels (its own opt-in).
function Soulbound.Judge(item, info, extra)
  local enchant
  if extra and extra.enchant then
    local problem
    enchant, problem = Soulbound.Enchant(item, info, extra)
    if not enchant then return result("soulbound-enchant", problem) end
  end
  local judged = ns.db.soulboundUnusable and Soulbound.AssessUnusable(item, info, enchant)
  if (not judged or judged.ok == nil) and ns.db.soulboundFuture then
    judged = Soulbound.AssessFuture(item, info, extra)
  end
  if not judged or judged.ok == nil then judged = Soulbound.Assess(item, info, enchant, extra) end
  judged.enchant = enchant
  return judged
end

--- The equipped slots Assess scores this item for in weapon setup `setup`
--- ({ slot, name, offHand, link } each), or nil and why there are none.
function Soulbound.CompareSlots(info, setup)
  if not SETUPS[setup] then return nil, "no known weapon setup" end
  local slots, problem = slotsFor(info.equipLoc, setup)
  if not slots then return nil, problem end
  for _, s in ipairs(slots) do s.name = SLOT_NAMES[s.slot] end
  return slots
end

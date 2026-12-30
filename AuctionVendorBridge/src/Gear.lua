-- Opt-in armor and weapon selling (off by default): decides whether one bag
-- stack of gear may be considered at all. Everything uncertain holds.
--
-- Why plain links only: Auctionator's v1 link lookups key gear by item ID
-- unless the link carries a random suffix it recognises, and silently fall
-- back to the item ID's price and age when the variant has none (or while the
-- item loads). Equal link and item-ID prices therefore do not prove the price
-- belongs to the exact variant in the bags. A gear stack is considered only
-- when its link is provably the base item: no enchant, gem, suffix, unique
-- ID, upgrade, bonus or modifier fields; the variant name equals the base
-- name (the same test Auctionator uses); and its item level equals the base
-- item level. Anything else is held, never priced.
--
-- 1.8.0: one type-28 link modifier is tolerated when the stats match the
-- base item's; a random suffix may pass with `opts.suffix`, priced only by
-- Auctionator's own suffix key (Pricing.SuffixLookup); rings and necks pass
-- with `opts.jewelry` (soulbound track only); upgrade info holds unbound
-- gear only, except the exact all-zero record seen on plain Forever gear
-- (1.8.1, Gear.IsZeroUpgrade).
--
-- 1.10.0: `opts.ignoreEnchant` (soulbound track only, opt-in) sets the link's
-- enchant field aside: every other field must still be plain, and the
-- modifier's stats check uses the link without the enchant. Unbound gear never
-- gets it: Auctionator keys an enchanted link by the item ID alone, so its
-- price is a plain copy's, not the enchanted item's.
--
-- Also never sold (skipped): shirts, tabards, jewellery (except on the
-- soulbound track), trinkets, relics, cosmetic and miscellaneous armor,
-- fishing poles and other non-combat weapons. Held: items in an equipment set (or whose set membership cannot be
-- read), warbound-until-equipped items, and anything a gear safety API cannot
-- answer. The usual bound, quest, keep, refund, Polestar, Dejunk, craft guard
-- and pricing checks still run afterwards in Rules.Evaluate. Nothing here
-- guesses whether an item is an upgrade.

local _, ns = ...

local Gear = {}
ns.Gear = Gear

local function enumValue(enum, name, fallback)
  local t = type(Enum) == "table" and Enum[enum]
  local value = type(t) == "table" and t[name]
  return type(value) == "number" and value or fallback
end

local function weapon(name, fallback) return enumValue("ItemWeaponSubclass", name, fallback) end
local function armor(name, fallback) return enumValue("ItemArmorSubclass", name, fallback) end

-- Weapon subclasses that may be considered. Not listed (never sold): fishing
-- poles, generic/miscellaneous weapons (tools), and unknown subclasses.
Gear.WEAPON_SUBCLASSES = {
  [weapon("Axe1H", 0)] = true, [weapon("Axe2H", 1)] = true, [weapon("Bows", 2)] = true,
  [weapon("Guns", 3)] = true, [weapon("Mace1H", 4)] = true, [weapon("Mace2H", 5)] = true,
  [weapon("Polearm", 6)] = true, [weapon("Sword1H", 7)] = true, [weapon("Sword2H", 8)] = true,
  [weapon("Staff", 10)] = true, [weapon("Unarmed", 13)] = true, [weapon("Dagger", 15)] = true,
  [weapon("Thrown", 16)] = true, [weapon("Crossbow", 18)] = true, [weapon("Wand", 19)] = true,
}

-- Armor subclasses that may be considered. Not listed (never sold): generic
-- (shirts, tabards, rings, necklaces, trinkets, off-hand frills), cosmetic,
-- librams, idols, totems, sigils and relics.
Gear.ARMOR_SUBCLASSES = {
  [armor("Cloth", 1)] = true, [armor("Leather", 2)] = true, [armor("Mail", 3)] = true,
  [armor("Plate", 4)] = true, [armor("Shield", 6)] = true,
}

-- Jewellery: never on the priced gear track; considered only on the opt-in
-- soulbound track (Soulbound.lua compares rings with both finger slots and a
-- neck with the neck slot). Armor subclass Generic (0).
Gear.JEWELRY_LOCATIONS = { INVTYPE_FINGER = true, INVTYPE_NECK = true }
Gear.JEWELRY_SUBCLASS = armor("Generic", 0)

-- The one link modifier tolerated on otherwise plain links: type 28, seen on
-- ordinary WoW Forever gear links (live sample from an equipped Coldrage
-- Dagger: item:10761::::::::43:1488::1::1:28:5245:::::). Its meaning is not
-- documented, so it is never taken as harmless on its own: the item's name,
-- item level and stats (GetItemStats) must all equal the base item's.
Gear.TOLERATED_MODIFIER = 28

-- Equip locations that may be considered.
Gear.EQUIP_LOCATIONS = {
  INVTYPE_HEAD = true, INVTYPE_SHOULDER = true, INVTYPE_CHEST = true, INVTYPE_ROBE = true,
  INVTYPE_WAIST = true, INVTYPE_LEGS = true, INVTYPE_FEET = true, INVTYPE_WRIST = true,
  INVTYPE_HAND = true, INVTYPE_CLOAK = true, INVTYPE_WEAPON = true, INVTYPE_SHIELD = true,
  INVTYPE_2HWEAPON = true, INVTYPE_WEAPONMAINHAND = true, INVTYPE_WEAPONOFFHAND = true,
  INVTYPE_RANGED = true, INVTYPE_RANGEDRIGHT = true, INVTYPE_THROWN = true,
}

function Gear.IsGearClass(classID)
  return classID == ns.Api.CLASS.Weapon or classID == ns.Api.CLASS.Armor
end

local function empty(field)
  return field == nil or field == "" or field == "0"
end

-- Item string fields after "item": 1 itemID, 2 enchant, 3-6 gems, 7 suffix,
-- 8 unique ID, 9 link level, 10 specialization, 11 modifiers mask / upgrade
-- type, 12 item context, 13 bonus ID count, then bonus IDs, modifiers and
-- any later fields (relic bonuses, crafter, extra enchant). Link level,
-- specialization and context describe the viewer or the source, not the
-- item; every other field must be empty or 0, except one type-28 modifier
-- (see TOLERATED_MODIFIER), which only marks the link for the stats check.

--- Splits an item hyperlink: the item string's fields (after "item:") and
--- the name shown, or nil and a reason.
function Gear.LinkFields(link)
  if type(link) ~= "string" then return nil, "link unreadable" end
  local itemString, shownName = link:match("^|c[^|]+|H(item:[^|]+)|h%[(.-)%]|h|r$")
  if not itemString then
    itemString, shownName = link:match("^|H(item:[^|]+)|h%[(.-)%]|h$")
  end
  if not itemString then return nil, "link format not recognised" end
  local fields = {}
  for field in (itemString:sub(6) .. ":"):gmatch("([^:]*):") do fields[#fields + 1] = field end
  return fields, nil, shownName
end
local IGNORED_FIELDS = { [9] = true, [10] = true, [12] = true }

--- Returns true when `link` is a well-formed item hyperlink for `itemID` with
--- no variant fields; otherwise false and a reason. Also returns the name
--- shown in the link.
--- Also returns, as a fourth value, the tolerated modifier's value when the
--- link carries one (the caller must then check stats).
function Gear.IsPlainLink(link, itemID)
  local fields, problem, shownName = Gear.LinkFields(link)
  if not fields then return false, problem end
  if tonumber(fields[1]) ~= itemID or not fields[1]:match("^%d+$") then
    return false, "link item ID does not match"
  end
  -- One type-28 modifier with no bonus IDs: fields 13 (no bonus IDs), 14
  -- (one modifier), 15 (type 28), 16 (its value), then nothing.
  local modifier
  if empty(fields[13]) and fields[14] == "1" and fields[15] == tostring(Gear.TOLERATED_MODIFIER)
    and type(fields[16]) == "string" and fields[16]:match("^%d+$") then
    modifier = fields[16]
  end
  for i = 2, #fields do
    local field = fields[i]
    local tolerated = modifier and i >= 14 and i <= 16 -- checked above
    if not tolerated and not IGNORED_FIELDS[i] then
      if not empty(field) then return false, "enchant, gem, suffix, upgrade or bonus fields present" end
    elseif not tolerated and field ~= "" and not field:match("^%-?%d+$") then
      return false, "link fields not recognised"
    end
  end
  return true, nil, shownName, modifier
end

--- The link with its permanent enchant field emptied, and the enchant ID (as
--- text; nil when there is none). Armor kits, enchanting formulas, scopes and
--- the like all sit in this one field, and nothing in the link tells them
--- apart. Nil and a reason when the link or the field cannot be read. Only
--- field 2 changes; the caller still checks every other field.
function Gear.WithoutEnchant(link)
  local fields, problem = Gear.LinkFields(link)
  if not fields then return nil, problem end
  if empty(fields[2]) then return link end
  if not fields[2]:match("^[1-9]%d*$") then return nil, "enchant field not recognised" end
  local bare, n = link:gsub("|Hitem:(%d+):%d+:", "|Hitem:%1::", 1)
  if n ~= 1 then return nil, "enchant field not recognised" end
  return bare, fields[2]
end

local function statsOf(item)
  local fn = (type(C_Item) == "table" and C_Item.GetItemStats) or GetItemStats
  if type(fn) ~= "function" then return nil end
  local ok, stats = pcall(fn, item)
  if not ok or type(stats) ~= "table" then return nil end
  return stats
end

--- Whether the link's stats (GetItemStats) equal the base item's: true,
--- false, or nil when either cannot be read. Both must have at least one stat.
function Gear.SameStats(link, itemID)
  local mine = statsOf(link)
  local base = statsOf("item:" .. tostring(itemID))
  if not mine or not base or next(mine) == nil or next(base) == nil then return nil end
  for key, value in pairs(mine) do
    if type(value) ~= "number" or base[key] ~= value then return false end
  end
  for key in pairs(base) do
    if mine[key] == nil then return false end
  end
  return true
end

--- A random-suffix candidate for the opt-in suffix track: no enchant or gems,
--- and a name that is the base name plus a suffix. Returns the suffix text, or
--- nil and a reason.
function Gear.SuffixName(item)
  local fields, problem, shownName = Gear.LinkFields(item.link)
  if not fields then return nil, problem end
  if tonumber(fields[1]) ~= item.itemID or not fields[1]:match("^%d+$") then
    return nil, "link item ID does not match"
  end
  for i = 2, 6 do
    if not empty(fields[i]) then return nil, "enchanted or gemmed" end
  end
  local okName, linkName = pcall(C_Item.GetItemNameByID, item.link)
  local okBase, baseName = pcall(C_Item.GetItemNameByID, item.itemID)
  if not okName or not okBase or type(linkName) ~= "string" or type(baseName) ~= "string" then
    return nil, "item name not available"
  end
  if shownName ~= linkName or #linkName <= #baseName + 1 or linkName:sub(1, #baseName + 1) ~= baseName .. " " then
    return nil, "not a random-suffix name"
  end
  return linkName:sub(#baseName + 2)
end

local function call(t, name, ...)
  local fn = type(t) == "table" and t[name]
  if type(fn) ~= "function" then return false, "missing" end
  return pcall(fn, ...)
end

local function location(item)
  if type(ItemLocation) ~= "table" or type(ItemLocation.CreateFromBagAndSlot) ~= "function" then return nil end
  local ok, loc = pcall(ItemLocation.CreateFromBagAndSlot, ItemLocation, item.bag, item.slot)
  if ok then return loc end
  return nil
end

--- Checks a Weapon or Armor stack. Returns nil when it may continue through
--- the normal rules, or action ("skip" | "hold"), code and detail.
--- `opts.jewelry`: rings and necks pass the type check (soulbound track
--- only). `opts.suffix`: a random-suffix item may pass, priced only from
--- Auctionator's own key for that suffix (Pricing.SuffixLookup).
--- `opts.bound`: a bound item on the soulbound track (no auction price), so
--- upgrade info does not hold it.
--- `opts.ignoreEnchant`: a link whose only variant field is its enchant may
--- pass (soulbound track only). An enchanted random suffix still holds.
--- Passing returns nil, nil, nil and a table: `suffix` (the suffix text),
--- `modifier` (the tolerated modifier's value, stats matched), `upgrade`
--- (upgrade info text, bound only), `zeroUpgrade` (the all-zero record),
--- `jewelry`, and for an ignored enchant `enchant` (its ID) and `plainLink`
--- (the link without it).
function Gear.Check(item, info, opts)
  local Api = ns.Api
  opts = opts or {}
  local classID, subclassID = info.classID, info.subclassID
  local jewelry = opts.jewelry and classID == Api.CLASS.Armor and subclassID == Gear.JEWELRY_SUBCLASS
    and Gear.JEWELRY_LOCATIONS[info.equipLoc]
  if classID == Api.CLASS.Weapon and not Gear.WEAPON_SUBCLASSES[subclassID] then
    return "skip", "gear-protected", subclassID == Api.FISHING_POLE_SUBCLASS and "fishing pole" or "weapon type"
  end
  if classID == Api.CLASS.Armor and not Gear.ARMOR_SUBCLASSES[subclassID] and not jewelry then
    return "skip", "gear-protected", "armor type (shirt, tabard, jewellery, trinket, relic or cosmetic)"
  end
  if type(info.equipLoc) ~= "string" then return "hold", "gear-unknown", "equip location unreadable" end
  if not Gear.EQUIP_LOCATIONS[info.equipLoc] and not jewelry then
    return "skip", "gear-protected", info.equipLoc ~= "" and info.equipLoc or "no equip slot"
  end

  local equippable = Api.IsEquippable(item.link)
  if equippable ~= true then return "hold", "gear-unknown", "the game does not confirm it is equippable" end

  local extra = { jewelry = jewelry and true or nil }
  local plainLink = item.link
  if opts.ignoreEnchant then
    local bare, enchant = Gear.WithoutEnchant(item.link)
    if not bare then return "hold", "gear-variant", enchant end
    if enchant then
      plainLink = bare
      extra.enchant, extra.plainLink = enchant, bare
    end
  end
  local plain, why, shownName, modifier = Gear.IsPlainLink(plainLink, item.itemID)
  if not plain then
    -- SuffixName reads the item's own link, so an enchanted suffix holds.
    local suffix = opts.suffix and Gear.SuffixName(item)
    if not suffix then
      return "hold", "gear-variant", extra.enchant and ("more than its enchant: " .. why) or why
    end
    extra.suffix = suffix
  end
  if modifier then
    local same = Gear.SameStats(plainLink, item.itemID)
    if same == nil then return "hold", "gear-unknown", "item stats not available to check the link's modifier" end
    if not same then return "hold", "gear-variant", "link modifier changes the item's stats" end
    extra.modifier = modifier
  end

  -- Auctionator's own identity test: the variant's name equals the base name.
  local okName, linkName = call(C_Item, "GetItemNameByID", item.link)
  local okBase, baseName = call(C_Item, "GetItemNameByID", item.itemID)
  if not okName or not okBase or type(linkName) ~= "string" or type(baseName) ~= "string" then
    return "hold", "gear-unknown", "item name not available"
  end
  if extra.suffix then
    if linkName ~= baseName .. " " .. extra.suffix or info.name ~= linkName then
      return "hold", "gear-variant", "suffix name does not match the base item"
    end
  elseif linkName ~= baseName or info.name ~= baseName or shownName ~= baseName then
    return "hold", "gear-variant", "name differs from the base item"
  end

  local okLevel, linkLevel = call(C_Item, "GetDetailedItemLevelInfo", item.link)
  local okBaseLevel, baseLevel = call(C_Item, "GetDetailedItemLevelInfo", item.itemID)
  if not okLevel or not okBaseLevel or type(linkLevel) ~= "number" or type(baseLevel) ~= "number" then
    return "hold", "gear-unknown", "item level not available"
  end
  if linkLevel ~= baseLevel then return "hold", "gear-variant", "item level differs from the base item" end

  local okUpgrade, upgrade = call(C_Item, "GetItemUpgradeInfo", item.link)
  if not okUpgrade then return "hold", "gear-unknown", "upgrade state not available" end
  if upgrade ~= nil and Gear.IsZeroUpgrade(upgrade) then
    -- Observed live on plain WoW Forever gear (Enduring Boots 14762, unbound;
    -- Vorrel's Boots, soulbound): exactly { currentLevel = 0, maxLevel = 0,
    -- maxItemLevel = 0 }, with name, item level and stats equal to the base
    -- item's. Only that exact record passes, noted in the row.
    extra.zeroUpgrade = true
  elseif upgrade ~= nil then
    -- Any other answer: an upgrade state, or fields whose meaning on Forever
    -- is not verified. A priced item holds (Auctionator prices the item ID,
    -- not this state); on the soulbound track Forever Leveling BiS scores
    -- the exact link and the item level already equals the base, so it may
    -- continue, noted.
    local text = Gear.UpgradeText(upgrade)
    if not opts.bound then return "hold", "gear-variant", "upgrade info present (" .. text .. ")" end
    extra.upgrade = text
  end

  local okCosmetic, cosmetic = call(C_Item, "IsCosmeticItem", item.link)
  if not okCosmetic or type(cosmetic) ~= "boolean" then
    return "hold", "gear-unknown", "cosmetic state not available"
  end
  if cosmetic then return "skip", "gear-protected", "cosmetic" end

  local okSet, inSet = call(C_Container, "GetContainerItemEquipmentSetInfo", item.bag, item.slot)
  if not okSet or type(inSet) ~= "boolean" then return "hold", "equipment-set-unknown" end
  if inSet then return "hold", "equipment-set" end

  local loc = location(item)
  if loc == nil then return "hold", "gear-unknown", "item location not available" end
  local okWarbound, warbound = call(C_Item, "IsBoundToAccountUntilEquip", loc)
  if not okWarbound or type(warbound) ~= "boolean" then
    return "hold", "gear-unknown", "warbound state not available"
  end
  if warbound then return "hold", "bound", "warbound until equipped" end
  return nil, nil, nil, extra
end

local UPGRADE_FIELDS = { "currentLevel", "maxLevel", "maxItemLevel", "trackString", "trackStringID" }
local ZERO_FIELDS = { currentLevel = true, maxLevel = true, maxItemLevel = true }

--- True only for the exact all-zero upgrade record seen on plain WoW Forever
--- gear: a table holding currentLevel, maxLevel and maxItemLevel, each the
--- number 0, and nothing else (no track string or ID, no other key). Any
--- other answer is not judged here. Fields must be the table's own (rawget),
--- not inherited through a metatable.
function Gear.IsZeroUpgrade(upgrade)
  if type(upgrade) ~= "table" then return false end
  local ok, result = pcall(function()
    for key, value in pairs(upgrade) do
      if not ZERO_FIELDS[key] or value ~= 0 then return false end
    end
    for key in pairs(ZERO_FIELDS) do
      if rawget(upgrade, key) ~= 0 then return false end
    end
    return true
  end)
  return ok and result == true
end

--- GetItemUpgradeInfo's answer as text, for review details and /avb gearinfo:
--- the documented fields first, then any other key, so nothing is hidden.
function Gear.UpgradeText(upgrade)
  if type(upgrade) ~= "table" then return type(upgrade) end
  local parts, known = {}, {}
  for _, key in ipairs(UPGRADE_FIELDS) do
    known[key] = true
    if upgrade[key] ~= nil then parts[#parts + 1] = key .. " " .. tostring(upgrade[key]) end
  end
  local others = {}
  local ok = pcall(function()
    for key, value in pairs(upgrade) do
      if not known[key] then others[#others + 1] = tostring(key) .. " " .. tostring(value) end
    end
  end)
  if not ok then others[#others + 1] = "unreadable fields" end
  table.sort(others)
  for _, part in ipairs(others) do parts[#parts + 1] = part end
  return #parts > 0 and table.concat(parts, ", ") or "no readable fields"
end

--- Whether the item is warbound until equipped: true, false or nil (unknown).
function Gear.IsWarbound(item)
  local loc = location(item)
  if loc == nil then return nil end
  local ok, warbound = call(C_Item, "IsBoundToAccountUntilEquip", loc)
  if not ok or type(warbound) ~= "boolean" then return nil end
  return warbound
end

-- Opt-in, per character: mana potions (1.11.0). A potion passes only when
-- three independent facts agree: its item subclass is Potions, its use spell
-- is one of the spells below, and its English bag tooltip says nothing but
-- "Restores N mana". Everything else holds: potions that also restore health,
-- any other effect or restriction, and anything missing or unreadable. The
-- item's name is never evidence.
local _, ns = ...
local Mana = {}
ns.Mana = Mana

Mana.SUBCLASS = 1 -- Consumable: Potions

-- "Restore Mana" use spells whose only effect, in WoW Forever's own tables
-- (build 1.60.1.71619, SpellEffect), is Energize (30) with power type mana.
Mana.SPELL_NAME = "Restore Mana"
Mana.SPELLS = {
  [437] = true,   -- Minor Mana Potion
  [438] = true,   -- Lesser Mana Potion
  [2023] = true,  -- Mana Potion
  [11903] = true, -- Greater Mana Potion
  [17530] = true, -- Superior Mana Potion
  [17531] = true, -- Major Mana Potion
}

-- Classes with no mana at all. Others may turn the option on, with a note.
-- On a profile that began with 1.17.0 or later (db.manaAuto) these start on.
local NO_MANA = { WARRIOR = true, ROGUE = true }

-- Saved instead of a class when a character on such a profile turned it off.
Mana.OFF = "OFF"

-- Tooltip lines that say nothing about an effect.
local PLAIN = {
  [""] = true, Soulbound = true, ["Binds when picked up"] = true, ["Binds when equipped"] = true,
  ["Bind on Pickup"] = true, ["Bind on Equip"] = true, Unique = true, ["Crafting Reagent"] = true,
  ["Sell Price"] = true, ["Sell Price:"] = true,
}
local UNITS = { sec = true, min = true, hr = true, hour = true, hours = true }

local function secret(value)
  return type(issecretvalue) == "function" and issecretvalue(value)
end

local function quoted(value)
  value = tostring(value)
  return '"' .. (#value > 90 and value:sub(1, 90) .. "..." or value) .. '"'
end

-- "2 Min", "1 Min, 30 Sec": only counts of time units.
local function duration(value)
  local rest = value:gsub(",", "") .. " "
  repeat
    local unit, after = rest:match("^%d+ (%a+) (.*)$")
    if not unit or not UNITS[unit:lower()] then return false end
    rest = after
  until rest == ""
  return true
end

local function manaOnly(value)
  local after = value:match("^Use: Restores %d[%d,]* mana%.(.*)$")
    or value:match("^Use: Restores %d[%d,]* to %d[%d,]* mana%.(.*)$")
  if not after then return false end
  if after == "" then return true end
  local cooldown = after:match("^%s+%((.+) Cooldown%)$")
  return cooldown ~= nil and duration(cooldown)
end

local function plain(value)
  if PLAIN[value] or value:match("^Requires Level %d+$") or value:match("^Item Level %d+$") then return true end
  local left = value:match("^Cooldown remaining: (.+)$")
  return left ~= nil and duration(left)
end

local function classify(item, info)
  if info.classID ~= ns.Api.CLASS.Consumable or info.subclassID ~= Mana.SUBCLASS then
    return nil, "not in the Potions subclass"
  end
  if type(GetLocale) ~= "function" then return nil, "client language unavailable" end
  local locale = GetLocale()
  if locale ~= "enUS" and locale ~= "enGB" then return nil, "mana potion recognition requires an English client" end

  if type(C_Item) ~= "table" or type(C_Item.GetItemSpell) ~= "function" then return nil, "use spell unavailable" end
  local spell, spellID = C_Item.GetItemSpell(item.link)
  if secret(spell) or secret(spellID) or type(spell) ~= "string" or type(spellID) ~= "number" then
    return nil, "use spell unavailable"
  end
  if not Mana.SPELLS[spellID] or spell ~= Mana.SPELL_NAME then
    return nil, ("its use spell %s (%s) is not a known mana-only potion spell"):format(quoted(spell),
      tostring(spellID))
  end

  if type(C_TooltipInfo) ~= "table" or type(C_TooltipInfo.GetBagItem) ~= "function" then
    return nil, "item tooltip unavailable"
  end
  local data = C_TooltipInfo.GetBagItem(item.bag, item.slot)
  if secret(data) or type(data) ~= "table" or secret(data.lines) or type(data.lines) ~= "table" then
    return nil, "item tooltip unavailable"
  end
  local lines, count = data.lines, 0
  for _ in pairs(lines) do count = count + 1 end
  local uses = 0
  for index = 1, count do -- a gap in the list ends as an unreadable line
    local line = lines[index]
    if secret(line) or type(line) ~= "table" then return nil, "item tooltip unreadable" end
    local left, right = line.leftText, line.rightText
    if secret(left) or secret(right) or (left ~= nil and type(left) ~= "string")
      or (right ~= nil and type(right) ~= "string") then
      return nil, "item tooltip unreadable"
    end
    if index == 1 then
      if type(info.name) ~= "string" or info.name == "" or left ~= info.name then
        return nil, "item tooltip missing or does not match the item"
      end
    elseif left and left:match("^Use:") then
      if not manaOnly(left) then return nil, "its use text is not only mana: " .. quoted(left) end
      uses = uses + 1
    elseif left and not plain(left) then
      return nil, "unrecognised tooltip line " .. quoted(left)
    end
    if right ~= nil and right ~= "" then return nil, "unrecognised tooltip text " .. quoted(right) end
  end
  if uses ~= 1 then return nil, "its tooltip does not show exactly one use" end
  return true
end

--- True when the bag item is proven to be a potion that restores mana and
--- does nothing else; otherwise nil and why not.
function Mana.IsManaOnly(item, info)
  local ok, result, reason = pcall(classify, item, info)
  if not ok then return nil, "item tooltip or use spell could not be read" end
  return result, reason
end

--- Whether this character opted in. False and a reason when not, or when the
--- character or its class cannot be read. The saved class must still match,
--- so a new character that reuses the name starts with the option off. With
--- db.manaAuto, a character that never chose is on if its class has no mana.
function Mana.Enabled()
  local character = ns.Api.CharacterKey()
  if not character then return false, "this character's name is unreadable" end
  local saved = ns.db.manaPotions[character]
  if saved == Mana.OFF or not saved and not ns.db.manaAuto then return false, "off for this character" end
  local class = ns.Api.PlayerClass()
  if not class then return false, "this character's class is unreadable" end
  if not saved then
    if NO_MANA[class] then return true end
    return false, "off for this character: its class may need them"
  end
  if class ~= saved then return false, "turned on for another class with this character's name" end
  return true
end

--- Turns the option on or off for this character only. Returns true, or nil
--- and why it cannot.
function Mana.Set(on)
  local character = ns.Api.CharacterKey()
  if not character then return nil, "this character's name is unreadable" end
  local class
  if on then
    class = ns.Api.PlayerClass()
    if not class then return nil, "this character's class is unreadable" end
  end
  ns.db.manaPotions[character] = class or ns.db.manaAuto and Mana.OFF or nil
  return true
end

--- True when this character's class uses mana (or that cannot be told).
function Mana.ClassUsesMana()
  return not NO_MANA[ns.Api.PlayerClass() or ""]
end

--- The state in words, for /avb status and /avb mana.
function Mana.State()
  local on, why = Mana.Enabled()
  local others, character = 0, ns.Api.CharacterKey()
  for key, saved in pairs(ns.db.manaPotions) do
    if key ~= character and saved ~= Mana.OFF then others = others + 1 end
  end
  return (on and "on for this character only" or ("off (" .. why .. ")"))
    .. (others > 0 and ("; also saved for %s"):format(ns.count(others, "other character")) or "")
end

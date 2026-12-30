-- Conservative, opt-in identification of plain food/drink. A Food/Drink use
-- spell AND an exact restoration-only English tooltip are required. Unknown,
-- unavailable or unrecognized data stays held; a name/subclass alone is not
-- evidence that an item lacks an XP or Well Fed effect.
local _, ns = ...
local Food = {}
ns.Food = Food

local function secret(value)
  return type(issecretvalue) == "function" and issecretvalue(value)
end

local function classify(item, info)
  if info.subclassID ~= 5 then return nil, "not a confirmed food/drink subclass" end
  if type(GetLocale) ~= "function" then return nil, "client language unavailable" end
  local locale = GetLocale()
  if locale ~= "enUS" and locale ~= "enGB" then return nil, "plain food recognition requires an English client" end
  if type(C_Item) ~= "table" or type(C_Item.GetItemSpell) ~= "function"
    or type(C_Spell) ~= "table" or type(C_Spell.GetSpellName) ~= "function" then
    return nil, "food use spell unavailable"
  end
  local spell, spellID = C_Item.GetItemSpell(item.link)
  local food, drink = C_Spell.GetSpellName(433), C_Spell.GetSpellName(430)
  if secret(spell) or secret(spellID) or secret(food) or secret(drink) or type(spell) ~= "string" or spell == ""
    or type(spellID) ~= "number" or type(food) ~= "string" or food == ""
    or type(drink) ~= "string" or drink == "" then
    return nil, "food use spell unavailable"
  end
  if spell ~= food and spell ~= drink then return nil, "not a confirmed plain food/drink spell" end
  if type(C_TooltipInfo) ~= "table" or type(C_TooltipInfo.GetBagItem) ~= "function" then
    return nil, "item tooltip unavailable"
  end
  local data = C_TooltipInfo.GetBagItem(item.bag, item.slot)
  if type(data) ~= "table" or secret(data) or type(data.lines) ~= "table" or secret(data.lines) then
    return nil, "item tooltip unavailable"
  end
  local first = data.lines[1]
  if type(first) ~= "table" or secret(first) or secret(first.leftText) or secret(info.name)
    or type(first.leftText) ~= "string" or type(info.name) ~= "string" or first.leftText ~= info.name then
    return nil, "item tooltip missing or does not match the item"
  end
  local plain, uses = false, 0
  for index, line in ipairs(data.lines) do
    if type(line) ~= "table" or secret(line) then return nil, "item tooltip unreadable" end
    for _, key in ipairs({ "leftText", "rightText" }) do
      local text = line[key]
      if secret(text) or (text ~= nil and type(text) ~= "string") then return nil, "item tooltip unreadable" end
      if type(text) == "string" then
        local lower = text:lower()
        if lower:find("well fed", 1, true) or lower:find("well%-fed")
          or lower:find("experience", 1, true) or lower:find("%f[%a]xp%f[%A]") then
          return false, "XP or Well Fed effect"
        end
        if index == 1 and key == "leftText" then
          if text ~= info.name then return nil, "item tooltip title changed" end
        elseif key == "leftText" and text:match("^Use:") then
          uses = uses + 1
          if (spell == food and text:match("^Use: Restores %d[%d,%.]* health over %d+ sec%.%s+"
              .. "Must remain seated while eating%.$"))
            or (spell == drink and text:match("^Use: Restores %d[%d,%.]* mana over %d+ sec%.%s+"
              .. "Must remain seated while drinking%.$")) then
            plain = true
          end
        elseif text ~= "" and not (key == "leftText" and (text:match("^Requires Level %d+$")
          or text:match("^Item Level %d+$") or text == "Soulbound" or text == "Bind on Pickup"
          or text == "Bind on Equip" or text == "Unique" or text == "Conjured Item"
          or text == "Sell Price:")) then
          return nil, "unrecognized additional tooltip text"
        end
      end
    end
  end
  if uses ~= 1 or not plain then return nil, "not confirmed as plain food or drink" end
  return true
end

function Food.IsPlain(item, info)
  local ok, result, reason = pcall(classify, item, info)
  if not ok then return nil, "item tooltip or spell could not be read" end
  return result, reason
end

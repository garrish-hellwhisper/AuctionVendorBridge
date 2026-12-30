-- Class talents (1.12.0): which spells are talents of this character's class.
--
-- Switching specs makes the game report talents as learned spells, and most
-- passive ones are not in the spellbook. Talents.Find answers from the game's
-- own talent tree instead: the tree lists every talent of the class, taken or
-- not, so the answer is the same before, during and after a switch. Nothing
-- here looks at whether a switch is happening.
--
-- It only ever says "this exact spell is a talent". Every missing, failing,
-- secret or malformed answer means "not shown", never "yes". Only class
-- talent configs count (Combat, or Forever's own CamelotCombat, as named by
-- the client): professions can have talent trees too.
--
-- Forever's own talent window finds each spec group's config with
-- C_SpecializationInfo.GetCombatConfigIDForSpecGroup.

local _, ns = ...

local Talents = {}
ns.Talents = Talents

-- Far above anything real: a broken answer must not freeze the game.
local MAX_GROUPS, MAX_TREES, MAX_NODES, MAX_ENTRIES = 4, 4, 500, 20

local function secret(value)
  return type(issecretvalue) == "function" and issecretvalue(value)
end

-- A whole number above 0, or nil.
local function id(value)
  if secret(value) then return nil end
  local n = ns.toInteger(value)
  return n and n > 0 and n or nil
end

local function list(value)
  return not secret(value) and type(value) == "table" and value or nil
end

-- The first return of api[name](...), or nil when missing or failing.
local function ask(api, name, ...)
  if type(api) ~= "table" or type(api[name]) ~= "function" then return nil end
  local ok, value = pcall(api[name], ...)
  if ok then return value end
end

-- The character's combat configs, the active spec group's first:
-- { { config = ID, group = spec group or nil }, ... }.
local function configs()
  local out, seen = {}, {}
  local function add(config, group)
    config = id(config)
    if config and not seen[config] then
      seen[config] = true
      out[#out + 1] = { config = config, group = group }
    end
  end
  local spec = C_SpecializationInfo
  local active = id(ask(spec, "GetActiveSpecGroup"))
  local count = id(ask(_G, "GetNumSpecGroups")) or 1
  if active then add(ask(spec, "GetCombatConfigIDForSpecGroup", active), active) end
  for group = 1, math.min(count, MAX_GROUPS) do
    add(ask(spec, "GetCombatConfigIDForSpecGroup", group), group)
  end
  add(ask(C_ClassTalents, "GetActiveConfigID"))
  return out
end

-- Looks for the spell in one config's trees. Returns the place or nil;
-- counts what was read in `seen`.
local function search(config, spellID, classTypes, seen)
  local traits = C_Traits
  local info = list(ask(traits, "GetConfigInfo", config))
  if not info or id(info.ID) ~= config or not id(info.type) then return nil end
  if not classTypes[info.type] then
    seen.otherType = info.type
    return nil
  end
  local trees = list(info.treeIDs) or {}
  for t = 1, math.min(#trees, MAX_TREES) do
    local tree = id(trees[t])
    local nodes = tree and list(ask(traits, "GetTreeNodes", tree)) or {}
    for n = 1, math.min(#nodes, MAX_NODES) do
      local node = id(nodes[n])
      local nodeInfo = node and list(ask(traits, "GetNodeInfo", config, node))
      -- A node this config cannot show answers with ID 0.
      local entries = nodeInfo and id(nodeInfo.ID) == node and list(nodeInfo.entryIDs) or {}
      for e = 1, math.min(#entries, MAX_ENTRIES) do
        local entry = id(entries[e])
        local entryInfo = entry and list(ask(traits, "GetEntryInfo", config, entry))
        local definition = entryInfo and id(entryInfo.definitionID)
        local definitionInfo = definition and list(ask(traits, "GetDefinitionInfo", definition))
        local spell = definitionInfo and id(definitionInfo.spellID)
        if spell then seen.talents = seen.talents + 1 end
        if spell and spell == spellID then
          return { tree = tree, node = node, definition = definition, config = config }
        end
      end
    end
  end
  return nil
end

--- Where the spell sits in the character's own class talent tree:
--- { tree, node, definition, config, group? }. Nil and why when it is not
--- there or that cannot be read.
function Talents.Find(spellID)
  local kinds = type(Enum) == "table" and list(Enum.TraitConfigType) or {}
  local classTypes = {}
  for _, name in ipairs({ "Combat", "CamelotCombat" }) do
    local value = id(kinds[name])
    if value then classTypes[value] = true end
  end
  if next(classTypes) == nil then return nil, "talent trees unavailable" end
  local all, seen = configs(), { talents = 0 }
  if #all == 0 then return nil, "the game named no talent config" end
  for _, each in ipairs(all) do
    local place = search(each.config, spellID, classTypes, seen)
    if place then
      place.group = each.group
      return place
    end
  end
  if seen.talents == 0 then
    return nil, seen.otherType and ("talent config of type %d is not used"):format(seen.otherType)
      or "talent tree unreadable"
  end
  return nil, ("not among the %d talents read"):format(seen.talents)
end

--- What C_Spell.IsClassTalentSpell says: true, false or nil. Shown by
--- `/avb craft spell` only; it decides nothing.
function Talents.ClientSays(spellID)
  local answer = ask(C_Spell, "IsClassTalentSpell", spellID)
  if secret(answer) or type(answer) ~= "boolean" then return nil end
  return answer
end

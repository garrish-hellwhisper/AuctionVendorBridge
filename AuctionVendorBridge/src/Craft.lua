-- Craft supply guard.
--
-- What it can and cannot know: it records the reagents of recipes the
-- character has learned *now*. It does not know which supplies you plan to
-- use for recipes you have not learned yet (for example while leveling
-- Engineering or Tailoring). Put those on the keep list.
--
-- Two protections:
--
-- 1. Recorded reagents (account-wide). Every profession window scan records
--    the reagents it can read. Those items are held in every mode unless they
--    are on the allow list. The record only grows. A character can leave the
--    other characters' recipes out (`/avb craft alts off`, "Other characters"
--    below): what only they use then counts as outgrown, not as unrecorded.
--
-- 2. Coverage (per character). An item that is not a recorded reagent is
--    released only when the character's learned recipes are all recorded:
--      * the character's professions can be read now (profession identity);
--      * its crafting professions are known: detected (nothing declared,
--        since 1.14.0: every profession GetProfessions reports says whether it
--        crafts, and at least one does), or declared by the owner
--        (`/avb craft professions Tailoring, Cooking`; every profession the
--        game reports that can craft, or might, must be declared);
--      * each of those professions' latest scan is complete and was made with
--        the same professions the character has now, and no recipe was learned
--        since;
--      * or the owner declared `/avb craft none`, the character still has the
--        professions it had then, and none of them can craft;
--      * no stored scan of any other profession found reagents or was
--        incomplete (an incomplete scan may have hidden reagents).
--    Anything else holds the item; the owner can still allow single items.
--
-- A learned recipe holds the character until a complete scan lists it, and
-- a learned spell marks only the scans it may affect ("Learned recipes and
-- spells" below). Gray tiers hold only while the skill rank has not dropped
-- below the rank they were read at (Craft.Model).
--
-- A scan is complete only with positive evidence: the window is known to be
-- the character's own, every row, learned flag and reagent can be read, and
-- the list is unfiltered. Missing or failing APIs make a scan incomplete, never
-- complete. A window without learned recipes is incomplete too, except where
-- the whole recipe list is known in advance ("Empty windows" below).
--
-- Profession identity:
--   * GetProfessions() and GetProfessionInfo(index) (used by WoW Forever's own
--     Blizzard_Professions UI): name and skill line of every profession, and
--     C_TradeSkillUI.CanTradeSkillShowCraftingUI() on each of its spellbook
--     abilities (numSpells slots after spellOffset) tells whether it can craft;
--   * otherwise GetNumSkillLines()/GetSkillLineInfo(): every skill line name,
--     used only to notice changes (it cannot tell professions apart).
--   If neither can be read, coverage is unknown and items are held.
--
-- Window APIs, all presence-gated:
--   modern (WoW Forever's profession UI is the retail-style one): C_TradeSkillUI
--     .IsTradeSkillReady, GetBaseProfessionInfo, IsTradeSkillLinked,
--     IsTradeSkillGuild, IsNPCCrafting (all three required), and optionally
--     IsTradeSkillGuildMember and IsRuneforging; recipes from GetAllRecipeIDs
--     (unfiltered; NOT verified to exist on Forever), GetRecipeInfo (learned is
--     a non-nilable bool in Forever's TradeSkillUITypes docs) and
--     GetRecipeSchematic (CraftingReagent = { itemID?, currencyID? }); recipe
--     ownership from GetProfessionInfoByRecipeID, and data currency from
--     IsDataSourceChanging and ProfessionInfo.sourceCounter (see
--     scanModernTradeSkill).
--   classic: GetTradeSkillLine, GetNumTradeSkills, GetTradeSkillInfo,
--     GetTradeSkillRecipeLink (optional; only to find learned recipes),
--     GetTradeSkillNumReagents, GetTradeSkillReagentItemLink, filter getters,
--     and GetCraft* for the old craft window.

local _, ns = ...

local Craft = {}
ns.Craft = Craft

-- Which window each event scans.
Craft.SCAN_EVENTS = {
  TRADE_SKILL_SHOW = "tradeskill",
  TRADE_SKILL_UPDATE = "tradeskill",
  TRADE_SKILL_LIST_UPDATE = "tradeskill",
  TRADE_SKILL_DATA_SOURCE_CHANGED = "tradeskill",
  CRAFT_SHOW = "craft",
  CRAFT_UPDATE = "craft",
}

-- Stored with every scan. Saved scans from other versions are never complete
-- (version 1 trusted the recipe list without checking its profession).
Craft.SCAN_VERSION = 4

-- Learn events, and what their first argument is (see "Learned recipes and
-- spells" below). Forever 1.60.1's API docs give NEW_RECIPE_LEARNED(recipeID,
-- recipeLevel?, baseRecipeID?) and LEARNED_SPELL_IN_SKILL_LINE(spellID,
-- skillLineIndex, isGuildPerkSpell); the 11.0 transition guide in its UI
-- source names that the replacement of LEARNED_SPELL_IN_TAB, which is still
-- registered for older clients (registration is pcall-guarded). Profession
-- changes are noticed by comparing identities instead.
Craft.LEARN_EVENTS = { NEW_RECIPE_LEARNED = "recipe", LEARNED_SPELL_IN_SKILL_LINE = "spell",
  LEARNED_SPELL_IN_TAB = "spell" }
Craft.STALE_EVENTS = Craft.LEARN_EVENTS

-- Events after which profession skill ranks may differ (Craft.NoteRanks).
Craft.SKILL_EVENTS = { SKILL_LINES_CHANGED = true }

-- Classic recipe row types. Anything else makes a scan incomplete. The
-- colour types say whether a recipe can still give skill-ups: "trivial" is
-- gray; optimal/medium/easy/difficult are active; anything else is uncertain.
local HEADER_TYPES = { header = true, subheader = true }
local RECIPE_TYPES = { optimal = true, medium = true, easy = true, trivial = true, difficult = true, used = true }
local CLASSIC_TIERS = { optimal = "a", medium = "a", easy = "a", difficult = "a", trivial = "t" }

local function positive(value)
  local n = ns.toInteger(value)
  return n and n > 0 and n or nil
end

local function call(fn, ...)
  if type(fn) ~= "function" then return false end
  return pcall(fn, ...)
end

local function professionKey(name)
  return type(name) == "string" and name:lower():gsub("^%s+", ""):gsub("%s+$", "") or nil
end
Craft.ProfessionKey = professionKey

local function sortedKeys(set)
  local keys = {}
  for key in pairs(set) do keys[#keys + 1] = key end
  table.sort(keys)
  return keys
end

-- ============================================================================
-- Profession identity
-- ============================================================================

-- Upper bound on ability slots read per profession; a larger count is invalid.
Craft.MAX_PROFESSION_ABILITIES = 32

-- Whether a profession can open a crafting window, from its spellbook
-- abilities (slots offset+1 .. offset+numAbilities, as GetProfessionInfo
-- reports them). The first ability can be a passive, so every slot is read:
-- true if any ability confirms a crafting UI, false only if every ability
-- confirms none, nil when a count is invalid or any slot cannot be read.
local function canCraft(spellOffset, numAbilities)
  spellOffset, numAbilities = ns.toInteger(spellOffset), ns.toInteger(numAbilities)
  if not spellOffset or spellOffset < 0 or not numAbilities or numAbilities < 1
    or numAbilities > Craft.MAX_PROFESSION_ABILITIES then
    return nil
  end
  local spellBook = type(C_SpellBook) == "table" and C_SpellBook.GetSpellBookItemInfo
  local bank = type(Enum) == "table" and type(Enum.SpellBookSpellBank) == "table" and Enum.SpellBookSpellBank.Player
  local canShow = type(C_TradeSkillUI) == "table" and C_TradeSkillUI.CanTradeSkillShowCraftingUI
  if type(spellBook) ~= "function" or bank == nil or type(canShow) ~= "function" then return nil end
  local unknown = false
  for slot = spellOffset + 1, spellOffset + numAbilities do
    -- GetSpellBookItemInfo may return nothing; spellID is nil for non-spells.
    local ok, info = pcall(spellBook, slot, bank)
    local spellID = ok and type(info) == "table" and ns.toInteger(info.spellID) or nil
    if not spellID then
      unknown = true
    else
      local okShow, result = pcall(canShow, spellID)
      if okShow and result == true then return true end
      if not okShow or result ~= false then unknown = true end
    end
  end
  if unknown then return nil end
  return false
end

local function modernProfessions()
  local values = { call(GetProfessions) }
  if not values[1] then return nil, "GetProfessions unavailable" end
  if type(GetProfessionInfo) ~= "function" then return nil, "GetProfessionInfo unavailable" end
  local list, parts = {}, {}
  -- GetProfessions returns up to seven indices (two primary, then secondary); nil marks an empty slot.
  for i = 2, 8 do
    local index = values[i]
    if index ~= nil then
      -- name, texture, rank, maxRank, numSpells, spellOffset, skillLine, rankModifier, ...
      local ok, name, _, rank, _, numSpells, spellOffset, skillLine = pcall(GetProfessionInfo, index)
      if not ok or type(name) ~= "string" or name == "" or type(skillLine) ~= "number" then
        return nil, "GetProfessionInfo failed"
      end
      local key = professionKey(name)
      list[#list + 1] = { key = key, name = name, skillLine = skillLine, rank = rank,
        spellOffset = spellOffset, numSpells = numSpells, crafting = canCraft(spellOffset, numSpells) }
      parts[#parts + 1] = skillLine .. ":" .. key
    end
  end
  table.sort(parts)
  return { source = "professions", list = list, fingerprint = "p|" .. table.concat(parts, ",") }
end

local function skillLineIdentity()
  local okCount, count = call(GetNumSkillLines)
  if not okCount or type(count) ~= "number" or count < 0 or type(GetSkillLineInfo) ~= "function" then
    return nil, "skill lines unavailable"
  end
  local names, ranks = {}, {}
  for i = 1, count do
    local ok, name, isHeader, _, rank = pcall(GetSkillLineInfo, i)
    if not ok or type(name) ~= "string" then return nil, "GetSkillLineInfo failed" end
    names[#names + 1] = (isHeader and "h:" or "s:") .. name:lower()
    if not isHeader then ranks[name:lower()] = rank end
  end
  table.sort(names)
  return { source = "skilllines", ranks = ranks, fingerprint = "s|" .. table.concat(names, ",") }
end

--- Returns the character's profession identity, or nil and a reason.
function Craft.Identity()
  -- Fall back to skill lines only on clients without GetProfessions; a
  -- GetProfessions that exists but fails is unknown, not "use something weaker".
  if type(GetProfessions) == "function" then return modernProfessions() end
  return skillLineIdentity()
end

-- A skill as { b = base rank, e = base rank + modifier }, or nil when either
-- part is not a number (a missing modifier is unknown, not zero).
local function rankOf(rank, modifier)
  rank, modifier = ns.toInteger(rank), ns.toInteger(modifier)
  if not rank or rank < 0 or not modifier then return nil end
  return { b = rank, e = rank + modifier }
end

--- This character's profession skill ranks by profession key (false when one
--- cannot be read), from GetProfessionInfo (rank and rankModifier, the 3rd
--- and 8th returns, as Forever's ProfessionsBook reads them) or, on clients
--- without GetProfessions, GetSkillLineInfo (rank and modifier, the 4th and
--- 6th returns). Nil when the professions cannot be read.
function Craft.Ranks()
  local ranks = {}
  if type(GetProfessions) == "function" then
    local values = { call(GetProfessions) }
    if not values[1] or type(GetProfessionInfo) ~= "function" then return nil end
    for i = 2, 8 do
      local index = values[i]
      if index ~= nil then
        local ok, name, _, rank, _, _, _, _, modifier = pcall(GetProfessionInfo, index)
        if not ok or type(name) ~= "string" or name == "" then return nil end
        ranks[professionKey(name)] = rankOf(rank, modifier) or false
      end
    end
    return ranks
  end
  local okCount, count = call(GetNumSkillLines)
  if not okCount or type(count) ~= "number" or count < 0 or type(GetSkillLineInfo) ~= "function" then return nil end
  for i = 1, count do
    local ok, name, isHeader, _, rank, _, modifier = pcall(GetSkillLineInfo, i)
    if not ok or type(name) ~= "string" then return nil end
    if not isHeader then ranks[professionKey(name)] = rankOf(rank, modifier) or false end
  end
  return ranks
end

-- ============================================================================
-- Scan results
-- ============================================================================

local function newResult(kind)
  return { kind = kind, recipes = 0, found = {}, foundCount = 0, problems = {}, ownerProblems = {}, graph = {},
    seenIDs = {} }
end

-- One learned recipe in a scan's graph: tier "a" (active: can still give
-- skill-ups), "t" (gray: confirmed trivial) or "u" (uncertain, treated as
-- active); its output item when it makes one; its item reagents.
local function newRecipe(result)
  local entry = { t = "u", r = {} }
  result.graph[#result.graph + 1] = entry
  return entry
end

-- A gray recipe whose output cannot be read might feed an active one, so it
-- cannot release its reagents: it becomes uncertain.
local function settleRecipe(entry, tier, output, noOutput)
  entry.o = output
  if tier == "t" and not output and not noOutput then tier = "u" end
  entry.t = tier or "u"
end

local function addTo(list, text)
  for _, existing in ipairs(list) do
    if existing == text then return end
  end
  list[#list + 1] = text
end

local function problem(result, text) addTo(result.problems, text) end
local function ownerProblem(result, text) addTo(result.ownerProblems, text) end

local function addReagent(result, id, entry)
  if not result.found[id] then
    result.found[id] = true
    result.foundCount = result.foundCount + 1
  end
  if entry then entry.r[#entry.r + 1] = id end
end

-- A classic output link: an item link gives its item; an enchant or spell link
-- means the recipe makes no item; anything else (or nil) is unknown.
local function classicOutput(fn, index)
  local ok, link = call(fn, index)
  if not ok or type(link) ~= "string" then return nil, false end
  local id = ns.parseItemId(link)
  if id then return id, false end
  if link:find("|Henchant:", 1, true) or link:find("|Hspell:", 1, true) then return nil, true end
  return nil, false
end

local function checked(frame)
  if type(frame) ~= "table" or type(frame.GetChecked) ~= "function" then return nil end
  local ok, value = pcall(frame.GetChecked, frame)
  if not ok then return "error" end
  return value and true or false
end

local function searchText(frame)
  if type(frame) ~= "table" or type(frame.GetText) ~= "function" then return nil end
  local ok, text = pcall(frame.GetText, frame)
  if not ok then return "error" end
  return type(text) == "string" and text or ""
end

-- Applies "is this someone else's window" indicators. A true indicator marks
-- the view as foreign; a missing required one, an error or a non-boolean
-- answer makes ownership unknown.
local function checkIndicators(result, api, required, optional)
  for _, name in ipairs(required) do
    local fn = api and api[name]
    if type(fn) ~= "function" then
      ownerProblem(result, name .. " unavailable")
    else
      local ok, value = pcall(fn)
      if not ok or type(value) ~= "boolean" then
        ownerProblem(result, name .. " gave no answer")
      elseif value then
        result.foreign = true
      end
    end
  end
  for _, name in ipairs(optional) do
    local fn = api and api[name]
    if type(fn) == "function" then
      local ok, value = pcall(fn)
      if not ok or type(value) ~= "boolean" then
        ownerProblem(result, name .. " gave no answer")
      elseif value then
        result.foreign = true
      end
    end
  end
end

-- ============================================================================
-- Classic windows
-- ============================================================================

local function classicTradeSkillFilters(result)
  local okSub, allSub = call(GetTradeSkillSubClassFilter, 0)
  local okSlot, allSlot = call(GetTradeSkillInvSlotFilter, 0)
  if not okSub or not okSlot then
    problem(result, "filter state unavailable")
  elseif not allSub or not allSlot then
    problem(result, "a subclass or slot filter is active")
  end
  -- A missing "Have Materials" checkbox or search box means the filter state
  -- cannot be read, not that no filter is active.
  local materials = checked(TradeSkillFrameAvailableFilterCheckButton)
  if materials == nil then
    problem(result, "filter state unavailable")
  elseif materials ~= false then
    problem(result, "\"Have Materials\" filter is on")
  end
  local search = searchText(TradeSkillFrameSearchBox)
  if search == nil then search = searchText(TradeSkillFrameEditBox) end
  if search == nil then
    problem(result, "filter state unavailable")
  elseif search == "error" or (search ~= "" and search ~= SEARCH) then
    problem(result, "a search filter is active")
  end
end

local function classicCraftFilters(result)
  local materials = checked(CraftFrameAvailableFilterCheckButton)
  if materials == nil then
    problem(result, "filter state unavailable")
  elseif materials ~= false then
    problem(result, "\"Have Materials\" filter is on")
  end
end

-- Scans a classic recipe list. `typeIndex` is the position of the row type
-- in the info function's returns; isExpanded follows two positions later.
local function scanClassicRows(result, api)
  local okCount, count = call(api.count)
  if not okCount or type(count) ~= "number" or count < 0 then
    problem(result, "recipe list unavailable")
    return
  end
  for i = 1, count do
    local info = { call(api.info, i) }
    if not info[1] then
      problem(result, "recipe details unavailable")
    else
      local rowType, isExpanded = info[api.typeIndex + 1], info[api.typeIndex + 3]
      if HEADER_TYPES[rowType] then
        if isExpanded ~= true and isExpanded ~= 1 then problem(result, "a category is collapsed") end
      elseif not RECIPE_TYPES[rowType] then
        problem(result, "a recipe row had an unrecognized type")
      else
        result.recipes = result.recipes + 1
        local entry = newRecipe(result)
        local okNum, numReagents = call(api.numReagents, i)
        if not okNum or ns.toInteger(numReagents) == nil or numReagents < 0 then
          problem(result, "a reagent count was unavailable")
        else
          for j = 1, numReagents do
            local okLink, link = call(api.reagentLink, i, j)
            local id = okLink and ns.parseItemId(link)
            if id then addReagent(result, id, entry) else problem(result, "a reagent link was unavailable") end
          end
        end
        local output, noOutput = classicOutput(api.itemLink, i)
        settleRecipe(entry, CLASSIC_TIERS[rowType], output, noOutput)
        -- The recipe's own spell ID, from its recipe link when the client has
        -- one: only used to find learned recipes (Craft.Learned).
        local okRecipe, recipeLink = call(api.recipeLink, i)
        local recipeID = okRecipe and type(recipeLink) == "string"
          and ns.toInteger(tonumber(recipeLink:match("|Henchant:(%d+)") or recipeLink:match("|Hspell:(%d+)")))
        if recipeID and recipeID > 0 then result.seenIDs[recipeID] = true end
      end
    end
  end
end

-- Classic ownership evidence: a skill line with the window's name and rank.
local function classicIdentityMatch(result, name, rank)
  local identity = skillLineIdentity()
  local own = identity and identity.ranks[name:lower()]
  if own == nil then
    ownerProblem(result, "no matching skill line for this window")
  elseif type(rank) ~= "number" or own ~= rank then
    ownerProblem(result, "skill line rank does not match this window")
  end
end

local function scanClassicTradeSkill()
  local result = newResult("tradeskill")
  local ok, name, rank = call(GetTradeSkillLine)
  if not ok or type(name) ~= "string" or name == "" or name == "UNKNOWN" then
    result.closed = true
    return result
  end
  result.name = name
  checkIndicators(result, _G, {}, { "IsTradeSkillLinked", "IsTradeSkillGuild" })
  classicIdentityMatch(result, name, rank)
  scanClassicRows(result, {
    count = GetNumTradeSkills, info = GetTradeSkillInfo, typeIndex = 2,
    numReagents = GetTradeSkillNumReagents, reagentLink = GetTradeSkillReagentItemLink,
    itemLink = GetTradeSkillItemLink, recipeLink = GetTradeSkillRecipeLink,
  })
  classicTradeSkillFilters(result)
  return result
end

local function scanClassicCraft()
  local result = newResult("craft")
  local ok, name, rank = call(GetCraftDisplaySkillLine)
  if not ok or type(name) ~= "string" or name == "" then ok, name = call(GetCraftName) end
  if not ok or type(name) ~= "string" or name == "" or name == "UNKNOWN" then
    result.closed = true
    return result
  end
  result.name = name
  classicIdentityMatch(result, name, rank)
  scanClassicRows(result, {
    count = GetNumCrafts, info = GetCraftInfo, typeIndex = 3,
    numReagents = GetCraftNumReagents, reagentLink = GetCraftReagentItemLink,
    itemLink = GetCraftItemLink,
  })
  classicCraftFilters(result)
  return result
end

-- ============================================================================
-- Modern C_TradeSkillUI
-- ============================================================================

local function modernApi()
  local api = type(C_TradeSkillUI) == "table" and C_TradeSkillUI or nil
  if api and (type(api.GetBaseProfessionInfo) == "function" or type(api.GetAllRecipeIDs) == "function") then
    return api
  end
  return nil
end

-- Forever reports canSkillUp=true even for gray recipes. The UI determines
-- the displayed skill-up tier from relativeDifficulty, not that flag alone.
-- Missing or unfamiliar difficulty remains uncertain and protected.
local function modernTier(recipe)
  local enum = type(Enum) == "table" and Enum.TradeskillRelativeDifficulty
  local difficulty = recipe.relativeDifficulty
  if type(enum) ~= "table" or type(difficulty) ~= "number" then return "u" end
  if type(enum.Trivial) == "number" and difficulty == enum.Trivial then return "t" end
  for _, name in ipairs({ "Optimal", "Medium", "Easy" }) do
    if type(enum[name]) == "number" and difficulty == enum[name] then return "a" end
  end
  return "u"
end

-- A modern recipe's output: schematic.outputItemID, else
-- GetRecipeOutputItemData(recipeID).itemID. A recipe type the client's enum
-- names as an enchant may have no single item output.
local function modernOutput(api, recipeID, schematic)
  local id = type(schematic) == "table" and ns.toInteger(schematic.outputItemID)
  if id and id > 0 then return id, false end
  local ok, info = call(api.GetRecipeOutputItemData, recipeID)
  id = ok and type(info) == "table" and ns.toInteger(info.itemID)
  if id and id > 0 then return id, false end
  local enum = type(Enum) == "table" and Enum.TradeskillRecipeType
  local recipeType = type(schematic) == "table" and schematic.recipeType
  -- Enchanting can alter an existing item without producing a bag item.
  -- Salvage and Gathering may yield materials even with no single output ID.
  if type(enum) == "table" and type(enum.Enchant) == "number" and recipeType == enum.Enchant then
    return nil, true
  end
  return nil, false
end

local function modernReagents(api, result, recipeID, entry)
  local okSchematic, schematic = call(api.GetRecipeSchematic, recipeID, false)
  if okSchematic and type(schematic) == "table" then
    if type(schematic.reagentSlotSchematics) ~= "table" then
      problem(result, "recipe reagents unavailable")
      return schematic
    end
    for _, slot in ipairs(schematic.reagentSlotSchematics) do
      if type(slot) ~= "table" or type(slot.reagents) ~= "table" then
        problem(result, "recipe reagents unavailable")
      else
        for _, reagent in ipairs(slot.reagents) do
          local id = type(reagent) == "table" and ns.toInteger(reagent.itemID)
          local currency = type(reagent) == "table" and ns.toInteger(reagent.currencyID)
          if id and id > 0 then
            addReagent(result, id, entry)
          elseif not (currency and currency > 0 and reagent.itemID == nil) then
            -- A currency reagent (CraftingReagent.currencyID) is not a bag
            -- item, so there is nothing to protect; anything else is unknown.
            problem(result, "a reagent item was unavailable")
          end
        end
      end
    end
    return schematic
  end
  local okNum, numReagents = call(api.GetRecipeNumReagents, recipeID)
  if not okNum or ns.toInteger(numReagents) == nil or numReagents < 0 then
    problem(result, "recipe reagents unavailable")
    return nil
  end
  for j = 1, numReagents do
    local okLink, link = call(api.GetRecipeReagentItemLink, recipeID, j)
    local id = okLink and ns.parseItemId(link)
    if id then addReagent(result, id, entry) else problem(result, "a reagent link was unavailable") end
  end
  return nil
end

-- Snapshot of what the window says it shows: whether its data source is being
-- rebuilt, and the base profession's ID and data version (sourceCounter).
local function modernSnapshot(api)
  local snap = {}
  if type(api.IsDataSourceChanging) ~= "function" then
    snap.changing = "unknown"
  else
    local ok, changing = pcall(api.IsDataSourceChanging)
    snap.changing = "unknown"
    if ok and type(changing) == "boolean" then snap.changing = changing end
  end
  local ok, info = call(api.GetBaseProfessionInfo)
  if ok and type(info) == "table" then
    snap.info = info
    snap.professionID = ns.toInteger(info.professionID)
    snap.sourceCounter = ns.toInteger(info.sourceCounter)
  end
  return snap
end

-- Whether a recipe belongs to the profession `baseID`, from the recipe's own
-- profession (GetProfessionInfoByRecipeID). Returns true, false (it names a
-- different profession) or nil (cannot tell).
local function recipeBelongs(api, recipeID, baseID)
  local ok, info = call(api.GetProfessionInfoByRecipeID, recipeID)
  if not ok or type(info) ~= "table" then return nil end
  local professionID, parentID = ns.toInteger(info.professionID), ns.toInteger(info.parentProfessionID)
  if professionID == baseID or parentID == baseID then return true end
  if (professionID and professionID > 0) or (parentID and parentID > 0) then return false end
  return nil
end

--- A recipe's reagent items, for the recipe book (Book.lua): stricter than a
--- scan. Nil unless the schematic is this recipe's, has at least one slot, and
--- names every item of every slot.
function Craft.ReadReagents(recipeID)
  local api = modernApi()
  if not api then return nil end
  local scratch, entry = newResult("book"), { r = {} }
  local schematic = modernReagents(api, scratch, recipeID, entry)
  if not schematic or #scratch.problems > 0 or #entry.r == 0 then return nil end
  if schematic.recipeID ~= nil and schematic.recipeID ~= recipeID then return nil end
  local slots = 0
  for _, slot in pairs(schematic.reagentSlotSchematics) do
    slots = slots + 1
    if #slot.reagents == 0 then return nil end
  end
  -- A gap in the list would hide the slots after it.
  if slots ~= #schematic.reagentSlotSchematics then return nil end
  return entry.r
end

--- Whether the recipe lookup names this profession skill line (see
--- recipeBelongs).
function Craft.RecipeBelongs(recipeID, skillLine)
  local api = modernApi()
  return api and recipeBelongs(api, recipeID, skillLine)
end

-- Empty windows. Forever's profession window hides unlearned recipes (its
-- Blizzard_Professions.lua override sets GetDefaultShowUnlearned to false and
-- applies it on every redraw), so Herbalism ("Gardening") with nothing learned
-- shows an empty window while GetAllRecipeIDs still lists its recipes. An
-- empty window alone proves nothing: the list may lag, be partial or belong to
-- another profession, and the recipe lookup may echo the open one. So "nothing
-- learned" is accepted only for a profession whose complete recipe list is
-- known independently, and only when the game lists exactly those recipes.
--
-- Craft.FULL_LISTS[skill line] = every recipe of the profession, from the
-- client's own tables (SkillLineAbility rows whose spell is a trade skill
-- recipe, build 1.60.1.71619; the same rows in 1.60.1.70245, .71091, .71542
-- and 1.60.2.71567). If a later build lists others, the scan stays incomplete.
Craft.FULL_LISTS = {
  [182] = { 1229705, 1262980, 1263070 }, -- Herbalism: Incense Candle, Greenhouse, Seed Hybridizer
}

-- Whether `list` holds exactly the recipes of `full`, once each, without gaps.
local function sameList(list, full)
  if type(list) ~= "table" then return false end
  local left, n = {}, 0
  for _, id in ipairs(full) do left[id] = true end
  for _ in pairs(list) do n = n + 1 end
  if n ~= #full then return false end
  for i = 1, n do
    local id = list[i]
    if id == nil or not left[id] then return false end
    left[id] = nil
  end
  return true
end

-- Why a window without learned recipes does not prove that none is learned,
-- or nil when it does. `ids` is the scan's list; list and flags are read again.
local function emptyDoubt(api, name, baseID, identity, ids)
  local full = baseID and Craft.FULL_LISTS[baseID]
  if not full or next(ids) == nil then return "no recipes listed" end
  local okReady, ready = call(api.IsTradeSkillReady)
  if not okReady or ready ~= true then return "cannot tell whether the window has finished loading" end
  local own = false
  for _, p in ipairs(identity and identity.list or {}) do
    if p.skillLine == baseID and p.key == professionKey(name) then own = true end
  end
  if not own then return "its name and profession ID do not both match your profession" end
  if not sameList(ids, full) then
    return ("no learned recipe, and the listed ones are not the %d AVB knows; /avb craft probe"):format(#full)
  end
  local spellBook = type(C_SpellBook) == "table" and C_SpellBook or {}
  for _, id in ipairs(full) do
    local ok, info = call(api.GetRecipeInfo, id)
    if not ok or type(info) ~= "table" or info.recipeID ~= id or info.learned ~= false then
      return ("recipe %d is not confirmed as unlearned"):format(id)
    end
    if recipeBelongs(api, id, baseID) ~= true then return ("cannot confirm recipe %d belongs to it"):format(id) end
    local okKnown, known = call(spellBook.IsSpellKnown, id)
    if not okKnown or known ~= false then return ("the spellbook does not rule out recipe %d"):format(id) end
  end
  local okAgain, again = call(api.GetAllRecipeIDs)
  if not okAgain or not sameList(again, full) then return "the recipe list changed during the scan" end
  return nil
end

-- Modern window scan. WoW Forever's own UI (Blizzard_ProfessionsFrame) ignores
-- TRADE_SKILL_LIST_UPDATE while C_TradeSkillUI.IsDataSourceChanging() is true,
-- and live scans showed the recipe list lagging one profession behind
-- GetBaseProfessionInfo after a switch. So a scan needs, besides complete data:
--   * IsDataSourceChanging() == false before and after (true defers the scan;
--     missing or failing makes it incomplete);
--   * the same base professionID and sourceCounter before and after;
--   * every learned recipe confirmed as this profession's by
--     GetProfessionInfoByRecipeID (Craft.Record also rejects recipe lists that
--     overlap another profession's).
local function scanModernTradeSkill(api)
  local result = newResult("tradeskill")
  if type(api.IsTradeSkillReady) == "function" then
    local ok, ready = pcall(api.IsTradeSkillReady)
    if not ok or not ready then
      result.closed = true
      return result
    end
  end
  local before = modernSnapshot(api)
  if before.changing == true then
    result.closed, result.deferred = true, true
    return result
  end
  local info = before.info
  if not info or type(info.professionName) ~= "string" or info.professionName == "" then
    result.closed = true
    return result
  end
  result.name = info.professionName
  if before.changing ~= false then problem(result, "cannot tell whether the profession data is current") end
  local baseID = before.professionID
  if not baseID or baseID <= 0 then problem(result, "profession ID unavailable") end
  if not before.sourceCounter then problem(result, "profession data version unavailable") end
  checkIndicators(result, api, { "IsTradeSkillLinked", "IsTradeSkillGuild", "IsNPCCrafting" },
    { "IsTradeSkillGuildMember", "IsRuneforging" })

  -- Ownership evidence: the window's base profession is one of the character's.
  local identity = modernProfessions()
  local matched = false
  for _, p in ipairs(identity and identity.list or {}) do
    if p.skillLine == info.professionID or p.key == professionKey(info.professionName) then matched = true end
  end
  if not matched then ownerProblem(result, "not one of this character's professions") end

  if type(api.GetAllRecipeIDs) ~= "function" then
    problem(result, "unfiltered recipe list unavailable")
    return result
  end
  local ok, ids = pcall(api.GetAllRecipeIDs)
  if not ok or type(ids) ~= "table" then
    problem(result, "recipe list unavailable")
    return result
  end
  result.recipeIDs = {}
  local wanted = {}
  for _, recipeID in ipairs(ids) do
    local okRecipe, recipe = call(api.GetRecipeInfo, recipeID)
    if okRecipe and type(recipe) == "table" and type(recipe.learned) == "boolean" and positive(recipeID)
      and ns.Book.Wants(recipeID, recipe) then
      wanted[recipeID] = type(recipe.name) == "string" and recipe.name or ""
    end
    if not okRecipe or type(recipe) ~= "table" then
      problem(result, "recipe details unavailable")
    elseif type(recipe.learned) ~= "boolean" then
      problem(result, "a recipe's learned state was unavailable")
    elseif recipe.learned then
      result.recipes = result.recipes + 1
      local id = ns.toInteger(recipeID)
      if id then result.recipeIDs[#result.recipeIDs + 1] = id end
      local belongs = baseID and baseID > 0 and recipeBelongs(api, recipeID, baseID)
      if belongs == false then
        problem(result, "a learned recipe belongs to another profession (the recipe list may be stale)")
      elseif belongs ~= true then
        problem(result, "cannot confirm a learned recipe belongs to this profession")
      end
      local entry = newRecipe(result)
      local schematic = modernReagents(api, result, recipeID, entry)
      local output, noOutput = modernOutput(api, recipeID, schematic)
      settleRecipe(entry, modernTier(recipe), output, noOutput)
    end
  end

  -- For the recipe book: every listed recipe, learned or not. One that cannot
  -- be read is left out of the book; it does not make the scan incomplete.
  if #result.problems == 0 and #result.ownerProblems == 0 and not result.foreign then
    result.book = {}
    for recipeID, name in pairs(wanted) do
      local reagents = recipeBelongs(api, recipeID, baseID) == true and Craft.ReadReagents(recipeID)
      result.book[recipeID] = reagents and { n = name ~= "" and name or nil, i = reagents } or false
    end
  end

  if result.recipes == 0 then
    result.emptyDoubt = emptyDoubt(api, result.name, baseID, identity, ids)
    result.emptyStamp = ("%s:%s"):format(tostring(baseID), tostring(before.sourceCounter))
  end

  local after = modernSnapshot(api)
  if after.changing ~= false or after.professionID ~= before.professionID
    or after.sourceCounter ~= before.sourceCounter then
    problem(result, "the profession data changed during the scan")
  end
  return result
end

-- ============================================================================
-- Records
-- ============================================================================

local function characterRecord(create)
  local character = ns.Api.CharacterKey()
  if not character then return nil, nil end
  local record = ns.db.craft[character]
  if not record and create then
    record = { none = false, declared = {}, scans = {} }
    ns.db.craft[character] = record
  end
  return record, character
end
Craft.CharacterRecord = characterRecord

-- Learned recipes not yet seen in a scan (Craft.OnLearnEvent), saved in
-- ns.db.craftLearned[character] (["*"] when the character could not be
-- named) as { r = recipeID, b = baseRecipeID?, p = key?, n = name? }. `p`
-- and `n` are only a hint from the recipe lookup and never decide
-- protection: while any entry is waiting, the character's coverage is
-- refused and its scans are not trusted for material tiers. An entry goes
-- away only when a complete scan of that character (of any character for
-- "*") lists `r` or `b` as learned, or when the owner dismisses it by ID
-- (`/avb craft learned dismiss <id>`). Forgetting a scan, a reset, a lookup
-- that fails, lags or names another profession, and a complete scan that
-- does not list it all leave it waiting.
Craft.ANY_CHARACTER = "*"

--- The learned recipes that hold a character: its own and unattributed ones.
function Craft.Learned(character)
  local out = {}
  for _, key in ipairs({ character or false, Craft.ANY_CHARACTER }) do
    local list = key and ns.db.craftLearned[key]
    for _, entry in ipairs(type(list) == "table" and list or {}) do out[#out + 1] = entry end
  end
  return out
end

-- Adds a learned recipe; returns false when it was already waiting.
local function addLearned(character, entry)
  local key = character or Craft.ANY_CHARACTER
  local list = ns.db.craftLearned[key] or {}
  ns.db.craftLearned[key] = list
  for _, old in ipairs(list) do
    if old.r == entry.r then
      old.b = old.b or entry.b
      if not old.p then old.p, old.n = entry.p, entry.n end
      return false
    end
  end
  list[#list + 1] = entry
  return true
end

-- Records a reagent with where it was seen; returns whether it is new. One
-- recorded before sources were kept (legacy) keeps that as a source.
local function recordReagent(id, source)
  local sources = ns.db.reagentSources
  local new = not ns.db.reagents[id]
  if new then
    ns.db.reagents[id] = true
  elseif not sources[id] then
    sources[id] = { legacy = true }
  end
  sources[id] = sources[id] or {}
  sources[id][source] = true
  return new
end

-- Removes the learned recipes (or bases) in `seen` that wait for `character`
-- or for anyone. Returns how many.
local function resolveLearned(character, seen)
  local removed = 0
  for _, key in ipairs({ character, Craft.ANY_CHARACTER }) do
    local list = ns.db.craftLearned[key]
    if type(list) == "table" then
      for i = #list, 1, -1 do
        local entry = list[i]
        if seen[entry.r] or (entry.b and seen[entry.b]) then
          table.remove(list, i)
          removed = removed + 1
        end
      end
      if #list == 0 then ns.db.craftLearned[key] = nil end
    end
  end
  return removed
end

--- Dismisses a waiting learned recipe of this character (or an unattributed
--- one) by recipe or base recipe ID. Returns true when one was removed.
function Craft.DismissLearned(id)
  id = ns.toInteger(tonumber(id))
  if not id then return false end
  return resolveLearned(ns.Api.CharacterKey() or Craft.ANY_CHARACTER, { [id] = true }) > 0
end

-- Whether this character ever had a recipe of the profession, as far as
-- anything saved shows.
local function hadRecipes(record, character, key)
  local scan = record and record.scans[key]
  if scan and (scan.recipes > 0 or scan.listed) then return true end
  for _, entry in ipairs(record and record.auto or {}) do
    if entry.k == key then return true end
  end
  for _, sources in pairs(ns.db.reagentSources) do
    if sources[character .. "|" .. key] then return true end
  end
  return false
end

-- Seconds an empty window must keep passing every check before it counts:
-- learned flags might load after the list.
Craft.EMPTY_SETTLE = 3
local emptySince -- { stamp, at } of the empty window being watched

-- Why a scan without learned recipes is not complete, or nil when it is
-- proven that none is learned (see "Empty windows").
local function emptyProblem(result, character)
  if not result.emptyStamp or not character or #result.problems > 0 or #result.ownerProblems > 0 then
    return "no recipes listed"
  end
  if result.emptyDoubt then return result.emptyDoubt end
  local record = characterRecord(false)
  local key = professionKey(result.name)
  if hadRecipes(record, character, key) then
    return ("none learned, but recipes were recorded before; if you relearned it: /avb craft forget %s")
      :format(result.name)
  end
  -- Already proven with the professions the character has now.
  local scan, identity = record and record.scans[key], Craft.Identity()
  if scan and scan.complete and not scan.stale and identity and scan.identity == identity.fingerprint then
    return nil
  end
  local stamp, now = character .. "|" .. result.emptyStamp, ns.Api.Now()
  if not emptySince or emptySince.stamp ~= stamp then
    emptySince = { stamp = stamp, at = now }
    ns.Book.After(Craft.EMPTY_SETTLE + 0.5, function() Craft.OnScanEvent("TRADE_SKILL_LIST_UPDATE") end)
  end
  if now - emptySince.at >= Craft.EMPTY_SETTLE then return nil end
  return ("no learned recipes; confirming, keep the window open %d seconds"):format(Craft.EMPTY_SETTLE + 1)
end

--- Finishes a scan result: records reagents and, unless the window belongs
--- to someone else, the per-profession scan. Returns the result.
function Craft.Record(result)
  -- A confirmed foreign window describes someone else's recipes, not this
  -- account. Never let it create permanent unknown sources for our items.
  if result.foreign then
    result.complete, result.dataComplete, result.owned, result.added = false, false, false, 0
    result.reason = "another player's, guild or NPC window"
    return result
  end
  local character = ns.Api.CharacterKey()
  local source = "unknown"
  if character and result.name then
    source = character .. "|" .. professionKey(result.name)
  end
  local added = 0
  for id in pairs(result.found) do
    if recordReagent(id, source) then added = added + 1 end
  end
  result.added = added
  if result.closed then return result end

  if result.recipes == 0 then
    local why = emptyProblem(result, character)
    if why then problem(result, why) end
  end

  -- A learned recipe belongs to one profession. A recipe list that overlaps
  -- another profession's stored list means one of them was read from the
  -- wrong window, and there is no telling which: both become incomplete.
  -- Only lists that passed every other check are kept and compared; a list
  -- already rejected (for example a stale one) is not trusted for anything.
  local record = not result.foreign and characterRecord(true) or nil
  local key = professionKey(result.name)
  local overlaps = {}
  if #result.problems > 0 then result.recipeIDs = nil end
  if record and result.recipeIDs then
    local mine = {}
    for _, id in ipairs(result.recipeIDs) do mine[id] = true end
    for otherKey, other in pairs(record.scans) do
      if otherKey ~= key and type(other.recipeIDs) == "table" then
        for _, id in ipairs(other.recipeIDs) do
          if mine[id] then
            overlaps[#overlaps + 1] = other
            break
          end
        end
      end
    end
  end
  for _, other in ipairs(overlaps) do
    problem(result, ("its recipe list overlaps %s's; reopen both windows"):format(other.name))
  end

  result.dataComplete = #result.problems == 0
  result.owned = #result.ownerProblems == 0
  result.complete = result.dataComplete and result.owned
  result.reason = result.problems[1]
  if not result.reason and not result.owned then
    result.reason = "cannot confirm this is your own window: " .. result.ownerProblems[1]
  end
  -- `record` is nil for someone else's window (and without a character name).
  if not record then return result end

  for _, other in ipairs(overlaps) do
    if other.complete or other.dataComplete then
      ns.print(("%s scan is no longer trusted: its recipe list overlaps %s's; reopen both windows."):format(
        other.name, result.name))
    end
    other.complete, other.dataComplete = false, false
    other.reason = ("its recipe list overlaps %s's; reopen both windows"):format(result.name)
  end

  local identity = Craft.Identity()
  local previous = record.scans[key]
  -- Only a complete scan's own learned list is evidence that a learned
  -- recipe is recorded (modern: recipeIDs; classic: recipe links).
  result.resolved = 0
  if result.complete and character then
    local seen = {}
    for _, id in ipairs(result.recipeIDs or {}) do seen[id] = true end
    for id in pairs(result.seenIDs or {}) do seen[id] = true end
    result.resolved = resolveLearned(character, seen)
    -- A recipe added from the book is now in the scan, with its real tier.
    for i = #(record.auto or {}), 1, -1 do
      if seen[record.auto[i].r] then table.remove(record.auto, i) end
    end
    if record.auto and #record.auto == 0 then record.auto = nil end
  end
  result.waitingLearned = #Craft.Learned(character)
  -- The skill rank the tiers were read at, and the lowest rank seen since
  -- (Craft.NoteRanks); Craft.Model trusts gray tiers only while the rank has
  -- not dropped below it.
  local ranks = Craft.Ranks()
  local rank = ranks and ranks[key] or nil
  record.ranks = record.ranks or {}
  record.ranks[key] = rank
  record.scans[key] = {
    version = Craft.SCAN_VERSION,
    recipeIDs = result.recipeIDs,
    name = result.name,
    complete = result.complete,
    dataComplete = result.dataComplete,
    reason = result.reason,
    recipes = result.recipes,
    -- Whether any scan ever listed a learned recipe (see hadRecipes).
    listed = (result.recipes > 0 or previous and (previous.listed or previous.recipes > 0)) and true or nil,
    reagents = result.foundCount,
    identity = identity and identity.fingerprint or nil,
    -- Only a complete scan's recipe graph is trusted for material tiers.
    graph = result.complete and result.graph or nil,
    rank = rank and { b = rank.b, e = rank.e } or nil,
    -- Learned recipes still waiting when it was made (so a change is announced once).
    waiting = result.waitingLearned > 0 and result.waitingLearned or nil,
  }
  if result.complete and character then
    ns.Book.Note(key, result.book or {})
    ns.Book.NoteSeen()
  end
  result.changed = not previous or previous.complete ~= result.complete or previous.reason ~= result.reason
    or previous.stale or result.resolved > 0 or (previous.waiting or 0) ~= result.waitingLearned
  return result
end

local function scanKind(kind)
  if kind == "craft" then return Craft.Record(scanClassicCraft()) end
  local api = modernApi()
  local result = api and scanModernTradeSkill(api) or scanClassicTradeSkill()
  -- Anything but the same, still empty window starts its wait again.
  if result.closed or result.recipes > 0 or result.emptyDoubt or #result.problems > 0
    or #result.ownerProblems > 0 then
    emptySince = nil
  end
  return Craft.Record(result)
end

local function announce(result)
  if result.closed or result.foreign or not result.changed then return end
  if result.complete then
    ns.print(("%s scan complete: %d learned recipe(s), %d reagent(s) recorded."):format(result.name,
      result.recipes, result.foundCount))
    if result.resolved > 0 then
      ns.print(("%s lists %s now."):format(result.name, ns.count(result.resolved, "newly learned recipe")))
    end
    if result.waitingLearned > 0 then
      ns.print(("Still not in a scan: %s; items stay held (/avb craft learned)."):format(
        ns.count(result.waitingLearned, "learned recipe")))
    end
  else
    ns.print(("%s scan incomplete (%s); items stay held until a complete scan."):format(result.name, result.reason))
  end
end

--- Scans the window for a scan event, announcing changes in coverage.
function Craft.OnScanEvent(event)
  local kind = Craft.SCAN_EVENTS[event]
  if kind then announce(scanKind(kind)) end
end

--- Scans every profession window that is open. Returns the results.
function Craft.ScanAll()
  local results = {}
  for _, kind in ipairs({ "tradeskill", "craft" }) do
    local result = scanKind(kind)
    if not result.closed or result.deferred then results[#results + 1] = result end
  end
  return results
end

-- ============================================================================
-- Learned recipes and spells
-- ============================================================================
--
-- Everything here happens in the event itself, so a learn can never wait
-- behind a sale, and nothing is rescanned here: the open window's own events
-- rescan it.
--
-- NEW_RECIPE_LEARNED(recipeID, recipeLevel?, baseRecipeID?) for a recipe the
-- book has (Book.Usable: read in this character's own window on this build)
-- records those reagents at once in record.auto = { { r = recipeID, k =
-- profession key, n = name?, i = { itemID, ... } }, ... }. A complete scan
-- that lists the recipe replaces the entry. Any other recipe adds a waiting
-- learned recipe (see Craft.Learned): every scan of the character stops
-- counting until a complete scan lists the recipe. Narrowing that to one
-- profession is not done: GetProfessionInfoByRecipeID can be checked against
-- stored recipes (which catches a lookup that always answers the loaded
-- profession), but nothing proves its answer for a recipe just learned, whose
-- data may still lag. Its answer is only shown as a hint of which window to
-- open. An event without a usable recipe ID marks every scan out of date.
--
-- LEARNED_SPELL_IN_SKILL_LINE / LEARNED_SPELL_IN_TAB(spellID, ...) mark
-- scans out of date (an out-of-date scan counts again after any complete
-- rescan of it, as before 1.8.4; a recipe also fires NEW_RECIPE_LEARNED):
--   * nothing, for a spell proven ordinary: the recipe lookup answers and
--     names no profession for it, FindSpellBookSlotForSpell finds it in the
--     player spellbook, GetSpellBookItemInfo there is that spell, the slot is
--     outside every profession's ability slots and inside the spellbook skill
--     line the item names (the event's, when given);
--   * nothing, for a talent of the character's own class (1.12.0): the same
--     recipe lookup answer, the exact spell is in the class talent tree
--     (Talents.Find), and no character's scans, learned recipes or recipe
--     book list that ID as a recipe. Switching specs reports talents this
--     way, and many are not in the spellbook;
--   * only that profession, for one of a profession's own ability slots
--     (with the lookup naming no profession);
--   * nothing more for a recipe the book has, or one already waiting;
--   * every scan of the character otherwise (every character's when the
--     character cannot be named). That check is repeated for some seconds,
--     and a proof found then releases the marks this spell alone made.

-- Why a scan was marked out of date, for marks that may still be explained:
-- marks[scan] = { [spell ID or "login"] = true }. Kept for this session only.
-- A scan marked for any other reason, or before a reload, has no entry and
-- needs its window.
local marks = setmetatable({}, { __mode = "k" })

-- Marks a scan out of date. With `cause` the mark is silent and can be
-- released (Craft.Release) until Craft.Settle makes it final.
local function markScan(scan, cause)
  local fresh = scan.complete and (not scan.stale or marks[scan] ~= nil)
  if not cause then
    marks[scan] = nil
  elseif not scan.stale or marks[scan] then
    marks[scan] = marks[scan] or {}
    marks[scan][cause] = true
  end
  scan.stale = true
  if fresh and not cause then
    ns.print(("%s scan is out of date (a recipe or spell was learned); reopen it to protect new reagents.")
      :format(scan.name))
  end
end

local function markAll(cause)
  local records = { (characterRecord(false)) }
  if not ns.Api.CharacterKey() then
    records = {}
    for _, other in pairs(ns.db.craft) do records[#records + 1] = other end
  end
  for _, each in ipairs(records) do
    for _, key in ipairs(sortedKeys(each.scans)) do markScan(each.scans[key], cause) end
  end
end

--- Drops the marks made only for `cause`, now that it is accounted for.
function Craft.Release(cause)
  for scan, causes in pairs(marks) do
    if causes[cause] then
      causes[cause] = nil
      if next(causes) == nil then
        marks[scan] = nil
        scan.stale = nil
      end
    end
  end
end

--- Makes the marks for `cause` final: only a rescan clears them. Returns the
--- names of the complete scans concerned.
function Craft.Settle(cause)
  local names = {}
  for scan, causes in pairs(marks) do
    if causes[cause] then
      marks[scan] = nil
      if scan.complete then names[#names + 1] = scan.name end
    end
  end
  table.sort(names)
  return names
end

--- Marks this character's scans for `cause`; returns whether it has a
--- complete one that was not already out of date.
function Craft.MarkCharacter(cause)
  local record = characterRecord(false)
  local any = false
  for _, scan in pairs(record and record.scans or {}) do
    if scan.complete and not scan.stale then
      any = true
      markScan(scan, cause)
    end
  end
  return any
end

-- What the recipe lookup and spellbook checks need: the API and the
-- character's professions, read while the data source is not changing; or nil.
local function lookupContext()
  local api = type(C_TradeSkillUI) == "table" and C_TradeSkillUI or nil
  if not api or type(api.GetProfessionInfoByRecipeID) ~= "function" then return nil end
  local ok, changing = call(api.IsDataSourceChanging)
  if not ok or changing ~= false then return nil end
  local identity = Craft.Identity()
  if not identity or type(identity.list) ~= "table" or not ns.Api.CharacterKey() then return nil end
  return { api = api, identity = identity }
end

-- The character's professions the lookup names for a recipe (a list), and
-- whether it names any profession at all; nil when it cannot be read.
local function lookupProfessions(ctx, recipeID)
  local ok, info = call(ctx.api.GetProfessionInfoByRecipeID, recipeID)
  if not ok or type(info) ~= "table" then return nil end
  local professionID, parentID = positive(info.professionID), positive(info.parentProfessionID)
  local found = {}
  for _, p in ipairs(ctx.identity.list) do
    if p.skillLine == professionID or p.skillLine == parentID then found[#found + 1] = p end
  end
  return found, (professionID or parentID) ~= nil
end

-- A hint only: the one profession the lookup names for the recipe.
local function recipeHint(recipeID)
  local ctx = lookupContext()
  local found = ctx and lookupProfessions(ctx, recipeID)
  return found and #found == 1 and found[1] or nil
end

-- Whether a recipe is already waiting, or was added from the recipe book.
local function isTracked(character, recipeID)
  for _, entry in ipairs(Craft.Learned(character)) do
    if entry.r == recipeID then return true end
  end
  local record = characterRecord(false)
  for _, entry in ipairs(record and record.auto or {}) do
    if entry.r == recipeID then return true end
  end
  return false
end

-- Protects a learned recipe's reagents from the recipe book, without a
-- window. False (and why) when the book cannot answer for it.
local function learnFromBook(recipeID)
  local record, character = characterRecord(false)
  local entry, why = ns.Book.Usable(character, recipeID)
  if not entry then return false, why end
  if ns.Book.Veto(recipeID, entry) then return false, "the game names other reagents now" end
  record.auto = record.auto or {}
  record.auto[#record.auto + 1] = { r = recipeID, k = entry.k, n = entry.n, i = ns.copy(entry.i) }
  for _, id in ipairs(entry.i) do recordReagent(id, character .. "|" .. entry.k) end
  ns.print(("Learned %s: %s protected, no window needed."):format(entry.n or ("recipe " .. recipeID),
    ns.count(#entry.i, "reagent")))
  return true
end

-- `ranked`: the event named a recipe level or another base recipe, so the
-- book's reagents may be another rank's.
local function recipeLearned(recipeID, baseID, ranked)
  local character = ns.Api.CharacterKey()
  if not ranked and isTracked(character, recipeID) then return "already known" end
  local why = "it names a recipe level"
  if not ranked then
    local ok, added, reason = pcall(learnFromBook, recipeID)
    if ok and added then return "added from the book" end
    why = ok and reason or "error"
  end
  local entry = { r = recipeID, b = baseID ~= recipeID and baseID or nil }
  local ok, hint = pcall(recipeHint, recipeID)
  if ok and hint then entry.p, entry.n = hint.key, hint.name end
  if addLearned(ns.Api.CharacterKey(), entry) then
    ns.print(("Learned recipe %d: items stay held until a scan lists it. Open %s."):format(recipeID,
      entry.n and ("the " .. entry.n .. " window") or "its profession window"))
  end
  return "waits for a window: " .. tostring(why)
end

-- Where the spellbook places a learned spell: "ordinary", the profession
-- whose ability slots hold it, or nil and why when that cannot be shown.
local function spellPlace(ctx, spellID, skillLineIndex)
  local book = type(C_SpellBook) == "table" and C_SpellBook or nil
  local bank = type(Enum) == "table" and type(Enum.SpellBookSpellBank) == "table" and Enum.SpellBookSpellBank.Player
  if not book or bank == nil or type(book.FindSpellBookSlotForSpell) ~= "function"
    or type(book.GetSpellBookItemInfo) ~= "function" or type(book.GetSpellBookSkillLineInfo) ~= "function" then
    return nil, "spellbook unavailable"
  end
  -- Not hidden, not in flyouts, learned, active specialization only.
  local ok, slot, slotBank = pcall(book.FindSpellBookSlotForSpell, spellID, false, false, false, false)
  slot = ok and positive(slot) or nil
  if not slot or slotBank ~= bank then return nil, "not in the spellbook" end
  local okInfo, info = pcall(book.GetSpellBookItemInfo, slot, bank)
  if not okInfo or type(info) ~= "table"
    or (positive(info.spellID) ~= spellID and positive(info.actionID) ~= spellID) then
    return nil, "its spellbook slot shows something else"
  end
  for _, p in ipairs(ctx.identity.list) do
    local offset, count = ns.toInteger(p.spellOffset), ns.toInteger(p.numSpells)
    if not offset or offset < 0 or not count or count < 0 or count > Craft.MAX_PROFESSION_ABILITIES then
      return nil, "profession ability slots unreadable"
    end
    if slot > offset and slot <= offset + count then return p end
  end
  local line = positive(info.skillLineIndex)
  if not line or (skillLineIndex ~= nil and ns.toInteger(skillLineIndex) ~= line) then
    return nil, "in another spellbook section than reported"
  end
  local okLine, lineInfo = pcall(book.GetSpellBookSkillLineInfo, line)
  if not okLine or type(lineInfo) ~= "table" then return nil, "spellbook section unreadable" end
  local first, size = ns.toInteger(lineInfo.itemIndexOffset), ns.toInteger(lineInfo.numSpellBookItems)
  if not first or not size or slot <= first or slot > first + size then
    return nil, "outside its spellbook section"
  end
  return "ordinary"
end

-- What a learned spell is: "ordinary", "talent", the profession it is an
-- ability of, or nil when that cannot be shown; and why.
local function spellVerdict(spellID, skillLineIndex)
  local ctx = lookupContext()
  if not ctx then return nil, "recipe lookup not ready" end
  local found, namesProfession = lookupProfessions(ctx, spellID)
  -- A spell the lookup cannot answer for, or names a profession for, may be
  -- a recipe: never proven ordinary.
  if found == nil then return nil, "no answer from the recipe lookup" end
  if namesProfession then return nil, "the recipe lookup names a profession" end
  local place, bookWhy = spellPlace(ctx, spellID, skillLineIndex)
  if place then return place, "found in the spellbook" end
  local talent, talentWhy = ns.Talents.Find(spellID)
  if not talent then return nil, bookWhy .. "; " .. talentWhy end
  if ns.Book.Lists(spellID) then return nil, "a talent, but also listed as a recipe" end
  return "talent", "talent tree " .. talent.tree
end

--- What AVB makes of a spell now, for `/avb craft spell`. Reads only.
--- Returns "ordinary", "talent", "recipe", a profession's name or nil, why,
--- and report lines.
function Craft.InspectSpell(spellID)
  local character = ns.Api.CharacterKey()
  local verdict, why
  if isTracked(character, spellID) then
    verdict, why = "recipe", "already learned"
  elseif ns.Book.Usable(character, spellID) then
    verdict, why = "recipe", "in the recipe book"
  else
    local ok, place, reason = pcall(spellVerdict, spellID)
    verdict, why = ok and place or nil, ok and reason or "a game call failed"
    if type(verdict) == "table" then verdict = verdict.name end
  end
  local lines = {}
  local function check(name, fn)
    local ok, text = pcall(fn)
    lines[#lines + 1] = name .. ": " .. (ok and text or "a game call failed")
  end
  local ctx
  check("Recipe lookup", function()
    ctx = lookupContext()
    if not ctx then return "not ready" end
    local ok, info = call(ctx.api.GetProfessionInfoByRecipeID, spellID)
    if not ok or type(info) ~= "table" then return "no answer" end
    local id = positive(info.professionID) or positive(info.parentProfessionID)
    return id and ("names profession " .. id) or "names no profession"
  end)
  check("Spellbook", function()
    if not ctx then return "not checked" end
    local place, reason = spellPlace(ctx, spellID)
    return place == "ordinary" and "an ordinary spell" or (place and "ability of " .. place.name or reason)
  end)
  check("Talent tree", function()
    local talent, reason = ns.Talents.Find(spellID)
    if not talent then return reason end
    return ("found (tree %d, node %d, definition %d, config %d, spec group %s)"):format(talent.tree, talent.node,
      talent.definition, talent.config, tostring(talent.group or "unknown"))
  end)
  check("Listed as a recipe", function() return ns.Book.Lists(spellID) and "yes" or "no" end)
  check("Game says class talent", function()
    return tostring(ns.Talents.ClientSays(spellID)):gsub("nil", "no answer") .. " (not used)"
  end)
  return verdict, why, lines
end

-- Seconds after the event at which an unproven spell is looked at again: the
-- spellbook may lag behind it. The scans are out of date meanwhile.
local SPELL_RETRIES = { 1, 3, 10 }

-- Returns the outcome in words, and true when it will be looked at again.
local function spellLearned(spellID, skillLineIndex, attempt)
  local ok, place, why = pcall(spellVerdict, spellID, skillLineIndex)
  if not ok then place, why = nil, "a game call failed" end
  local record = characterRecord(false)
  if place == "ordinary" or place == "talent" then
    Craft.Release(spellID)
    return place == "talent" and "class talent, " .. why or "ordinary spell"
  elseif place and record then
    -- A profession ability, not a recipe: only that profession may change.
    if record.scans[place.key] then markScan(record.scans[place.key]) end
    Craft.Release(spellID)
    return "ability of " .. place.name
  end
  if attempt == 1 then markAll(spellID) end
  local delay = SPELL_RETRIES[attempt]
  if record and delay and ns.Book.After(delay - (SPELL_RETRIES[attempt - 1] or 0), function()
    local outcome, again = spellLearned(spellID, skillLineIndex, attempt + 1)
    -- The last word on it, for the saved log.
    if not again then ns.Book.Log(("spell %d, later: %s"):format(spellID, outcome)) end
  end) then
    return "not proven ordinary yet: " .. why, true
  end
  local names = Craft.Settle(spellID)
  if #names > 0 then
    ns.print(("Learned spell %d may be a recipe. Out of date, open once: %s. Why: /avb craft spell %d"):format(
      spellID, table.concat(names, ", "), spellID))
  end
  return "not proven ordinary: " .. why
end

--- Handles a learn event (Craft.LEARN_EVENTS) with its arguments.
function Craft.OnLearnEvent(event, first, second, third)
  local kind = Craft.LEARN_EVENTS[event]
  if not kind then return end
  local id = positive(first)
  local outcome
  if not id then
    markAll()
    outcome = "no usable ID: every scan out of date"
  elseif kind == "recipe" then
    local base = positive(third)
    outcome = recipeLearned(id, base ~= id and base or nil,
      (second ~= nil and second ~= 0 and second ~= 1) or (third ~= nil and base ~= id))
    -- Marks its spell event made are not needed: the recipe itself is either
    -- recorded or waiting, which holds more.
    Craft.Release(id)
  elseif isTracked(ns.Api.CharacterKey(), id) then
    outcome = "a recipe already handled"
  elseif ns.Book.Usable(ns.Api.CharacterKey(), id) then
    outcome = recipeLearned(id)
  else
    outcome = spellLearned(id, second, 1)
  end
  ns.Book.Log(("%s %s %s %s: %s"):format(event, tostring(first), tostring(second), tostring(third), outcome))
end

--- Turns a character's automatically added recipes back into waiting ones:
--- all of them, or those of profession `key` / with ID `recipeID`.
local function autoToWaiting(character, record, key, recipeID)
  for i = #(record.auto or {}), 1, -1 do
    local entry = record.auto[i]
    if (not key or entry.k == key) and (not recipeID or entry.r == recipeID) then
      table.remove(record.auto, i)
      addLearned(character, { r = entry.r })
    end
  end
  if record.auto and #record.auto == 0 then record.auto = nil end
end

--- The recipe book can no longer answer for a recipe: hold for a window.
function Craft.RejectAuto(recipeID)
  for character, record in pairs(ns.db.craft) do autoToWaiting(character, record, nil, recipeID) end
end

--- `/avb craft reset`: clears scans, declarations and recorded reagents, but
--- never that a recipe was learned.
function Craft.Reset()
  for character, record in pairs(ns.db.craft) do autoToWaiting(character, record) end
  ns.db.reagents, ns.db.reagentSources, ns.db.craft = {}, {}, {}
  ns.Book.Clear()
end

--- Notes this character's profession skill ranks: the lowest rank seen since
--- each stored scan (Craft.Record resets it). A rank that cannot be read is
--- forgotten, which leaves that profession's gray recipes uncertain.
function Craft.NoteRanks()
  local record = characterRecord(false)
  if not record then return end
  local ranks = Craft.Ranks()
  if not ranks then return end
  record.ranks = record.ranks or {}
  for key in pairs(record.scans) do
    local live, low = ranks[key], record.ranks[key]
    if live == false then
      record.ranks[key] = nil
    elseif live and low and (live.b < low.b or live.e < low.e) then
      record.ranks[key] = { b = math.min(live.b, low.b), e = math.min(live.e, low.e) }
    end
  end
end

--- Declares the character's crafting professions (`names` is a list), or
--- that it crafts nothing (`names` is nil). Returns the character, or nil and
--- a reason.
function Craft.Declare(names)
  local record, character = characterRecord(true)
  if not record then return nil, "character name unavailable" end
  record.declared = {}
  record.none = names == nil
  record.noneIdentity = nil
  if record.none then
    local identity = Craft.Identity()
    record.noneIdentity = identity and identity.fingerprint or nil
  end
  for _, name in ipairs(names or {}) do
    local key = professionKey(name)
    if key and key ~= "" then record.declared[key] = name end
  end
  return character
end

--- Forgets this character's stored scan of a profession.
function Craft.Forget(name)
  local record, character = characterRecord(false)
  local key = professionKey(name)
  if not record or not character or not key or not record.scans[key] then return false end
  record.scans[key] = nil
  autoToWaiting(character, record, key)
  local source = character .. "|" .. key
  for id, sources in pairs(ns.db.reagentSources) do
    if sources[source] then
      sources[source] = nil
      if not next(sources) then
        ns.db.reagentSources[id] = nil
        ns.db.reagents[id] = nil
      end
    end
  end
  return true
end

function Craft.IsReagent(itemID)
  return ns.db.reagents[itemID] == true
end

--- What the open modern window lists, for `/avb craft probe`: report lines,
--- with one per recipe when there are few. Reads only.
function Craft.InspectWindow()
  local api = modernApi()
  local okReady, ready = call(api and api.IsTradeSkillReady)
  if not okReady or ready ~= true then return {} end
  local snap = modernSnapshot(api)
  local ok, ids = call(api.GetAllRecipeIDs)
  if not snap.info or not ok or type(ids) ~= "table" then return { "open window: unreadable" } end
  local name, lines, learned = tostring(snap.info.professionName), {}, 0
  local spellBook = type(C_SpellBook) == "table" and C_SpellBook or {}
  for _, id in ipairs(ids) do
    local okInfo, info = call(api.GetRecipeInfo, id)
    info = okInfo and type(info) == "table" and info or {}
    if info.learned == true then learned = learned + 1 end
    if #ids <= 12 then
      local okOwner, owner = call(api.GetProfessionInfoByRecipeID, id)
      owner = okOwner and type(owner) == "table" and owner or {}
      local okKnown, known = call(spellBook.IsSpellKnown, id)
      lines[#lines + 1] = ("recipe %s %s: learned %s, spell known %s, profession %s, parent %s"):format(tostring(id),
        tostring(info.name), tostring(info.learned), okKnown and tostring(known) or "no answer",
        tostring(owner.professionID), tostring(owner.parentProfessionID))
    end
  end
  table.insert(lines, 1, ("open window: %s (profession %s, data %s), %d listed, %d learned"):format(name,
    tostring(snap.professionID), tostring(snap.sourceCounter), #ids, learned))
  if learned == 0 then
    lines[#lines + 1] = "nothing learned: " .. (emptyDoubt(api, name, snap.professionID, Craft.Identity(), ids)
      or "confirmed by the listed recipes")
  end
  return lines
end

-- ============================================================================
-- Material tiers
-- ============================================================================

local function itemName(id)
  return ns.Api.ItemName(id) or ("item " .. tostring(id))
end

local function sourceLabel(source)
  if source == "legacy" then return "data recorded before 1.2.0" end
  if source == "foreign" then return "someone else's profession window" end
  if source == "unknown" then return "a window of an unknown character" end
  local character, key = source:match("^(.*)|(.*)$")
  local record = character and ns.db.craft[character]
  local scan = record and record.scans[key]
  return ("%s on %s"):format(scan and scan.name or key or source, character or "?")
end

-- ============================================================================
-- Other characters
-- ============================================================================
-- Every recorded character's recipes count for every character, unless this
-- one opted out (ns.db.craftOwnOnly, 1.19.0). Then recipes and sources of
-- characters that are certainly someone else are left out of Craft.Model.
-- Saved scans, sources and recipes stay as they are.

-- "Name" or "Name-Realm" as Api.CharacterKey makes it: returns the name and
-- the realm (or nil), or nothing for any other text or a name still loading.
local function splitCharacter(character)
  if type(character) ~= "string" or character:find("[%c|]") then return nil end
  local name, realm = character:match("^([^-]+)%-(.+)$")
  name = name or character
  if name == "" or name:find("[%s%p]") or name:lower() == "unknown" or name == UNKNOWNOBJECT then return nil end
  -- Capitalization is not enough evidence that a saved character is someone else.
  return name:lower(), realm and realm:lower() or nil
end

-- Whether `character` is certainly not `current`. The realm is not always
-- available, so the same name with and without one may be the same character.
local function isOther(character, current)
  local name, realm = splitCharacter(character)
  local ownName, ownRealm = splitCharacter(current)
  if not name or not ownName then return false end
  return name ~= ownName or (realm ~= nil and ownRealm ~= nil and realm ~= ownRealm)
end

--- Whether other characters' recipes count for this character: true unless it
--- opted out and can be named.
function Craft.AltsIncluded()
  local current = ns.Api.CharacterKey()
  return not (splitCharacter(current) and ns.db.craftOwnOnly[current] == true)
end

--- Counts (or, with false, leaves out) other characters' recipes for this
--- character only. Returns true, or nil and why it cannot.
function Craft.SetAlts(on)
  if ns.Seller.IsBusy() then return nil, "a sale is running" end
  local current = ns.Api.CharacterKey()
  if not splitCharacter(current) then return nil, "this character's name is unreadable" end
  ns.db.craftOwnOnly[current] = not on or nil
  return true
end

--- The characters left out for this one, as a set, and a list of those that
--- still count because they may be this character or cannot be identified. One
--- without any saved recipe data (a damaged record) is in neither, so whatever
--- names it stays unconfirmed.
function Craft.LeftOut()
  local left, unclear = {}, {}
  if Craft.AltsIncluded() then return left, unclear end
  local current = ns.Api.CharacterKey()
  for character, record in pairs(ns.db.craft) do
    if character ~= current then
      if not isOther(character, current) then
        unclear[#unclear + 1] = character
      elseif next(record.scans) or record.auto or ns.db.craftLearned[character] then
        left[character] = true
      end
    end
  end
  table.sort(unclear)
  return left, unclear
end

--- Whose recipes count, in words, for the status texts.
function Craft.ScopeText()
  if Craft.AltsIncluded() then return "this character's and all other recorded characters'" end
  local left, unclear = Craft.LeftOut()
  local names = sortedKeys(left)
  local shown = table.concat(names, ", ", 1, math.min(#names, 5))
  return "this character's only; left out: " .. (#names > 0 and shown or "none recorded")
    .. (#names > 5 and (" and %d more"):format(#names - 5) or "")
    .. (#unclear > 0 and ("; still counted, may be this character: " .. table.concat(unclear, ", ")) or "")
end

local function trustedScan(scan)
  return type(scan) == "table" and scan.complete == true and not scan.stale and scan.version == Craft.SCAN_VERSION
    and type(scan.graph) == "table"
end

-- Marks every material a character's saved recipes use, current or not.
local function noteUses(record, uses)
  for _, scan in pairs(record.scans) do
    for _, entry in ipairs(scan.graph or {}) do
      for _, id in ipairs(entry.r) do uses[id] = true end
    end
  end
  for _, entry in ipairs(record.auto or {}) do
    for _, id in ipairs(entry.i) do uses[id] = true end
  end
end

-- Whether a skill rank is at least the one a scan's tiers were read at.
local function rankHolds(rank, scanned)
  return type(rank) == "table" and type(scanned) == "table" and type(rank.b) == "number"
    and type(rank.e) == "number" and type(scanned.b) == "number" and type(scanned.e) == "number"
    and rank.b >= scanned.b and rank.e >= scanned.e
end

-- Whether a trusted scan's gray tiers still hold. A recipe turns gray as the
-- skill rises and can only turn active again if the rank (or its modifier)
-- drops, for example after unlearning and relearning the profession. So gray
-- holds only when the scan recorded its rank and neither the lowest rank
-- noted since (Craft.NoteRanks) nor, for this character, the live rank is
-- below it. A rise keeps the scan's tiers: recipes that turned gray since
-- stay active until the window is scanned again.
local function grayHolds(character, key, record, scan, current, live)
  if not rankHolds(type(record.ranks) == "table" and record.ranks[key] or nil, scan.rank) then return false end
  if character ~= current then return true end
  return live ~= nil and rankHolds(live[key], scan.rank)
end

--- The material model from the trusted scans of every character that counts
--- (Craft.LeftOut; all of them with `everyone`):
--- `trusted[source]`, `needed[item] = { label, via, uncertain }` (what active
--- or uncertain recipes use, followed from each output item to its inputs
--- across professions and characters, cycle-safe) and `grayUse[item][label]`.
--- `altUse[item]`: characters left out use it, by any record of theirs.
function Craft.Model(everyone)
  local trusted, producers, needed, grayUse, queue = {}, {}, {}, {}, {}
  local current = ns.Api.CharacterKey()
  -- A character with a learned recipe no scan has listed yet: none of its
  -- scans count (the recipe may use any material).
  local waiting = {}
  local left, counted, altUse = everyone and {} or Craft.LeftOut(), {}, {}
  for character, record in pairs(ns.db.craft) do
    if left[character] then
      noteUses(record, altUse)
    else
      counted[character] = record
    end
  end
  for character in pairs(counted) do waiting[character] = #Craft.Learned(character) > 0 end
  local okRanks, live = pcall(Craft.Ranks)
  if not okRanks then live = nil end
  for character, record in pairs(counted) do
    for key, scan in pairs(type(record) == "table" and record.scans or {}) do
      if trustedScan(scan) and not waiting[character] then
        local label = ("%s on %s"):format(scan.name, character)
        local gray = grayHolds(character, key, record, scan, current, live)
        trusted[character .. "|" .. key] = true
        for _, entry in ipairs(scan.graph) do
          if entry.o then
            producers[entry.o] = producers[entry.o] or {}
            table.insert(producers[entry.o], entry.r)
          end
          for _, id in ipairs(entry.r) do
            if entry.t == "t" and gray then
              grayUse[id] = grayUse[id] or {}
              grayUse[id][label] = true
            elseif not needed[id] then
              needed[id] = { label = label, uncertain = entry.t ~= "a", rank = entry.t == "t" }
              queue[#queue + 1] = id
            end
          end
        end
      end
    end
    -- Recipes added from the recipe book: their tier is unknown until a scan
    -- lists them, so they count as active, and so do their ingredients' inputs.
    for _, entry in ipairs(record.auto or {}) do
      for _, id in ipairs(entry.i) do
        if not needed[id] then
          needed[id] = { label = ("%s on %s"):format(entry.n or ("recipe " .. entry.r), character), auto = true }
          queue[#queue + 1] = id
        end
      end
    end
  end
  local i = 1
  while i <= #queue do
    local item = queue[i]
    i = i + 1
    for _, reagents in ipairs(producers[item] or {}) do
      for _, id in ipairs(reagents) do
        if not needed[id] then
          needed[id] = { label = needed[item].label, via = item, uncertain = needed[item].uncertain,
            rank = needed[item].rank, auto = needed[item].auto }
          queue[#queue + 1] = id
        end
      end
    end
  end
  -- Untrusted or legacy facts also propagate backwards: if an intermediate
  -- might be needed, a recipe's inputs might be needed to make it. Never
  -- release those inputs just because the producer itself is gray.
  local unconfirmed, pending = {}, {}
  for id in pairs(ns.db.reagents) do
    local missing = {}
    for source in pairs(ns.db.reagentSources[id] or { legacy = true }) do
      local character = source:match("^([^|]+)|[^|]+$")
      local key = character and source:sub(#character + 2)
      -- A malformed profession suffix is not positive evidence of alt provenance.
      if key and (key ~= professionKey(key) or key == "unknown" or key:find("%c")
        or not key:find("[^%s%p%d]")) then character = nil end
      if character and left[character] then
        altUse[id] = true
      elseif not trusted[source] then
        missing[#missing + 1] = sourceLabel(source)
      end
    end
    if #missing > 0 then
      table.sort(missing)
      unconfirmed[id] = { reason = "seen in " .. table.concat(missing, ", ") .. " without a current complete scan" }
      pending[#pending + 1] = id
    end
  end
  i = 1
  while i <= #pending do
    local item = pending[i]
    i = i + 1
    for _, reagents in ipairs(producers[item] or {}) do
      for _, id in ipairs(reagents) do
        if not unconfirmed[id] then
          unconfirmed[id] = { reason = "an ingredient of unconfirmed " .. itemName(item) }
          pending[#pending + 1] = id
        end
      end
    end
  end
  return { trusted = trusted, needed = needed, grayUse = grayUse, unconfirmed = unconfirmed, altUse = altUse }
end

--- The tier of a recorded crafting material, or nil when the item is not a
--- recorded reagent: { tier = "active" | "unconfirmed" | "outgrown", reason }.
function Craft.Classify(itemID, model)
  model = model or Craft.Model()
  -- Trusted scans decide first, recorded or not (a prune never hides them).
  if not ns.db.reagents[itemID] and not model.needed[itemID] and not model.grayUse[itemID]
    and not model.altUse[itemID] then return nil end
  -- An unconfirmed source must remain held even when another trusted recipe
  -- also uses the item: the optional active-material limit cannot override it.
  if model.unconfirmed[itemID] then
    return { tier = "unconfirmed", reason = model.unconfirmed[itemID].reason
      .. "; review scans and /avb craft prune" }
  end
  local need = model.needed[itemID]
  if need then
    if need.auto then
      return { tier = "active", reason = ("%s%s was learned since the last scan"):format(need.via
        and ("an ingredient of %s: "):format(itemName(need.via)) or "", need.label) }
    end
    local what = need.uncertain and "has a recipe whose skill-up state is unknown" or "can still gain skill"
    if need.rank then
      local why = "skill rank not confirmed since its scan, so a gray recipe may be active again"
      if need.via then
        return { tier = "active", reason = ("an ingredient of %s, which %s uses: %s"):format(itemName(need.via),
          need.label, why) }
      end
      return { tier = "active", reason = ("%s has a gray recipe using it: %s"):format(need.label, why) }
    end
    if need.via then
      return { tier = "active", reason = ("an ingredient of %s, which %s uses: %s"):format(itemName(need.via),
        need.label, what) }
    end
    return { tier = "active", reason = ("%s %s from a recipe using it"):format(need.label, what) }
  end
  local uses = sortedKeys(model.grayUse[itemID] or {})
  local alts = model.altUse[itemID] and "; other characters' recipes for it are not counted (/avb craft alts)" or ""
  if #uses > 0 then
    return { tier = "outgrown", reason = "only gray recipes use it: " .. table.concat(uses, ", ") .. alts }
  end
  return { tier = "outgrown", reason = "no current recipe uses it" .. alts }
end

--- Counts recorded materials by tier.
function Craft.TierCounts()
  local model = Craft.Model()
  local counts = { active = 0, unconfirmed = 0, outgrown = 0 }
  for id in pairs(ns.db.reagents) do
    local class = Craft.Classify(id, model)
    counts[class.tier] = counts[class.tier] + 1
  end
  return counts
end

--- Drops the sources that can never be confirmed (legacy, someone else's
--- window, unknown character). A material left with no source is no longer a
--- recorded reagent. Without `apply`, only reports. Returns a summary.
function Craft.Prune(apply)
  local summary = { dropped = {}, kept = 0, unscanned = {} }
  local model = Craft.Model(true) -- it is about every character's data
  for id in pairs(ns.db.reagents) do
    local sources = ns.db.reagentSources[id] or { legacy = true }
    local keep = {}
    for source in pairs(sources) do
      if source ~= "legacy" and source ~= "foreign" and source ~= "unknown" then keep[source] = true end
    end
    if next(keep) then
      summary.kept = summary.kept + 1
      if apply then ns.db.reagentSources[id] = keep end
    else
      summary.dropped[#summary.dropped + 1] = id
    end
  end
  table.sort(summary.dropped)
  if apply then
    for _, id in ipairs(summary.dropped) do
      ns.db.reagents[id] = nil
      ns.db.reagentSources[id] = nil
    end
  end
  for character, record in pairs(ns.db.craft) do
    for key, scan in pairs(record.scans) do
      if not model.trusted[character .. "|" .. key] then
        summary.unscanned[#summary.unscanned + 1] = ("%s on %s"):format(scan.name, character)
      end
    end
  end
  table.sort(summary.unscanned)
  return summary
end

-- Whether nothing was declared for a character, so its professions are detected.
local function isAutomatic(record)
  return not record or (not record.none and next(record.declared) == nil)
end

--- Whether a profession is one the guard follows on this character: declared,
--- or, when nothing is, one the game confirms can craft.
function Craft.Follows(record, identity, key)
  if not isAutomatic(record) then return not record.none and record.declared[key] ~= nil end
  for _, p in ipairs(identity.list or {}) do
    if p.key == key then return p.crafting == true end
  end
  return false
end

--- Returns true when this character's learned recipes are all recorded,
--- otherwise false and the reason. Reads only: detecting professions never
--- changes a declaration or a saved scan.
function Craft.Coverage()
  local record, character = characterRecord(false)
  if not character then return false, "character name unavailable" end
  local identity, identityProblem = Craft.Identity()
  if not identity then return false, "cannot read this character's professions (" .. identityProblem .. ")" end
  local automatic = isAutomatic(record)
  -- An empty profession list may not have loaded; skill lines cannot tell
  -- professions apart. Neither shows what the character crafts.
  if automatic and #(identity.list or {}) == 0 then
    return false, "declare this character's professions: /avb craft professions <names>, or /avb craft none"
  end
  record = record or { declared = {}, scans = {} }

  local learned = Craft.Learned(character)
  if #learned > 0 then
    return false, ("learned recipe %d is not in a scan yet: open %s%s"):format(learned[1].r,
      learned[1].n and ("the " .. learned[1].n .. " window") or "its profession window",
      #learned > 1 and (" (%d waiting, /avb craft learned)"):format(#learned) or "")
  end

  -- Detected professions that surely craft are followed; one that only might
  -- is not, so it is reported here in both cases.
  for _, p in ipairs(identity.list or {}) do
    if p.crafting ~= false and not Craft.Follows(record, identity, p.key) then
      if automatic then return false, "cannot tell whether " .. p.name .. " crafts" end
      return false, ("%s is one of this character's professions%s but is not declared"):format(p.name,
        p.crafting == nil and " (cannot tell whether it crafts)" or "")
    end
  end

  for _, key in ipairs(sortedKeys(record.scans)) do
    local scan = record.scans[key]
    if not Craft.Follows(record, identity, key) and (scan.reagents > 0 or not scan.dataComplete) then
      return false, ("%s was scanned (%s) but %s /avb craft forget %s"):format(scan.name,
        scan.reagents > 0 and "it has reagents" or "incompletely",
        automatic and "is not one of this character's crafting professions; if that is right:"
        or "is not declared; declare it or", scan.name)
    end
  end

  if record.none then
    if record.noneIdentity ~= identity.fingerprint then
      return false, "this character's professions changed since you declared none; declare again"
    end
    return true
  end

  local followed = record.declared
  if automatic then
    followed = {}
    for _, p in ipairs(identity.list) do
      if p.crafting then followed[p.key] = p.name end
    end
    if next(followed) == nil then
      return false, "the game reports no profession that crafts; if that is right: /avb craft none"
    end
  end
  for _, key in ipairs(sortedKeys(followed)) do
    local scan = record.scans[key]
    if not scan then return false, ("%s has not been scanned: open its window"):format(followed[key]) end
    if not scan.complete then return false, ("%s scan incomplete: %s"):format(scan.name, scan.reason or "unknown") end
    if scan.stale then return false, ("%s scan is out of date: reopen its window"):format(scan.name) end
    if scan.identity ~= identity.fingerprint then
      return false, ("%s scan is out of date: this character's professions changed since"):format(scan.name)
    end
  end
  return true
end

function Craft.HasProfessionApi()
  return modernApi() ~= nil or type(GetTradeSkillLine) == "function" or type(GetCraftDisplaySkillLine) == "function"
end

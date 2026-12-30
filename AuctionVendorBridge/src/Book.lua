-- Recipe book: learned recipes without reopening the profession window.
--
-- Nothing here relies on recipe data read with the windows closed; that is
-- not verified on WoW Forever. Instead:
--
-- 1. While a profession window is open and its scan passes every check
--    (Craft.lua), the reagents of every recipe it lists, learned or not, are
--    saved (Book.Note) with the client build they were read on.
-- 2. When NEW_RECIPE_LEARNED names such a recipe, its saved reagents are
--    protected at once (Book.Usable, Craft.OnLearnEvent). Anything missing,
--    ambiguous, from another build or for a profession without a current
--    complete scan leaves the 1.8.5 hold: open the window.
--
-- Closed-window answers can only add protection or prevent step 2 (Book.Veto,
-- Book.CheckLearned); they never release anything. `/avb craft probe`
-- reports how they compare with the saved scans, changing nothing.
--
-- Learning while the addon is off fires no event it can see. Book.OnLogin
-- compares money, experience and profession ranks with what it saw last; any
-- difference puts the character's scans out of date. Equal values are not
-- proof: learning a recipe item already in the bags changes none of them.

local _, ns = ...

local Book = {}
ns.Book = Book

-- After these, the values Book.Signature reads may have changed.
Book.SEEN_EVENTS = { PLAYER_MONEY = true, PLAYER_XP_UPDATE = true, SKILL_LINES_CHANGED = true, CHAT_MSG_SKILL = true }

Book.LOG_SIZE = 20
-- Reads per recipe and session: one good one, or this many failures.
local MAX_TRIES = 3
-- Seconds after login: when a mismatch is looked at again (the client may
-- still be loading), and when closed-window learned flags are checked.
local LOGIN_RETRIES = { 2, 5, 10 }
local LEARNED_CHECK_DELAY = 5

local tries = {}
local noteQueued = false

local function after(seconds, fn)
  if type(C_Timer) ~= "table" or type(C_Timer.After) ~= "function" then return false end
  return (pcall(C_Timer.After, seconds, function() ns.Commands.Watch(fn) end))
end
Book.After = after

--- Keeps the last learn events and probe results in the saved data, so a
--- copy of it shows what this client really reports.
function Book.Log(text)
  local log = ns.db.craftLog
  log[#log + 1] = tostring(text):sub(1, 200)
  while #log > Book.LOG_SIZE do table.remove(log, 1) end
end

-- ============================================================================
-- The book
-- ============================================================================

--- "version.build" of the client, or nil.
function Book.Build()
  if type(GetBuildInfo) ~= "function" then return nil end
  local ok, version, build = pcall(GetBuildInfo)
  if not ok or type(version) ~= "string" or version == "" or type(build) ~= "string" or build == "" then return nil end
  return version .. "." .. build
end

-- The recipes read on this client build ({} when there are none).
local function recipes()
  local build = Book.Build()
  local book = ns.db.craftBook
  return build and book.build == build and book.r or {}
end

local function sameSet(a, b)
  local set, n = {}, 0
  for _, id in ipairs(a) do
    if not set[id] then set[id], n = true, n + 1 end
  end
  local seen = {}
  for _, id in ipairs(b) do
    if not set[id] then return false end
    if not seen[id] then seen[id], n = true, n - 1 end
  end
  return n == 0
end

--- Whether a scan should read this listed recipe for the book. Recipes that
--- are one rank of several are left out: the event may mean another rank.
function Book.Wants(recipeID, info)
  return (tries[recipeID] or 0) < MAX_TRIES and Book.Build() ~= nil
    and info.previousRecipeID == nil and info.nextRecipeID == nil
end

--- Saves what a complete, owned scan of profession `key` read:
--- `read[recipeID] = { n = name?, i = { itemID, ... } }`, or false when it
--- could not be read. A recipe read differently before on the same build is
--- ambiguous and never used.
function Book.Note(key, read)
  local build = Book.Build()
  if not build then return end
  local book = ns.db.craftBook
  if book.build ~= build then
    book = { build = build, r = {} }
    ns.db.craftBook = book
  end
  for id, entry in pairs(read) do
    tries[id] = entry and MAX_TRIES or (tries[id] or 0) + 1
    local old = book.r[id]
    if entry and not old then
      book.r[id] = { k = key, n = entry.n, i = entry.i }
    elseif entry and not old.x and (old.k ~= key or not sameSet(old.i, entry.i)) then
      book.r[id] = { x = true }
      ns.Craft.RejectAuto(id)
    end
  end
end

--- Empties the book (`/avb craft reset`).
function Book.Clear()
  ns.db.craftBook = { r = {} }
  tries = {}
end

--- The saved recipe if learning it can be recorded for `character` without a
--- window, else nil and why not. Its profession must be declared, or detected
--- when nothing is declared (Craft.Follows), and have a complete scan made with
--- the professions the character has now.
function Book.Usable(character, recipeID)
  local entry = recipes()[recipeID]
  if not entry then return nil, "not recorded on this build" end
  if entry.x then return nil, "recorded with different reagents" end
  local record = character and ns.db.craft[character]
  if not record then return nil, "character unknown" end
  local scan = record.scans[entry.k]
  if not scan or not scan.complete or scan.version ~= ns.CRAFT_SCAN_VERSION then return nil, "no complete scan" end
  local identity = ns.Craft.Identity()
  if not identity or identity.fingerprint ~= scan.identity then return nil, "professions changed" end
  if not ns.Craft.Follows(record, identity, entry.k) then return nil, "profession not declared or detected" end
  return entry
end

--- Whether a closed-window read names a reagent the book does not. No answer,
--- or a partial one, says nothing.
function Book.Veto(recipeID, entry)
  local ok, live = pcall(ns.Craft.ReadReagents, recipeID)
  if not ok or not live then return false end
  local known = {}
  for _, id in ipairs(entry.i) do known[id] = true end
  for _, id in ipairs(live) do
    if not known[id] then return true end
  end
  return false
end

-- What a character's scans and automatic updates already list as learned.
local function knownRecipes(record)
  local known = {}
  for _, scan in pairs(record.scans) do
    for _, id in ipairs(scan.recipeIDs or {}) do known[id] = true end
  end
  for _, entry in ipairs(record.auto or {}) do known[entry.r] = true end
  return known
end

--- Whether anything saved names this ID as a recipe: the book (from any
--- build), or any character's scans, automatic or waiting recipes.
function Book.Lists(recipeID)
  if ns.db.craftBook.r[recipeID] then return true end
  for _, record in pairs(ns.db.craft) do
    if knownRecipes(record)[recipeID] then return true end
  end
  for _, waiting in pairs(ns.db.craftLearned) do
    for _, entry in ipairs(waiting) do
      if entry.r == recipeID or entry.b == recipeID then return true end
    end
  end
  return false
end

--- How many recipes of profession `key` are saved but not learned by the
--- character: the ones that need no window when learned.
function Book.Ready(record, key)
  local known, n = knownRecipes(record), 0
  for id, entry in pairs(recipes()) do
    if entry.k == key and not known[id] then n = n + 1 end
  end
  return n
end

-- ============================================================================
-- Learning while the addon is off
-- ============================================================================

--- Money, experience and base profession ranks as one string, or nil when any
--- of them cannot be read.
function Book.Signature()
  local ok, text = pcall(function()
    local money, xp = ns.toInteger(GetMoney()), ns.toInteger(UnitXP("player"))
    local current = ns.Craft.Ranks()
    if not money or not xp or not current then return nil end
    local ranks = {}
    for key, rank in pairs(current) do
      if not rank then return nil end
      ranks[#ranks + 1] = key .. ":" .. rank.b
    end
    table.sort(ranks)
    return ("%d|%d|%s"):format(money, xp, table.concat(ranks, ","))
  end)
  return ok and text or nil
end

--- Remembers the signature as seen (forgets it when unreadable).
function Book.NoteSeen()
  local character = ns.Api.CharacterKey()
  if character then ns.db.craftSeen[character] = Book.Signature() end
end

--- Notes the signature now and once more shortly after: a rank may lag
--- behind its event.
function Book.OnSeenEvent()
  Book.NoteSeen()
  if noteQueued then return end
  noteQueued = after(2, function()
    noteQueued = false
    Book.NoteSeen()
  end)
end

local function settleLogin(character, saved, attempt)
  if ns.Api.CharacterKey() == character and saved ~= nil and Book.Signature() == saved then
    ns.Craft.Release("login")
  elseif not LOGIN_RETRIES[attempt] or not after(LOGIN_RETRIES[attempt] - (LOGIN_RETRIES[attempt - 1] or 0),
    function() settleLogin(character, saved, attempt + 1) end) then
    local names = ns.Craft.Settle("login")
    if #names > 0 then
      ns.print((saved and "AVB missed some play on this character, so new recipes may be unknown."
        or "AVB has no record of this character's last session, so new recipes may be unknown.")
        .. " Open once: " .. table.concat(names, ", ") .. ".")
    end
  else
    return
  end
  Book.NoteSeen()
end

--- At login: puts the character's scans out of date unless money, experience
--- and ranks are what the addon saw last.
function Book.OnLogin()
  local character = ns.Api.CharacterKey()
  if not character then return end
  local saved = ns.db.craftSeen[character]
  if saved == nil or Book.Signature() ~= saved then
    if ns.Craft.MarkCharacter("login") then
      -- Without a saved signature there is nothing to wait for.
      settleLogin(character, saved, saved and 1 or #LOGIN_RETRIES + 1)
    else
      Book.NoteSeen()
    end
  end
  after(LEARNED_CHECK_DELAY, Book.CheckLearned)
end

-- C_TradeSkillUI.GetRecipeInfo(id).learned, or nil.
local function learnedFlag(recipeID)
  local api = type(C_TradeSkillUI) == "table" and C_TradeSkillUI or nil
  if not api or type(api.GetRecipeInfo) ~= "function" then return nil end
  local ok, info = pcall(api.GetRecipeInfo, recipeID)
  if not ok or type(info) ~= "table" or type(info.learned) ~= "boolean" then return nil end
  if info.recipeID ~= nil and info.recipeID ~= recipeID then return nil end
  return info.learned
end

--- Looks for saved recipes the game calls learned but no scan lists, and
--- handles each like a learn event. Only for professions where the answers
--- agree with the saved scan (every scanned recipe learned, if any, and at
--- least one other not learned). It can only add; finding nothing proves nothing.
function Book.CheckLearned()
  local character = ns.Api.CharacterKey()
  local record = character and ns.db.craft[character]
  if not record then return end
  local known, found = knownRecipes(record), {}
  for key, scan in pairs(record.scans) do
    local agrees = scan.complete and type(scan.recipeIDs) == "table"
    for _, id in ipairs(agrees and scan.recipeIDs or {}) do
      if learnedFlag(id) ~= true then
        agrees = false
        break
      end
    end
    if agrees then
      local new, unlearned = {}, false
      for id, entry in pairs(recipes()) do
        if entry.k == key and not known[id] then
          local flag = learnedFlag(id)
          if flag == false then unlearned = true elseif flag then new[#new + 1] = id end
        end
      end
      for _, id in ipairs(unlearned and new or {}) do found[#found + 1] = id end
    end
  end
  table.sort(found)
  for _, id in ipairs(found) do ns.Craft.OnLearnEvent("NEW_RECIPE_LEARNED", id) end
end

-- ============================================================================
-- Probe
-- ============================================================================

--- Compares what the recipe APIs answer now with the saved scans and book.
--- Reads only. Returns report lines, which are also kept in the log.
function Book.Probe()
  local api = type(C_TradeSkillUI) == "table" and C_TradeSkillUI or {}
  local record = ns.Craft.CharacterRecord(false) or { scans = {} }
  local function answer(name)
    if type(api[name]) ~= "function" then return "missing" end
    local ok, value = pcall(api[name])
    if not ok then return "error" end
    if type(value) == "table" then return #value .. " recipes" end
    return tostring(value)
  end
  local lines = { ("build %s, IsTradeSkillReady %s, IsDataSourceChanging %s, GetAllRecipeIDs %s"):format(
    Book.Build() or "unknown", answer("IsTradeSkillReady"), answer("IsDataSourceChanging"),
    answer("GetAllRecipeIDs")) }
  for _, line in ipairs(ns.Craft.InspectWindow()) do lines[#lines + 1] = line end

  local learned, other = { yes = 0, no = 0, none = 0 }, { yes = 0, no = 0, none = 0 }
  local reagents, owner = { same = 0, differ = 0, none = 0 }, { right = 0, wrong = 0, none = 0 }
  local known = knownRecipes(record)
  local ids = {}
  for id, entry in pairs(recipes()) do
    if record.scans[entry.k or ""] then ids[id] = entry end
  end
  for id in pairs(known) do ids[id] = ids[id] or {} end
  local identity = ns.Craft.Identity()
  local lines_by_key = {}
  for _, p in ipairs(identity and identity.list or {}) do lines_by_key[p.key] = p.skillLine end
  for id, entry in pairs(ids) do
    local flag = learnedFlag(id)
    local tally = known[id] and learned or other
    local slot = flag == nil and "none" or (flag and "yes" or "no")
    tally[slot] = tally[slot] + 1
    if entry.i then
      local ok, live = pcall(ns.Craft.ReadReagents, id)
      slot = (not ok or not live) and "none" or (sameSet(entry.i, live) and "same" or "differ")
      reagents[slot] = reagents[slot] + 1
    end
    local line = entry.k and lines_by_key[entry.k]
    if line then
      local belongs = ns.Craft.RecipeBelongs(id, line)
      slot = belongs == nil and "none" or (belongs and "right" or "wrong")
      owner[slot] = owner[slot] + 1
    end
  end
  lines[#lines + 1] = ("learned flag: scanned recipes %d yes, %d no, %d no answer; others %d yes, %d no, %d no answer")
    :format(learned.yes, learned.no, learned.none, other.yes, other.no, other.none)
  lines[#lines + 1] = ("reagents: %d same, %d different, %d no answer; profession: %d right, %d wrong, %d no answer")
    :format(reagents.same, reagents.differ, reagents.none, owner.right, owner.wrong, owner.none)
  for _, line in ipairs(lines) do Book.Log("probe: " .. line) end
  return lines
end

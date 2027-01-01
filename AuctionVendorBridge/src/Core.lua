-- Auction Vendor Bridge: core namespace, settings, saved variables and chat.
--
-- The addon vendors cheap items when selling a stack to a merchant instead of
-- on the auction house gives up at most a small, adjustable amount of
-- estimated auction proceeds (fresh Auctionator price after the 5% cut),
-- saving time and bag space. It is a standalone,
-- additive seller: it never reads or writes another addon's lists, and every
-- uncertain answer means "do not sell".

local ADDON_NAME, ns = ...
ns = ns or {}

ns.NAME = ADDON_NAME or "AuctionVendorBridge"
ns.VERSION = "1.22.0"
ns.SHORT = "AVB"

-- Identifies this addon to Auctionator.API.v1 (every v1 call takes a caller ID).
ns.CALLER_ID = "AuctionVendorBridge"

-- The auction house keeps 5% of the sale price.
ns.AH_CUT_PERCENT = 5

-- The merchant buyback tab holds 12 items, shared with everything else sold
-- (Dejunk, other addons, manual clicks) at every vendor. The per-batch limit
-- never exceeds it, but a further batch or any other sale can still push
-- earlier items out of buyback, and opening another merchant restores nothing.
ns.BUYBACK_SLOTS = 12

-- Schema 3 replaced the per-unit margin with the per-stack sacrifice limit.
-- Schema 5 requires new scans after correcting gray recipe classification.
-- Schema 6 (1.3.0) removes automatic selling: every sale is previewed and
-- confirmed by the owner.
ns.SCHEMA = 6

-- Craft scan format version; must match Craft.SCAN_VERSION.
-- Version 3 scans also store each learned recipe's tier, output and reagents.
ns.CRAFT_SCAN_VERSION = 4

-- "preview": on a merchant visit, show the merchant button and a one-line
-- chat hint when something could sell; "off": stay quiet at merchants (the
-- window and /avb sell still work). There is no automatic selling.
ns.MODES = { off = true, preview = true }
ns.THRESHOLD_MODES = { cash = true, level = true, fixed = true }

-- Largest per-stack limit any setting may produce: 10 gold.
ns.MAX_LIMIT_COPPER = 100000
-- Qualities the owner may enable. Poor (0) belongs to junk sellers such as
-- Dejunk; rare (3) and better are never sold by this addon.
ns.QUALITY_KEYS = { common = 1, uncommon = 2 }
ns.QUALITY_NAMES = { [1] = "common", [2] = "uncommon" }

-- Item classes the owner may enable as sale categories. Everything else is
-- never a candidate.
ns.CATEGORY_KEYS = { tradegoods = true, reagent = true, misc = true }

ns.LIMITS = {
  maxAgeDays = { 0, 7 },
  gearAgeDays = { 0, 7 },
  -- Per-stack sacrifice limit settings (copper unless noted).
  cashBasisPoints = { 1, 1000 }, -- 0.01% to 10% of carried money
  levelCopper = { 1, 1000 },     -- 1c to 10s per character level
  fixedCopper = { 0, ns.MAX_LIMIT_COPPER },
  thresholdMin = { 0, ns.MAX_LIMIT_COPPER },
  thresholdMax = { 0, ns.MAX_LIMIT_COPPER },
  -- Optional extra cap: the share of a unit's AH net that may be given up.
  -- 0 turns it off (the default).
  relativePercent = { 0, 100 },
  -- Crafting material tiers (copper unless noted).
  materialPercent = { 1, 100 },      -- outgrown limit: percent of the main limit
  materialFloor = { 0, 10000 },
  materialCeiling = { 0, 10000 },
  materialActiveCopper = { 0, 10000 }, -- active limit when active materials are not held
  baitFloorPercent = { 0, 100 },
  -- Both limit one confirmed batch (since 1.13.0). The saved names are older
  -- and stay, so existing settings keep working both ways.
  maxSalesPerVisit = { 1, ns.BUYBACK_SLOTS },
  soulboundPerVisit = { 1, ns.BUYBACK_SLOTS },
}

-- What a missing or invalid value in saved data means, and what the reset
-- commands restore. Never widen these: an older profile that lacks a key must
-- not start offering more. A first install starts from NEW_PROFILE instead.
-- gearAgeDays (1.21.0) and gearHistory (1.22.0) are the only exceptions, both
-- decided by the owner.
ns.DEFAULTS = {
  schema = ns.SCHEMA,
  mode = "preview",
  -- Auctionator ages are whole scan-day buckets. 0 means "seen in the current
  -- scan-day bucket", which can still be close to 24 hours old.
  maxAgeDays = 0,
  -- With sellGear: the same kind of age for plain unbound armor and weapons
  -- only, whatever maxAgeDays is (Rules.GearAgeLimit). Until 1.21.0 it was 0;
  -- the owner chose 2 for new and existing profiles alike.
  gearAgeDays = 2,
  -- With sellGear and gearAgeDays above 0: unbound gear whose latest quote is
  -- older than its limit may be judged on Auctionator's price history for that
  -- same key instead (Pricing.History).
  gearHistory = true,
  -- Sell a stack when max(0, (unitNet - unitVendor) * count) <= the limit.
  -- "cash": cashBasisPoints/10000 of carried money; "level": levelCopper per
  -- level; both kept within thresholdMin..thresholdMax. "fixed": fixedCopper.
  thresholdMode = "cash",
  cashBasisPoints = 20,
  levelCopper = 25,
  fixedCopper = 1000,
  thresholdMin = 100,
  thresholdMax = 5000,
  relativePercent = 0,
  -- Recorded crafting materials (Craft.Classify):
  --   active (a known recipe can still give skill-ups, directly or as an
  --   ingredient of one): held, or with materialActiveHold off, sold only
  --   within materialActiveCopper of replacement loss;
  --   outgrown (only gray recipes use it): sold within the material limit
  --   min(main limit, clamp(floor(main * materialPercent / 100), floor, ceiling))
  --   of replacement loss, when materialSell is on;
  --   unconfirmed (legacy, someone else's window, no current scan): held.
  materialSell = true,
  materialPercent = 10,
  materialFloor = 50,
  materialCeiling = 200,
  materialActiveHold = true,
  materialActiveCopper = 0,
  -- Opt-in: plain food/drink only, when the tooltip confirms no extra effects.
  sellFood = false,
  -- Opt-in per character: { [character] = its class }. Potions proven to
  -- restore mana and nothing else (Mana.lua).
  manaPotions = {},
  -- With it, a character whose class has no mana starts opted in; turning the
  -- option off is then kept as Mana.OFF. Only a first install sets it.
  manaAuto = false,
  -- Opt-in: plain, unmodified common/uncommon armor and weapons (Gear.lua).
  sellGear = false,
  -- Opt-in: soulbound armor and weapons that Forever Leveling BiS shows as
  -- strictly worse than the gear worn, on every spec line (Soulbound.lua).
  -- Vendor value only. Rare quality needs soulboundRare too; epic never.
  sellSoulbound = false,
  soulboundRare = false,
  soulboundPerVisit = 3,
  -- Hold green and rare soulbound gear when this character can disenchant (or
  -- that cannot be told). Only an explicit, confirmed opt-out turns it off.
  soulboundKeepDisenchant = true,
  -- With sellGear: random-suffix gear too, priced only from Auctionator's own
  -- key for that suffix (never the item-ID price); unclear prices hold.
  gearSuffix = true,
  -- Opt-in (with sellSoulbound): soulbound gear with effects (procs, on-use,
  -- resistances...) that Forever Leveling BiS scores lower on every spec line.
  -- The review lists each effect line, as the score may not count it.
  soulboundEffects = false,
  -- Opt-in (with sellSoulbound): soulbound armor and weapons of a type this
  -- character's class can never use (static class table, Soulbound.lua).
  soulboundUnusable = false,
  -- Opt-in (with sellSoulbound): soulbound armor and weapons this character
  -- cannot wear for 5 or more levels (Soulbound.AssessFuture). Unscored, and
  -- maybe an upgrade at that level: an exception, not a downgrade.
  soulboundFuture = false,
  -- Opt-in (with sellSoulbound): compare enchanted soulbound gear without its
  -- enchant or armor kit, instead of holding it for that alone. The review
  -- names what is ignored; it is lost with the item. Never on unbound gear.
  soulboundIgnoreEnchants = false,
  -- Opt-in: while a two-hander is worn, list plain one-handers that score lower
  -- as unticked rows to judge by hand. Never a proven downgrade, so it stays off
  -- for a first install too (not in NEW_PROFILE).
  soulboundWeaponReview = false,
  -- Opt-in: profession recipes (classes 9/1-11), unlearned ones too. Each
  -- stack also needs its replacement loss (full AH price minus vendor, x
  -- count) within the per-stack limit.
  sellRecipes = false,
  -- Ask Polestar.API.IsItemNeeded (v1) when Polestar is loaded.
  polestar = true,
  -- Hold when the auction price is below this percentage of the vendor price
  -- (possible 1c or bait listing). 1c listings are held too, except when the
  -- merchant pays exactly 1c as well (Rules.Evaluate).
  baitFloorPercent = 50,
  maxSalesPerVisit = 10,
  qualities = { [1] = true },
  categories = { tradegoods = true },
  -- Hold recorded recipe reagents, and hold everything for characters whose
  -- learned recipes are not all recorded (see Craft.lua). It cannot know
  -- supplies for recipes not learned yet: use the keep list for those.
  craftGuard = true,
  -- Per character: { [character] = true } where other characters' recipes are
  -- left out (Craft.LeftOut). Missing means they count, as before 1.19.0.
  craftOwnOnly = {},
  keep = {},
  allow = {},
  -- Per character: { [itemID] = name or true }, unticked in a review
  -- (Unticked.lua). `untickedLost`: { [character or "*"] = true } where damaged
  -- saved data could not be read, false once the owner started over.
  unticked = {},
  untickedLost = {},
  reagents = {},
  -- Per character: { none, noneIdentity, declared = { [key] = name }, scans = { [key] = scan } }.
  craft = {},
  -- Per character ("*" for an unnamed one): learned recipes no scan has
  -- listed yet (Craft.Learned). Kept apart so forget and reset leave them.
  craftLearned = {},
  -- Recipe book (Book.lua): { build, r = { [recipeID] = { k, n, i } or { x = true } } }.
  craftBook = { r = {} },
  -- Per character: money, experience and ranks last seen (Book.Signature).
  craftSeen = {},
  -- The last learn events and probe results, as text (Book.Log).
  craftLog = {},
  verbose = false,
}

-- What a first install (no saved data at all) sets apart from DEFAULTS: list
-- everything the rules can judge, as nothing sells before the review and a Yes
-- (owner's decision, 1.17.0). Saved at once, so later versions see an ordinary
-- profile. Every hold, limit and protection stays as in DEFAULTS.
ns.NEW_PROFILE = {
  schema = ns.SCHEMA,
  maxAgeDays = 7,
  qualities = { [1] = true, [2] = true },
  categories = { tradegoods = true, reagent = true, misc = true },
  sellFood = true,
  sellRecipes = true,
  sellGear = true,
  gearSuffix = true,
  sellSoulbound = true,
  soulboundRare = true,
  soulboundEffects = true,
  soulboundUnusable = true,
  soulboundFuture = true,
  soulboundIgnoreEnchants = true,
  soulboundPerVisit = 10,
  manaAuto = true,
  pendingNotice = "new",
}

-- ============================================================================
-- Helpers
-- ============================================================================

function ns.copy(value)
  if type(value) ~= "table" then return value end
  local out = {}
  for k, v in pairs(value) do out[k] = ns.copy(v) end
  return out
end

function ns.clamp(value, low, high)
  if value < low then return low end
  if value > high then return high end
  return value
end

--- Returns `value` if it is a finite integer, otherwise `nil`.
function ns.toInteger(value)
  if type(value) ~= "number" then return nil end
  if value ~= value or value == math.huge or value == -math.huge then return nil end
  if math.floor(value) ~= value then return nil end
  return value
end

function ns.formatMoney(copper)
  copper = tonumber(copper) or 0
  local negative = copper < 0
  if negative then copper = -copper end
  local gold = math.floor(copper / 10000)
  local silver = math.floor((copper % 10000) / 100)
  local rest = copper % 100
  local parts = {}
  if gold > 0 then parts[#parts + 1] = gold .. "g" end
  if silver > 0 then parts[#parts + 1] = silver .. "s" end
  if rest > 0 or #parts == 0 then parts[#parts + 1] = rest .. "c" end
  return (negative and "-" or "") .. table.concat(parts, " ")
end

--- "1 stack", "2 stacks": a count with its noun in the right number.
function ns.count(n, singular, plural)
  return n .. " " .. (n == 1 and singular or (plural or singular .. "s"))
end

--- Extracts an item ID from a number, numeric string, item link or item string.
function ns.parseItemId(input)
  if type(input) == "number" then return ns.toInteger(input) and input > 0 and input or nil end
  if type(input) ~= "string" then return nil end
  local id = input:match("|Hitem:(%d+)") or input:match("^%s*item:(%d+)") or input:match("^%s*(%d+)%s*$")
  id = tonumber(id)
  if id and id > 0 then return id end
  return nil
end

--- Parses an amount of money with explicit units: "1g 50s", "1g50s3c", "50s",
--- "25c". A bare number is ambiguous and rejected, except "0". Returns copper,
--- or nil for anything else.
function ns.parseMoney(text)
  if type(text) ~= "string" then return nil end
  text = text:lower():gsub("%s+", "")
  if text == "" then return nil end
  if text:match("^%d+$") then
    return tonumber(text) == 0 and 0 or nil
  end
  local total, seen = 0, {}
  local rest = text:gsub("(%d+)([gsc])", function(amount, unit)
    if seen[unit] then return "!" end
    seen[unit] = true
    total = total + tonumber(amount) * ({ g = 10000, s = 100, c = 1 })[unit]
    return ""
  end)
  if rest ~= "" or total > 1e9 then return nil end
  return total
end

--- Parses a percentage with up to two decimals ("0.2%", "0.25", "1") into
--- basis points (0.2% -> 20). Returns nil for anything else.
function ns.parseBasisPoints(text)
  if type(text) ~= "string" then return nil end
  local whole, frac = text:gsub("%s+", ""):match("^(%d+)%.?(%d?%d?)%%?$")
  if not whole or #whole > 6 then return nil end
  frac = (frac .. "00"):sub(1, 2)
  return tonumber(whole) * 100 + tonumber(frac)
end

-- ============================================================================
-- Chat
-- ============================================================================

function ns.print(message)
  local line = "|cff33ccffAVB|r: " .. tostring(message)
  if type(DEFAULT_CHAT_FRAME) == "table" and type(DEFAULT_CHAT_FRAME.AddMessage) == "function" then
    DEFAULT_CHAT_FRAME:AddMessage(line)
  else
    print(line)
  end
end

function ns.debug(message)
  if ns.db and ns.db.verbose then ns.print("|cff999999" .. tostring(message) .. "|r") end
end

-- ============================================================================
-- Saved variables
-- ============================================================================

local function sanitizeIdSet(value)
  local out = {}
  if type(value) ~= "table" then return out end
  for k, v in pairs(value) do
    local id = tonumber(k)
    if id and id > 0 and math.floor(id) == id and v then out[id] = v == true and true or v end
  end
  return out
end

--- A name fit for chat and saved data, or nil: no escape codes or line breaks.
function ns.cleanName(name)
  if type(name) ~= "string" then return nil end
  name = name:gsub("[|%c]", ""):sub(1, 100)
  return name ~= "" and name or nil
end

-- Remembered unticked items and where they were damaged. Nothing unreadable is
-- dropped quietly: an entry without a usable item ID marks its character, and
-- one without a usable character marks everyone ("*").
local function sanitizeUnticked(saved, savedLost)
  local out, lost, damaged = {}, {}, false
  if type(savedLost) == "table" then
    for character, state in pairs(savedLost) do
      if type(character) ~= "string" or character == "" then
        damaged = true
      else
        lost[character] = state ~= false or character == "*"
      end
    end
  elseif savedLost ~= nil then
    damaged = true
  end
  if saved ~= nil and type(saved) ~= "table" then damaged = true end
  for character, items in pairs(type(saved) == "table" and saved or {}) do
    if type(character) ~= "string" or character == "" then
      damaged = true
    elseif type(items) ~= "table" then
      lost[character] = true
    else
      local clean = {}
      for id, name in pairs(items) do
        local n = ns.toInteger(type(id) == "string" and id:match("^%d+$") and tonumber(id) or id)
        if n and n > 0 then clean[n] = ns.cleanName(name) or true else lost[character] = true end
      end
      if next(clean) then out[character] = clean end
    end
  end
  if damaged then
    -- New damage counts again for characters that had started over.
    for character, state in pairs(lost) do if state == false then lost[character] = nil end end
    lost["*"] = true
  end
  return out, lost
end

local function nonNegative(value)
  local n = ns.toInteger(value)
  return n ~= nil and n >= 0 and n or nil
end

local GRAPH_TIERS = { a = true, t = true, u = true }

--- A saved recipe graph: { { t = "a"|"t"|"u", o = outputItemID?, r = { itemID, ... } }, ... }.
--- Returns a clean copy, or nil if anything in it is malformed.
local function sanitizeGraph(graph)
  if type(graph) ~= "table" then return nil end
  local out = {}
  for _, entry in ipairs(graph) do
    if type(entry) ~= "table" or not GRAPH_TIERS[entry.t] or type(entry.r) ~= "table" then return nil end
    local o = entry.o
    if o ~= nil and not (ns.toInteger(o) and o > 0) then return nil end
    local r = {}
    for _, id in ipairs(entry.r) do
      local n = ns.toInteger(id)
      if not n or n <= 0 then return nil end
      r[#r + 1] = n
    end
    out[#out + 1] = { t = entry.t, o = o, r = r }
  end
  return out
end

-- A saved skill rank { b = base, e = base + modifier }, or nil.
local function sanitizeRank(rank)
  if type(rank) ~= "table" then return nil end
  local b, e = ns.toInteger(rank.b), ns.toInteger(rank.e)
  if not b or b < 0 or not e then return nil end
  return { b = b, e = e }
end

-- Saved learned recipes no scan has listed yet (Craft.Learned): entries
-- { r = recipeID, b = baseRecipeID?, p = key?, n = name? }, or nil for none.
-- An entry with an unreadable recipe ID cannot be found by a scan, so it is
-- kept under ID 0 (only a dismissal by ID 0 removes it): never dropped.
local function sanitizeLearned(list)
  if type(list) ~= "table" then return nil end
  local out = {}
  for _, entry in pairs(list) do
    local r = type(entry) == "table" and ns.toInteger(entry.r) or nil
    local b = type(entry) == "table" and ns.toInteger(entry.b) or nil
    local clean = { r = r and r > 0 and r or 0, b = b and b > 0 and b or nil }
    if type(entry) == "table" and type(entry.p) == "string" and type(entry.n) == "string" then
      clean.p, clean.n = entry.p, entry.n
    end
    out[#out + 1] = clean
  end
  table.sort(out, function(x, y) return x.r < y.r end)
  return #out > 0 and out or nil
end

-- A non-empty list of item IDs, or nil if anything in it is malformed.
local function sanitizeIds(list)
  if type(list) ~= "table" then return nil end
  local out, n = {}, 0
  for _ in pairs(list) do n = n + 1 end
  for _, id in ipairs(list) do
    if not ns.toInteger(id) or id <= 0 then return nil end
    out[#out + 1] = id
  end
  return n > 0 and #out == n and out or nil
end

-- The recipe book. A malformed entry is dropped: learning that recipe then
-- needs its window.
local function sanitizeBook(book)
  local out = { r = {} }
  if type(book) ~= "table" or type(book.build) ~= "string" or type(book.r) ~= "table" then return out end
  out.build = book.build
  for id, entry in pairs(book.r) do
    if ns.toInteger(id) and id > 0 and type(entry) == "table" then
      local ids = sanitizeIds(entry.i)
      if entry.x then
        out.r[id] = { x = true }
      elseif ids and type(entry.k) == "string" then
        out.r[id] = { k = entry.k, n = type(entry.n) == "string" and entry.n or nil, i = ids }
      end
    end
  end
  return out
end

-- Recipes added from the book. Returns the usable entries (or nil) and the
-- rest, which must wait for a window instead: never dropped.
local function sanitizeAuto(list)
  if list == nil then return nil, {} end
  if type(list) ~= "table" then return nil, { {} } end
  local out, broken = {}, {}
  for _, entry in pairs(list) do
    local ids = type(entry) == "table" and sanitizeIds(entry.i)
    if ids and ns.toInteger(entry.r) and entry.r > 0 and type(entry.k) == "string" then
      out[#out + 1] = { r = entry.r, k = entry.k, n = type(entry.n) == "string" and entry.n or nil, i = ids }
    else
      broken[#broken + 1] = { r = type(entry) == "table" and entry.r or nil }
    end
  end
  table.sort(out, function(x, y) return x.r < y.r end)
  return #out > 0 and out or nil, broken
end

local function sanitizeCraftRecord(record)
  local out = { none = false, declared = {}, scans = {} }
  if type(record) ~= "table" then return out end
  if type(record.ranks) == "table" then
    out.ranks = {}
    for key, rank in pairs(record.ranks) do
      if type(key) == "string" then out.ranks[key] = sanitizeRank(rank) end
    end
  end
  out.none = record.none == true
  if type(record.noneIdentity) == "string" then out.noneIdentity = record.noneIdentity end
  if type(record.declared) == "table" then
    for key, name in pairs(record.declared) do
      if type(key) == "string" and type(name) == "string" and key ~= "" then out.declared[key] = name end
    end
  end
  if type(record.scans) == "table" then
    for key, scan in pairs(record.scans) do
      if type(key) == "string" and type(scan) == "table" and type(scan.name) == "string" then
        local reagents = nonNegative(scan.reagents)
        local dataComplete = scan.dataComplete == true and reagents ~= nil
        local recipeIDs = nil
        if type(scan.recipeIDs) == "table" then
          recipeIDs = {}
          for _, id in ipairs(scan.recipeIDs) do
            local n = ns.toInteger(id)
            if n and n > 0 then recipeIDs[#recipeIDs + 1] = n end
          end
        end
        local graph = sanitizeGraph(scan.graph)
        -- Only the current scanner version's complete scans, with their recipe
        -- graph intact, are trusted.
        local complete = scan.complete == true and dataComplete and type(scan.identity) == "string"
          and scan.version == ns.CRAFT_SCAN_VERSION and graph ~= nil
        out.scans[key] = {
          name = scan.name,
          -- Only exact, consistent saved values stay complete; anything odd is incomplete.
          complete = complete,
          dataComplete = dataComplete,
          reason = (not complete and scan.complete == true and scan.version ~= ns.CRAFT_SCAN_VERSION)
            and "made by an older scanner version; reopen the window"
            or (type(scan.reason) == "string" and scan.reason or (not complete and "saved scan was not usable" or nil)),
          recipes = nonNegative(scan.recipes) or 0,
          listed = scan.listed == true or nil,
          -- An unknown or negative reagent count counts as "has reagents", which
          -- keeps an undeclared profession blocking coverage.
          reagents = reagents or 1,
          stale = scan.stale == true,
          rank = sanitizeRank(scan.rank),
          identity = type(scan.identity) == "string" and scan.identity or nil,
          version = ns.toInteger(scan.version),
          recipeIDs = recipeIDs,
          graph = complete and graph or nil,
        }
      end
    end
  end
  return out
end

local function sanitizeNumber(value, key)
  local limits = ns.LIMITS[key]
  local n = ns.toInteger(value)
  if n == nil then return ns.DEFAULTS[key] end
  return ns.clamp(n, limits[1], limits[2])
end

-- As sanitizeNumber, but a number out of range is damage, not a wish for the
-- nearest end: a broken value never becomes the widest limit.
local function sanitizeInRange(value, key)
  local n = ns.toInteger(value)
  return n and n >= ns.LIMITS[key][1] and n <= ns.LIMITS[key][2] and n or ns.DEFAULTS[key]
end

--- Returns a valid settings table built from `saved`, which may be missing,
--- partial, from an older schema or corrupt. Unknown keys are dropped. Only
--- no saved data at all (nil) is a new profile; an empty or corrupt one gets
--- DEFAULTS, as its owner may have had settings.
function ns.normalizeDb(saved)
  -- Any saved values make an existing profile, whatever its schema field says.
  local existing = type(saved) == "table" and next(saved) ~= nil
  if saved == nil then saved = ns.copy(ns.NEW_PROFILE) end
  if type(saved) ~= "table" then saved = {} end
  local d = ns.DEFAULTS
  local db = {}

  db.schema = ns.SCHEMA
  db.mode = ns.MODES[saved.mode] and saved.mode or d.mode
  db.maxAgeDays = sanitizeNumber(saved.maxAgeDays, "maxAgeDays")
  db.gearAgeDays = sanitizeInRange(saved.gearAgeDays, "gearAgeDays")
  -- Missing means on; a broken value means off.
  db.gearHistory = saved.gearHistory == nil or saved.gearHistory == true
  db.thresholdMode = ns.THRESHOLD_MODES[saved.thresholdMode] and saved.thresholdMode or d.thresholdMode
  for _, key in ipairs({ "cashBasisPoints", "levelCopper", "fixedCopper", "thresholdMin", "thresholdMax",
    "relativePercent", "materialPercent", "materialFloor", "materialCeiling", "materialActiveCopper" }) do
    db[key] = sanitizeNumber(saved[key], key)
  end
  if db.thresholdMin > db.thresholdMax then
    db.thresholdMin, db.thresholdMax = d.thresholdMin, d.thresholdMax
  end
  db.baitFloorPercent = sanitizeNumber(saved.baitFloorPercent, "baitFloorPercent")
  db.maxSalesPerVisit = sanitizeNumber(saved.maxSalesPerVisit, "maxSalesPerVisit")

  db.qualities = {}
  if type(saved.qualities) == "table" then
    for quality in pairs(ns.QUALITY_NAMES) do
      if saved.qualities[quality] == true then db.qualities[quality] = true end
    end
  else
    db.qualities = ns.copy(d.qualities)
  end

  db.categories = {}
  if type(saved.categories) == "table" then
    for key in pairs(ns.CATEGORY_KEYS) do
      if saved.categories[key] == true then db.categories[key] = true end
    end
  else
    db.categories = ns.copy(d.categories)
  end

  if saved.craftGuard == false then db.craftGuard = false else db.craftGuard = true end
  db.craftOwnOnly = {}
  for character, own in pairs(type(saved.craftOwnOnly) == "table" and saved.craftOwnOnly or {}) do
    if type(character) == "string" and character ~= "" and own == true then db.craftOwnOnly[character] = true end
  end
  db.verbose = saved.verbose == true
  db.sellFood = saved.sellFood == true
  db.manaPotions = {}
  if type(saved.manaPotions) == "table" then
    for character, class in pairs(saved.manaPotions) do
      if type(character) == "string" and character ~= "" and type(class) == "string" and class:match("^%u+$") then
        db.manaPotions[character] = class
      end
    end
  end
  db.manaAuto = saved.manaAuto == true
  db.sellGear = saved.sellGear == true
  db.sellSoulbound = saved.sellSoulbound == true
  db.soulboundRare = saved.soulboundRare == true
  db.soulboundPerVisit = sanitizeNumber(saved.soulboundPerVisit, "soulboundPerVisit")
  db.soulboundKeepDisenchant = saved.soulboundKeepDisenchant ~= false
  db.gearSuffix = saved.gearSuffix ~= false
  db.soulboundEffects = saved.soulboundEffects == true
  db.soulboundUnusable = saved.soulboundUnusable == true
  db.soulboundFuture = saved.soulboundFuture == true
  db.soulboundIgnoreEnchants = saved.soulboundIgnoreEnchants == true
  db.soulboundWeaponReview = saved.soulboundWeaponReview == true
  db.sellRecipes = saved.sellRecipes == true
  if db.materialFloor > db.materialCeiling then
    db.materialFloor, db.materialCeiling = d.materialFloor, d.materialCeiling
  end
  for _, key in ipairs({ "materialSell", "materialActiveHold", "polestar" }) do
    if type(saved[key]) == "boolean" then db[key] = saved[key] else db[key] = d[key] end
  end

  db.keep = sanitizeIdSet(saved.keep)
  db.allow = sanitizeIdSet(saved.allow)
  db.unticked, db.untickedLost = sanitizeUnticked(saved.unticked, saved.untickedLost)
  db.reagents = sanitizeIdSet(saved.reagents)
  -- Where each recorded reagent was seen: "Character|profession", "foreign"
  -- (someone else's window) or "unknown". A reagent without sources is legacy
  -- (recorded before 1.2.0, when no source was kept).
  db.reagentSources = {}
  if type(saved.reagentSources) == "table" then
    for id, sources in pairs(saved.reagentSources) do
      local n = tonumber(id)
      if n and n > 0 and math.floor(n) == n and db.reagents[n] and type(sources) == "table" then
        local clean = {}
        for source, flag in pairs(sources) do
          if type(source) == "string" and source ~= "" and flag == true then clean[source] = true end
        end
        if next(clean) then db.reagentSources[n] = clean end
      end
    end
  end

  db.craft = {}
  if type(saved.craft) == "table" then
    for character, record in pairs(saved.craft) do
      if type(character) == "string" then db.craft[character] = sanitizeCraftRecord(record) end
    end
  end
  db.craftLearned = {}
  if type(saved.craftLearned) == "table" then
    for character, list in pairs(saved.craftLearned) do
      if type(character) == "string" then db.craftLearned[character] = sanitizeLearned(list) end
    end
  end
  for character, record in pairs(db.craft) do
    local source = saved.craft[character]
    local auto, broken = sanitizeAuto(type(source) == "table" and source.auto or nil)
    record.auto = auto
    if #broken > 0 then
      for _, entry in ipairs(db.craftLearned[character] or {}) do broken[#broken + 1] = entry end
      db.craftLearned[character] = sanitizeLearned(broken)
    end
  end
  db.craftBook = sanitizeBook(saved.craftBook)
  db.craftSeen = {}
  for character, seen in pairs(type(saved.craftSeen) == "table" and saved.craftSeen or {}) do
    if type(character) == "string" and type(seen) == "string" then db.craftSeen[character] = seen end
  end
  db.craftLog = {}
  for _, text in ipairs(type(saved.craftLog) == "table" and saved.craftLog or {}) do
    if type(text) == "string" and #db.craftLog < 20 then db.craftLog[#db.craftLog + 1] = text end
  end
  -- Schema 1 kept { [character] = "scanned" | "none" }. "scanned" was set by
  -- any partial scan, so it is dropped; "none" was the owner's declaration.
  if type(saved.craftScan) == "table" then
    for character, state in pairs(saved.craftScan) do
      if type(character) == "string" and state == "none" and not db.craft[character] then
        db.craft[character] = { none = true, declared = {}, scans = {} }
      end
    end
  end

  -- An existing profile from any other schema (older, missing, malformed or
  -- unknown) gets a one-time notice about the current rules. A profile that
  -- had automatic selling on is told it is gone: it lands in preview (auto
  -- is no longer a mode), and every sale now needs a reviewed confirmation.
  if existing and ns.toInteger(saved.schema) ~= ns.SCHEMA then
    db.pendingNotice = saved.mode == "auto" and "rule-auto" or "rule"
  elseif saved.pendingNotice == "rule" or saved.pendingNotice == "rule-auto" or saved.pendingNotice == "new" then
    db.pendingNotice = saved.pendingNotice
  end

  return db
end

function ns.initDb()
  AuctionVendorBridgeDB = ns.normalizeDb(AuctionVendorBridgeDB)
  ns.db = AuctionVendorBridgeDB
  return ns.db
end

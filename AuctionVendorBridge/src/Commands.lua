-- Slash commands and diagnostics: /avb (also /auctionvendorbridge).

local _, ns = ...

local Commands = {}
ns.Commands = Commands

local HELP = {
  "/avb config - open the settings page (also /avb settings, /avb options, and Settings > AddOns)",
  "/avb status - settings, Auctionator, Dejunk and craft guard state",
  "/avb preview - list what would sell and what is held, with reasons (chat)",
  "/avb window - open the merchant preview window (also the AVB button on the merchant)",
  "/avb next - after a sale, list the next batch at the same merchant; it needs its own Yes",
  "/avb sell - list the stacks of the next batch, then ask Yes/No (merchant open)",
  "/avb confirm - confirm a pending sale when no popup is available",
  "/avb exclude <item> | include <item>|all | excluded - untick or tick an item's reviewed stacks, like the AVB "
    .. "window's tick boxes. Unticked items are remembered per character (the keep list is unchanged)",
  "/avb stop - stop selling",
  "/avb mode preview|off - merchant button and chat hint (default) or quiet. Nothing sells without your Yes",
  "/avb keep <item> | unkeep <item> | keeplist - never sell an item",
  "/avb allow <item> | unallow <item> | allowlist - let a craft-guarded item sell",
  "/avb why <item> - explain the decision for an item in your bags",
  "/avb limit - show the per-stack limit: the most estimated AH net (after the 5% cut) one stack may give up",
  "/avb limit cash [percent] | level [amount] | fixed [amount] - choose how the limit is set, e.g. "
    .. "/avb limit cash 0.2%, /avb limit level 25c, /avb limit fixed 10s",
  "/avb limit min <amount> | max <amount> - bounds for cash and level modes, e.g. /avb limit max 50s",
  "/avb limit relative <percent> | relative off - optional cap on the share of a unit's AH net given up",
  "/avb limit reset - default limit settings (cash 0.20% of carried money, 1s-50s)",
  "  Amounts need a unit: 1g 2s 3c, 50s, 25c (a bare number is rejected, except 0)",
  "/avb set age|bait|max <number> - price age for ordinary goods in scan days, bait floor %, stacks per batch",
  "/avb quality common[,uncommon] - qualities that may sell",
  "/avb category tradegoods[,reagent,misc] - item types that may sell",
  "/avb food on|off - consider plain food and drink; XP and unknown effects are held",
  "/avb mana on|off - consider mana potions, for this character only; potions that restore health "
    .. "too, do anything else or cannot be read are held",
  "/avb gear on|off - consider plain common/uncommon armor and weapons; variants, sets, bound and "
    .. "unknown items are held",
  "/avb gear age <0-7> - how many scan days old a plain armor or weapon price may be, whatever /avb set age "
    .. "says (default 2; 0 is today's only)",
  "/avb gear history on|off - judge gear whose last price is older on Auctionator's price history instead: 3 or "
    .. "more recent scan days of the same item or suffix (default on; not used with gear age 0)",
  "/avb gear suffix on|off - with gear on, random-suffix gear too, priced only by that suffix's own Auctionator "
    .. "key",
  "/avb soulbound on|off | rare on|off | max <n> - soulbound gear Forever Leveling BiS shows as worse than "
    .. "equipped on every spec line (vendor price only)",
  "/avb soulbound disenchant keep|sell - keep green and rare soulbound gear for disenchanting if this character "
    .. "can, or if unknown (default keep; sell asks to confirm)",
  "/avb soulbound effects on|off - also soulbound gear with effects (procs, on-use) that scores lower",
  "/avb soulbound unusable on|off - also soulbound types your class can never use, unscored",
  "/avb soulbound future on|off - also soulbound gear you cannot wear for 5 or more levels, unscored: it may be an "
    .. "upgrade then",
  "/avb soulbound enchants on|off - compare enchanted soulbound gear without its enchant or armor kit, which is "
    .. "lost if sold (off: held; unbound enchanted gear is always held)",
  "/avb soulbound weapons on|off - show lower-scoring one-handers versus a worn two-hander, unchecked for "
    .. "manual review",
  "/avb upgrade [item] - read-only: the gear comparison provider, and how one bag item compares",
  "/avb gearinfo <item> - read-only: a bag item's link fields, upgrade info and Auctionator keys",
  "/avb recipes on|off - consider profession recipes, unlearned too, when cheap to buy back",
  "/avb craft status | auto | professions <names> | none | scan | forget <name> | learned | prune [confirm] | reset"
    .. " | on | off - craft guard",
  "/avb craft alts on|off - for this character only: count other characters' recorded recipes (default) or only "
    .. "its own; materials only they use then sell within the material limit",
  "/avb material - crafting material tiers (active, outgrown, unconfirmed) and the material limit",
  "/avb material on|off - let outgrown materials sell (within the material limit) or hold them all",
  "/avb material limit <percent> | floor <amount> | ceiling <amount> - the outgrown material limit "
    .. "(default 10%, 50c-2s)",
  "/avb material active hold | <amount> - hold active materials (default) or allow a small replacement loss",
  "/avb material list | reset - recorded materials with their tiers; default material settings",
  "/avb polestar on|off - ask Polestar (if installed) whether a quest still needs an item",
  "/avb log - recent sale log",
  "/avb verbose on|off - extra chat output",
}

local function itemLabel(id)
  local name = ns.Api.ItemName(id)
  return name and (name .. " (" .. id .. ")") or tostring(id)
end

local function listIds(set, title)
  local ids = {}
  for id in pairs(set) do ids[#ids + 1] = id end
  table.sort(ids)
  if #ids == 0 then return ns.print(title .. ": empty") end
  ns.print(("%s (%d):"):format(title, #ids))
  for _, id in ipairs(ids) do ns.print("  " .. itemLabel(id)) end
end

local function editList(set, rest, add, title)
  local id = ns.parseItemId(rest)
  if not id then return ns.print("Give an item link (shift-click) or item ID.") end
  if add then
    set[id] = true
    ns.print(("Added %s to the %s."):format(itemLabel(id), title))
  elseif set[id] then
    set[id] = nil
    ns.print(("Removed %s from the %s."):format(itemLabel(id), title))
  else
    ns.print(("%s is not on the %s."):format(itemLabel(id), title))
  end
end

local function parseFlags(rest, keys)
  local chosen, count = {}, 0
  for word in rest:lower():gmatch("[^,%s]+") do
    local value = keys[word]
    if value == nil then return nil, word end
    chosen[value == true and word or value] = true
    count = count + 1
  end
  if count == 0 then return nil, "" end
  return chosen
end

local function unknownWord(word)
  return word ~= "" and (" (unknown: " .. word .. ")") or ""
end

--- Whether gear with an older last price may use price history, as text.
function Commands.HistoryState()
  local off = ns.Rules.NoGearHistory()
  return off and ("price history " .. off) or "by price history, marked [HIST] (/avb gear history)"
end

-- `/avb why`: how price history judged a stack, or why it could not.
local function explainHistory(h)
  local H, money = ns.Pricing.HISTORY, ns.formatMoney
  ns.print(("  price history: Auctionator's saved scan days for key %s (lowest listing per day, not sales)"):format(
    h.key))
  ns.print(("    last seen at %s, %s ago; %s"):format(money(h.last), ns.count(h.age, "scan day"), h.estimate
    and ("weighted %s over %s, recency weight %s"):format(money(h.estimate), ns.count(h.days, "scan day"),
      ns.Pricing.WeightText(h.weight)) or "no estimate"))
  ns.print(h.ok and ("    judged at the higher of the two: %s, net %s after the %d%% cut"):format(money(h.price),
    money(h.net), ns.AH_CUT_PERCENT) or "    not used: " .. h.detail)
  ns.print(("    needs %d or more scan days in the last %d and recency weight %s: a day counts 1 today and half as "
    .. "much every %d days, so a few old prices never pass"):format(H.MIN_DAYS, H.WINDOW,
    ns.Pricing.WeightText(H.MIN_WEIGHT), H.HALF_LIFE))
end

function Commands.Status()
  local db = ns.db
  local qualities, categories = {}, {}
  for q, name in pairs(ns.QUALITY_NAMES) do if db.qualities[q] then qualities[#qualities + 1] = name end end
  for key in pairs(db.categories) do categories[#categories + 1] = key end
  table.sort(qualities)
  table.sort(categories)
  local api, apiProblem = ns.Pricing.GetApi()
  ns.print(("v%s, mode %s, merchant %s"):format(ns.VERSION, db.mode,
    ns.Seller.IsMerchantOpen() and "open" or "closed"))
  local limit, limitProblem = ns.Threshold.Compute()
  ns.print("Per-stack limit: " .. (limit and ns.Threshold.Describe(limit)
    or ("unavailable (" .. tostring(limitProblem) .. "), so nothing can sell")))
  ns.print(("Price age for ordinary goods <= %d scan day(s), bait floor %d%%, at most %s per batch"):format(
    db.maxAgeDays, db.baitFloorPercent, ns.count(db.maxSalesPerVisit, "stack")))
  ns.print("Qualities: " .. table.concat(qualities, ", ") .. "; types: " .. table.concat(categories, ", "))
  ns.print("Plain food and drink: " .. (db.sellFood and "on" or "off")
    .. "; XP, Well Fed and unknown effects are held.")
  ns.print("Mana potions: " .. ns.Mana.State() .. "; other potions are never sold.")
  ns.print("Armor and weapons: " .. (db.sellGear and "on" or "off")
    .. "; only plain items, price age <= " .. ns.count(db.gearAgeDays, "scan day") .. " (/avb gear age)"
    .. (db.gearSuffix and ", random suffixes by their own suffix price from today" or "")
    .. "; older: " .. Commands.HistoryState() .. "; also a recorded material: today's price; other variants, "
    .. "equipment sets and unknowns are held.")
  ns.print("Recipes: " .. (db.sellRecipes and "on" or "off") .. "; profession recipes need today's price and a "
    .. "buy-back loss within the per-stack limit.")
  ns.print("Items remembered as unticked: " .. #ns.Unticked.List() .. " on this character"
    .. (ns.Unticked.Lost() and "; saved data unreadable, so everything starts unticked" or "") .. " (/avb excluded)")
  local _, providerText = ns.Soulbound.Provider()
  ns.print(("Soulbound non-upgrade gear: %s (rare %s, effects %s, unusable %s, future %s, at most %d per batch, "
    .. "disenchant protection %s); provider: %s")
    :format(db.sellSoulbound and "on" or "off", db.soulboundRare and "on" or "off",
      db.soulboundEffects and "on" or "off", db.soulboundUnusable and "on" or "off",
      db.soulboundFuture and "on" or "off", db.soulboundPerVisit,
      db.soulboundKeepDisenchant and "on" or "off",
      type(providerText) == "number" and ("Forever Leveling BiS API version " .. providerText)
        or tostring(providerText)))
  ns.print("Enchants and armor kits on soulbound gear: " .. Commands.EnchantState())
  ns.print("Manual weapon review: " .. (db.soulboundWeaponReview and "on" or "off"))
  ns.print("Auctionator: " .. (api and "price API ready" or apiProblem))
  if ns.Dejunk.IsLoaded() then
    ns.print(("Dejunk: loaded, IsJunk %s; confirmed sales wait for %ss of quiet bags first"):format(
      ns.Dejunk.HasApi() and "available" or "unavailable", ns.Seller.DEJUNK_QUIET_SECONDS))
  else
    ns.print("Dejunk: not loaded")
  end
  local covered, why = ns.Craft.Coverage()
  ns.print(("Craft guard: %s; this character %s"):format(db.craftGuard and "on" or "off",
    covered and "learned recipes recorded" or ("learned recipes not all recorded (" .. why .. ")")))
  ns.print("Recipes counted: " .. ns.Craft.ScopeText() .. ".")
  local counts = ns.Craft.TierCounts()
  ns.print(("Materials: %d active (%s), %d outgrown (%s), %d unconfirmed (held)."):format(counts.active,
    db.materialActiveHold and "held" or ("up to " .. ns.formatMoney(db.materialActiveCopper)), counts.outgrown,
    db.materialSell and "sell within the material limit" or "held", counts.unconfirmed))
  if limit then ns.print("Material limit now: " .. ns.Threshold.DescribeMaterial(limit)) end
  local _, polestarText = ns.Polestar.State()
  ns.print("Quest check: game quest flags always; Polestar: " .. polestarText)
  if ns.Polestar.IsLoaded() then
    ns.print("Polestar sells greys and repairs on its own (no shared busy signal); a confirmed AVB sale waits for "
      .. "quiet bags and pauses while other slots are locked.")
  end
end

--- Explains the decision for every bag stack of the item.
function Commands.Why(rest)
  local id = ns.parseItemId(rest)
  if not id then return ns.print("Give an item link (shift-click) or item ID.") end
  local stacks = {}
  ns.Api.EachSlot(function(bag, slot)
    local item = ns.Api.ReadSlot(bag, slot)
    if item and item.itemID == id then stacks[#stacks + 1] = item end
  end)
  if #stacks == 0 then return ns.print(itemLabel(id) .. " is not in your bags.") end

  local limit, limitProblem = ns.Threshold.Compute()
  ns.print("Per-stack limit now: " .. (limit and ns.Threshold.Describe(limit)
    or ("unavailable (" .. tostring(limitProblem) .. ")")))
  local first, selling, sacrificed, soulbound = nil, 0, 0, 0
  local model = ns.Craft.Model()
  for _, item in ipairs(stacks) do
    local v = ns.Rules.Evaluate(item, { craftModel = model })
    first = first or v
    ns.print(("%s x%d (bag %d slot %d): %s - %s"):format(item.link, item.count, item.bag, item.slot,
      v.action, ns.Rules.Label(v)))
    if v.action == "sell" then
      selling = selling + 1
      sacrificed = sacrificed + (v.delta or 0)
      if v.soulbound then soulbound = soulbound + 1 end
    end
  end
  if #stacks > 1 then
    if soulbound == 0 then
      ns.print(("  %d stacks, each judged on its own: %d would sell, giving up %s of AH net together."):format(
        #stacks, selling, ns.formatMoney(sacrificed)))
    else
      ns.print(("  %d stacks, each judged on its own: %d would sell; %s together."):format(
        #stacks, selling, ns.Seller.LossText(sacrificed, selling, soulbound)))
    end
  end

  if ns.Unticked.Holds(id) then
    ns.print(ns.Unticked.Lost() and "  Unticked: some saved unticked items could not be read, so every stack starts "
      .. "unticked." or ("  Unticked: remembered, so its stacks start unticked at a merchant (/avb include %d forgets "
      .. "it)."):format(id))
  end
  local found, v = stacks[1], first
  if v.unitVendor then ns.print("  vendor " .. ns.formatMoney(v.unitVendor) .. " each") end
  local class = ns.Craft.Classify(found.itemID, model)
  ns.print("  crafting material: " .. (class and (class.tier .. " - " .. class.reason) or "not a recorded material")
    .. (ns.db.allow[found.itemID] and " (on the allow list: tiers skipped)" or ""))
  if class then ns.print("  recipes counted: " .. ns.Craft.ScopeText()) end
  local polestarNeeded, polestarWhy, polestarState = ns.Polestar.IsItemNeeded(found.itemID)
  ns.print("  Polestar: " .. (polestarNeeded == true and "a quest still needs it" or polestarNeeded == false
    and "not known to be needed (not a guarantee)" or (tostring(polestarState) .. " - " .. tostring(polestarWhy))))
  -- Raw item data, whatever the verdict, for diagnosing client differences.
  local info = ns.Api.ItemInfo(found.link)
  if info then
    ns.print(("  item class %s/%s, quality %s, equip location %q, IsEquippableItem %s, bind type %s"):format(
      tostring(info.classID), tostring(info.subclassID), tostring(found.quality), tostring(info.equipLoc),
      tostring(ns.Api.IsEquippable(found.link)), tostring(info.bindType)))
  else
    ns.print("  item data not cached yet")
  end
  local p = v.price
  if p and v.gear then
    local _, rule, noHistory = ns.Rules.GearAgeLimit(v, model)
    ns.print("  gear price age: " .. rule .. "; /avb set age does not widen it")
    if v.history then explainHistory(v.history)
    elseif noHistory then ns.print("  price history: " .. noHistory)
    elseif p.ok then ns.print("  price history: not needed, the last price is recent enough") end
  end
  if p then
    ns.print(("  Auctionator link: price %s, age %s; item ID: price %s, age %s"):format(
      tostring(p.linkPrice), tostring(p.linkAge), tostring(p.idPrice), tostring(p.idAge)))
    if p.ok and not v.history then
      ns.print(("  auction %s each, net %s after the %d%% cut, seen %d scan day(s) ago"):format(
        ns.formatMoney(p.price), ns.formatMoney(p.net), ns.AH_CUT_PERCENT, p.age))
    end
  end
end

function Commands.Log()
  if #ns.Seller.log == 0 then return ns.print("The log is empty.") end
  for _, e in ipairs(ns.Seller.log) do
    if e.link then
      ns.print(("%s %s x%d%s"):format(e.outcome, e.link, e.count, e.reason and (" - " .. e.reason) or ""))
    else
      ns.print(("%s - %s"):format(e.outcome, e.reason or ""))
    end
  end
end

local function craftStatus()
  local db = ns.db
  local count = 0
  for _ in pairs(db.reagents) do count = count + 1 end
  local covered, why = ns.Craft.Coverage()
  ns.print(("Craft guard %s, %d recipe reagent(s) recorded account-wide%s."):format(db.craftGuard and "on" or "off",
    count, ns.Craft.HasProfessionApi() and "" or ", profession APIs unavailable"))
  local record, character = ns.Craft.CharacterRecord(false)
  ns.print(("%s: %s"):format(character or "this character",
    covered and "learned recipes recorded, so items that are not recorded reagents may sell"
    or ("learned recipes not all recorded (" .. why .. "), so in-scope items are held unless allowed")))
  ns.print("  Only recipes learned now are known. Supplies for recipes you plan to learn (leveling a profession) "
    .. "are NOT protected: put them on the keep list.")
  ns.print("  recipes counted: " .. ns.Craft.ScopeText())
  local identity, identityProblem = ns.Craft.Identity()
  if not identity then
    ns.print("  professions: unreadable (" .. identityProblem .. ")")
  elseif identity.list then
    local names = {}
    for _, p in ipairs(identity.list) do
      local craft = p.crafting == true and "crafts" or (p.crafting == false and "no recipes" or "crafting unknown")
      names[#names + 1] = p.name .. " (" .. craft .. ")"
    end
    ns.print("  professions: " .. (#names > 0 and table.concat(names, ", ") or "none"))
  else
    ns.print("  professions: only skill-line changes can be detected on this client")
  end
  if not record then return end
  if record.none then
    ns.print("  declared: crafts nothing")
  else
    local names = {}
    for _, name in pairs(record.declared) do names[#names + 1] = name end
    table.sort(names)
    ns.print("  declared: " .. (#names > 0 and table.concat(names, ", ") or "nothing, so detected automatically"))
  end
  local waiting = #ns.Craft.Learned(ns.Api.CharacterKey())
  if waiting > 0 then
    ns.print(("  learned, not in a scan yet: %d (/avb craft learned)"):format(waiting))
  end
  if record.auto then
    ns.print(("  learned and recorded without a window: %d (/avb craft learned)"):format(#record.auto))
  end
  local keys = {}
  for key in pairs(record.scans) do keys[#keys + 1] = key end
  table.sort(keys)
  for _, key in ipairs(keys) do
    local scan = record.scans[key]
    local state = "incomplete: " .. tostring(scan.reason)
    if scan.complete then state = scan.stale and "out of date" or "complete" end
    ns.print(("  %s: %s, %d recipe(s), %d reagent(s), %d unlearned known"):format(scan.name, state, scan.recipes,
      scan.reagents, ns.Book.Ready(record, key)))
  end
end

-- `/avb craft learned [dismiss <recipeID>]`: the learned recipes no scan has
-- listed yet, and the owner's explicit override for one that never shows up.
local function craftLearned(args)
  local character = ns.Api.CharacterKey()
  local id = args:lower():match("^dismiss%s+(%d+)%s*$")
  if id then
    if not ns.Craft.DismissLearned(id) then return ns.print("No waiting learned recipe " .. id .. ".") end
    ns.print(("Dismissed learned recipe %s. Its reagents are not recorded: hold them with /avb keep, or open "
      .. "its window again."):format(id))
    return
  end
  if args ~= "" then return ns.print("Usage: /avb craft learned [dismiss <recipe ID>]") end
  local record = ns.Craft.CharacterRecord(false)
  for _, entry in ipairs(record and record.auto or {}) do
    ns.print(("Recorded without a window: %s (%d), %s."):format(entry.n or "recipe", entry.r,
      ns.count(#entry.i, "reagent")))
  end
  local list = ns.Craft.Learned(character)
  if #list == 0 then return ns.print("No learned recipe is waiting for a scan.") end
  ns.print(("Not in a scan yet (%d); items stay held:"):format(#list))
  for _, entry in ipairs(list) do
    ns.print(("  recipe %d%s%s"):format(entry.r, entry.b and (" (base " .. entry.b .. ")") or "",
      entry.n and (", lookup names " .. entry.n) or ""))
  end
  ns.print("Open each profession window until its list shows the recipe. Only if a recipe never shows up: "
    .. "/avb craft learned dismiss <recipe ID>.")
end

-- `/avb craft spell <ID>`: what AVB would make of this spell if the game
-- reported it as learned now. Changes nothing but the log.
local function craftSpell(args)
  local id = tonumber(args:match("^%d+$") or args:match("|Hspell:(%d+)"))
  if not id or id < 1 or id > 2147483647 then return ns.print("Usage: /avb craft spell <spell ID>") end
  local verdict, why, lines = ns.Craft.InspectSpell(id)
  local meaning = "may be a recipe; learning it puts scans out of date"
  if verdict == "talent" then
    meaning = "a class talent; ignored when learned"
  elseif verdict == "ordinary" then
    meaning = "an ordinary spell; ignored when learned"
  elseif verdict == "recipe" then
    meaning = "a recipe"
  elseif verdict then
    meaning = "an ability of " .. verdict .. "; learning it puts that scan out of date"
  end
  ns.print(("Spell %d: %s (%s)."):format(id, meaning, why))
  for _, line in ipairs(lines) do ns.print("  " .. line) end
  ns.Book.Log(("spell %d checked: %s (%s)"):format(id, tostring(verdict), why))
  ns.Book.Log("  " .. table.concat(lines, "; "))
end

function Commands.Craft(rest)
  local db = ns.db
  local sub, args = rest:match("^(%S*)%s*(.-)$")
  sub = (sub or ""):lower()
  if sub == "" or sub == "status" then
    craftStatus()
  elseif sub == "on" or sub == "off" then
    db.craftGuard = sub == "on"
    ns.print("Craft guard " .. sub .. ".")
  elseif sub == "alts" then
    local word = args:lower()
    if word == "on" or word == "off" then
      local set, why = ns.Craft.SetAlts(word == "on")
      if not set then return ns.print("Nothing changed: " .. why .. ".") end
    elseif word ~= "" then
      return ns.print("Usage: /avb craft alts on|off")
    end
    ns.print("Recipes counted: " .. ns.Craft.ScopeText() .. ".")
    if word == "off" then
      ns.print("Materials only other characters use can now be listed, within the material limit and with today's "
        .. "price. Saved scans are kept. Use /avb keep for what they need.")
    end
  elseif sub == "none" then
    local character = ns.Craft.Declare(nil)
    if not character then return ns.print("Character name unavailable.") end
    ns.print("Declared that " .. character .. " crafts nothing. A profession that can craft, a change in "
      .. "its professions, or a profession window with reagents holds items again until you declare again.")
  elseif sub == "auto" then
    local character = ns.Craft.Declare({})
    if not character then return ns.print("Character name unavailable.") end
    ns.print("Professions of " .. character .. " are detected automatically. Scans and materials are kept; "
      .. "open each crafting window once if /avb craft asks for it.")
  elseif sub == "professions" then
    local names = {}
    for name in args:gmatch("[^,]+") do
      name = name:gsub("^%s+", ""):gsub("%s+$", "")
      if name ~= "" then names[#names + 1] = name end
    end
    if #names == 0 then return ns.print("Usage: /avb craft professions Tailoring, Cooking (names as shown in "
      .. "each profession window)") end
    local character = ns.Craft.Declare(names)
    if not character then return ns.print("Character name unavailable.") end
    ns.print(("Declared %s for %s. Open each of those windows with no filters and every category expanded."):format(
      table.concat(names, ", "), character))
  elseif sub == "forget" then
    if args == "" then return ns.print("Usage: /avb craft forget <profession>") end
    if ns.Craft.Forget(args) then
      ns.print("Forgot this character's scan of " .. args .. ".")
      local waiting = #ns.Craft.Learned(ns.Api.CharacterKey())
      if waiting > 0 then
        ns.print(("Still held: %s not in a scan yet. Forgetting does not clear them."):format(
          ns.count(waiting, "learned recipe")))
      end
    else
      ns.print("No stored scan named " .. args .. " for this character.")
    end
  elseif sub == "scan" then
    local results = ns.Craft.ScanAll()
    if #results == 0 then return ns.print("No profession window is open.") end
    for _, r in ipairs(results) do
      if r.deferred then
        ns.print("Profession window: its data is still being rebuilt, so nothing was recorded. Scan again "
          .. "once it has finished loading.")
      else
      ns.print(("%s: %s, %d recipe(s), %d reagent(s), %d new%s."):format(r.name,
        r.complete and "complete" or ("incomplete (" .. tostring(r.reason or "unknown") .. ")"), r.recipes,
        r.foundCount, r.added,
        r.foreign and ", another player's, guild or NPC view: not counted for this character" or ""))
      end
    end
  elseif sub == "prune" then
    local apply = args:lower() == "confirm"
    local summary = ns.Craft.Prune(apply)
    local names = {}
    for i = 1, math.min(#summary.dropped, 10) do names[#names + 1] = itemLabel(summary.dropped[i]) end
    ns.print(("%s legacy, foreign and unknown sources: %d material(s) %s no longer protected%s; %d keep a "
      .. "current source."):format(apply and "Dropped" or "Prune would drop", #summary.dropped,
      apply and "are" or "would be", #names > 0 and (" (" .. table.concat(names, ", ") ..
      (#summary.dropped > #names and ", ..." or "") .. ")") or "", summary.kept))
    if #summary.unscanned > 0 then
      ns.print("Profession scans without current complete data (their materials only stay protected while "
        .. "a current source has them): " .. table.concat(summary.unscanned, ", "))
    end
    ns.print("Characters never scanned are not known at all: their needs are not protected.")
    if not apply then ns.print("Run /avb craft prune confirm to apply.") end
  elseif sub == "reset" then
    ns.Craft.Reset()
    ns.print("Cleared recorded reagents, declarations and scans for every character.")
    local waiting = 0
    for _, list in pairs(db.craftLearned) do waiting = waiting + #list end
    if waiting > 0 then
      ns.print(("Kept: %s not in a scan yet (/avb craft learned)."):format(ns.count(waiting, "learned recipe")))
    end
  elseif sub == "learned" then
    craftLearned(args)
  elseif sub == "spell" then
    craftSpell(args)
  elseif sub == "probe" then
    ns.print("Recipe data the game gives now, against the saved scans (nothing is changed):")
    for _, line in ipairs(ns.Book.Probe()) do ns.print("  " .. line) end
  else
    ns.print("Usage: /avb craft status | auto | professions <names> | none | scan | forget <name> | learned | probe | "
      .. "spell <ID> | alts on|off | prune [confirm] | reset | on | off")
  end
end

local SETTINGS = { age = "maxAgeDays", bait = "baitFloorPercent", max = "maxSalesPerVisit" }

local LIMIT_RULE = "A stack sells when (AH net each - vendor each) x stack count <= the limit. AH net is "
  .. "Auctionator's price minus the 5% cut: an estimate, with no deposit or undercut counted."

function Commands.ShowLimit()
  local db = ns.db
  local limit, problem = ns.Threshold.Compute()
  ns.print("Per-stack limit now: " .. (limit and ns.Threshold.Describe(limit)
    or ("unavailable (" .. tostring(problem) .. "), so nothing can sell")) .. ".")
  ns.print(LIMIT_RULE)
  ns.print(("Mode %s. Cash rate %s (0.01%%-10.00%%), level %s per level (1c-10s), fixed %s (0-10g), "
    .. "cash/level bounds %s-%s (0-10g), relative cap %s."):format(db.thresholdMode,
    ns.Threshold.FormatBasisPoints(db.cashBasisPoints), ns.formatMoney(db.levelCopper), ns.formatMoney(db.fixedCopper),
    ns.formatMoney(db.thresholdMin), ns.formatMoney(db.thresholdMax),
    db.relativePercent > 0 and (db.relativePercent .. "%") or "off"))
end

local LIMIT_USAGE = "Usage: /avb limit [cash [percent] | level [amount] | fixed [amount] | min <amount> | "
  .. "max <amount> | relative <percent>|off | reset]. Amounts need g, s or c: 1g 2s 3c, 50s, 25c (0 alone is fine)."

local function setLimit(key, value)
  local limits = ns.LIMITS[key]
  if not value or value < limits[1] or value > limits[2] then return false end
  ns.db[key] = value
  return true
end

function Commands.Limit(rest)
  local db = ns.db
  local sub, arg = rest:match("^(%S*)%s*(.-)$")
  sub = (sub or ""):lower()
  if sub == "" or sub == "show" then return Commands.ShowLimit() end

  if sub == "cash" or sub == "level" or sub == "fixed" then
    if arg ~= "" then
      local key = ({ cash = "cashBasisPoints", level = "levelCopper", fixed = "fixedCopper" })[sub]
      local value = sub == "cash" and ns.parseBasisPoints(arg) or ns.parseMoney(arg)
      if not setLimit(key, value) then
        return ns.print(({
          cash = "Cash rate must be 0.01% to 10%, e.g. /avb limit cash 0.2%",
          level = "Amount per level must be 1c to 10s with a unit (g, s or c), e.g. /avb limit level 25c",
          fixed = "Fixed limit must be 0 to 10g with a unit (g, s or c), e.g. /avb limit fixed 10s",
        })[sub])
      end
    end
    db.thresholdMode = sub
  elseif sub == "min" or sub == "max" then
    local value = ns.parseMoney(arg)
    local key = sub == "min" and "thresholdMin" or "thresholdMax"
    local low = sub == "min" and 0 or db.thresholdMin
    local high = sub == "min" and db.thresholdMax or ns.MAX_LIMIT_COPPER
    if not value or value < low or value > high then
      return ns.print(("The %s must be between %s and %s with a unit (g, s or c), e.g. /avb limit %s %s"):format(
        sub == "min" and
        "minimum" or "maximum", ns.formatMoney(low), ns.formatMoney(high), sub, sub == "min" and "1s" or "50s"))
    end
    db[key] = value
  elseif sub == "relative" then
    local value = (arg:lower() == "off") and 0 or tonumber((arg:gsub("%%$", "")))
    if not value or math.floor(value) ~= value or not setLimit("relativePercent", value) then
      return ns.print("Relative cap must be 1 to 100 (percent) or off, e.g. /avb limit relative 50%")
    end
  elseif sub == "reset" then
    for _, key in ipairs({ "thresholdMode", "cashBasisPoints", "levelCopper", "fixedCopper", "thresholdMin",
      "thresholdMax", "relativePercent" }) do
      db[key] = ns.DEFAULTS[key]
    end
  else
    return ns.print(LIMIT_USAGE)
  end
  Commands.ShowLimit()
end

--- Prints the one-time notice left by a settings upgrade.
local MATERIAL_USAGE = "Usage: /avb material [on | off | limit <percent> | floor <amount> | ceiling <amount> | "
  .. "active hold|<amount> | list | reset]. Amounts need g, s or c."

function Commands.Material(rest)
  local db = ns.db
  local sub, arg = rest:match("^(%S*)%s*(.-)$")
  sub = (sub or ""):lower()
  if sub == "on" or sub == "off" then
    db.materialSell = sub == "on"
  elseif sub == "limit" then
    local value = tonumber((arg:gsub("%%$", "")))
    if not value or math.floor(value) ~= value or value < 1 or value > 100 then
      return ns.print("Material limit must be 1 to 100 (percent of the main limit), e.g. /avb material limit 10%")
    end
    db.materialPercent = value
  elseif sub == "floor" or sub == "ceiling" then
    local value = ns.parseMoney(arg)
    local low = sub == "floor" and 0 or db.materialFloor
    local high = sub == "floor" and db.materialCeiling or ns.LIMITS.materialCeiling[2]
    if not value or value < low or value > high then
      return ns.print(("The material %s must be between %s and %s with a unit (g, s or c)."):format(sub,
        ns.formatMoney(low), ns.formatMoney(high)))
    end
    db[sub == "floor" and "materialFloor" or "materialCeiling"] = value
  elseif sub == "active" then
    if arg:lower() == "hold" then
      db.materialActiveHold = true
    else
      local value = ns.parseMoney(arg)
      if not value or value > ns.LIMITS.materialActiveCopper[2] then
        return ns.print("Usage: /avb material active hold | <amount up to 1g>, e.g. /avb material active 10c")
      end
      db.materialActiveHold, db.materialActiveCopper = false, value
    end
  elseif sub == "reset" then
    for _, key in ipairs({ "materialSell", "materialPercent", "materialFloor", "materialCeiling", "materialActiveHold",
      "materialActiveCopper" }) do
      db[key] = ns.DEFAULTS[key]
    end
  elseif sub == "list" then
    local model = ns.Craft.Model()
    local rows = {}
    for id in pairs(db.reagents) do
      local class = ns.Craft.Classify(id, model)
      rows[#rows + 1] = { tier = class.tier, text = ("  %s: %s - %s"):format(itemLabel(id), class.tier, class.reason) }
    end
    table.sort(rows, function(a, b) return a.tier == b.tier and a.text < b.text or a.tier < b.tier end)
    if #rows == 0 then return ns.print("No crafting materials recorded.") end
    for _, row in ipairs(rows) do ns.print(row.text) end
    return
  elseif sub ~= "" and sub ~= "show" then
    return ns.print(MATERIAL_USAGE)
  end
  local limit, problem = ns.Threshold.Compute()
  local counts = ns.Craft.TierCounts()
  ns.print(("Materials: %d active, %d outgrown, %d unconfirmed."):format(counts.active, counts.outgrown,
    counts.unconfirmed))
  ns.print("Active (a known recipe can still give skill-ups, or feeds one): "
    .. (db.materialActiveHold and "held" or ("sell within " .. ns.formatMoney(db.materialActiveCopper)
    .. " of replacement loss")) .. ". Unconfirmed (no current complete scan): held.")
  ns.print("Outgrown (only gray recipes use it): " .. (db.materialSell and ("sell when replacement loss "
    .. "max(0, AH price - vendor) x stack <= the material limit, with today's price") or "held") .. ".")
  ns.print("Material limit now: " .. (limit and ns.Threshold.DescribeMaterial(limit)
    or ("unavailable (" .. tostring(problem) .. ")")) .. ".")
  ns.print("Gray recipes can still matter (max-skill crafts, consumables, alts, planned projects): use /avb keep.")
end

function Commands.ShowPendingNotice()
  local db = ns.db
  if not db or not db.pendingNotice then return end
  local notice = db.pendingNotice
  db.pendingNotice = nil
  if notice == "new" then
    ns.print("Auction Vendor Bridge: at a merchant, click AVB to list cheap items to vendor, gear included. "
      .. "Untick what you want to keep, then Yes or No. Nothing sells without your Yes.")
    ns.print("Once per character: open each profession window, or type /avb craft none if it has no professions. "
      .. "Until then almost everything is held.")
    return
  end
  local limit = ns.Threshold.Compute()
  ns.print("Auction Vendor Bridge 1.3.0: nothing sells automatically any more. At a merchant, click AVB "
    .. "to see the exact stacks that would sell, then Sell reviewed... and confirm (or /avb sell). A stack "
    .. "qualifies when it gives up at most " .. (limit and ns.Threshold.Describe(limit) or "the per-stack limit")
    .. " of estimated AH net; outgrown crafting materials use the tighter material limit (see /avb material).")
  if notice == "rule-auto" then
    ns.print("Your automatic mode was switched to preview: automatic selling was removed in 1.3.0.")
  end
  -- An upgrade straight from an older scanner leaves scans that no longer count.
  local old = {}
  for character, record in pairs(db.craft) do
    for _, scan in pairs(record.scans) do
      if scan.version ~= ns.CRAFT_SCAN_VERSION then old[#old + 1] = ("%s on %s"):format(scan.name, character) end
    end
  end
  if #old > 0 then
    table.sort(old)
    ns.print("These profession scans were made by an older version and no longer count, so their materials stay "
      .. "held: " .. table.concat(old, ", ") .. ". Reopen each profession window to rescan.")
  end
end

-- Fingerprint saved settings, including recipe graphs and recipe IDs behind
-- material tiers, in sorted key order. The one-time upgrade notice is omitted.
-- So are the recipe book, the log and the values last seen: they decide
-- nothing until a learn event changes the craft records.
local FINGERPRINT_SKIP = { pendingNotice = true, craftBook = true, craftSeen = true, craftLog = true }

local function fingerprint(value, depth)
  if type(value) ~= "table" then return type(value) .. ":" .. tostring(value) end
  if depth > 24 then return "deep" end
  local keys = {}
  for k in pairs(value) do
    if not FINGERPRINT_SKIP[k] then keys[#keys + 1] = k end
  end
  table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
  local parts = {}
  for _, k in ipairs(keys) do parts[#parts + 1] = tostring(k) .. "=" .. fingerprint(value[k], depth + 1) end
  return "{" .. table.concat(parts, ",") .. "}"
end

--- A deterministic summary of everything a sale decision depends on that can
--- change outside the bags: the saved settings and craft data (graphs
--- included), this character's profession identity, and the craft guard's
--- coverage answer. Two equal fingerprints mean no setting or protection changed.
function Commands.Fingerprint()
  if not ns.db then return "" end
  local parts = { fingerprint(ns.db, 0) }
  local ok, identity, problem = pcall(ns.Craft.Identity)
  parts[#parts + 1] = ok and (identity and tostring(identity.fingerprint) or ("none:" .. tostring(problem)))
    or "identity-error"
  local okCoverage, covered, why = pcall(ns.Craft.Coverage)
  parts[#parts + 1] = okCoverage and (tostring(covered) .. ":" .. tostring(why)) or "coverage-error"
  return table.concat(parts, "|")
end

--- After a command changed settings: any shown merchant review and any
--- waiting sale confirmation are out of date, and the settings page redraws.
function Commands.AfterChange()
  if ns.Ui and ns.Ui.OnSettingsChanged then ns.Ui.OnSettingsChanged() end
  if ns.Seller.InvalidateConfirmation then ns.Seller.InvalidateConfirmation("settings changed") end
  if ns.Settings and ns.Settings.Refresh then ns.Settings.Refresh() end
end

--- Runs `fn(...)`; when it changed settings or protection (see Fingerprint),
--- marks a shown merchant review stale, withdraws a waiting confirmation and
--- refreshes the settings page.
function Commands.Watch(fn, ...)
  local before = Commands.Fingerprint()
  fn(...)
  if Commands.Fingerprint() ~= before then Commands.AfterChange() end
end

--- `/avb exclude|include <item>|all` and `/avb excluded`: the tick boxes in
--- chat (Seller.SetSelected). Unticked items are remembered (Unticked.lua); the
--- keep list is untouched. Including an item forgets it at once, all its
--- stacks and versions, also with no merchant open.
local CANNOT_FORGET = "Not forgotten, so it starts unticked again next time: AVB cannot tell which character this "
  .. "is, or some saved unticked items could not be read (/avb excluded)."

function Commands.Exclude(command, rest)
  local Seller = ns.Seller
  if command == "excluded" then
    local list = Seller.Unticked()
    local items = ns.Unticked.List()
    if ns.Unticked.Lost() then
      ns.print("Some saved unticked items could not be read, so every stack starts unticked. " .. (
        ns.Unticked.CanClearLost() and "/avb include all at a merchant starts over."
          or "AVB cannot tell which character this is, so it cannot start over."))
    elseif #list == 0 and #items == 0 then
      return ns.print("Nothing is excluded.")
    end
    if #list > 0 then ns.print(("Excluded at this merchant (%s):"):format(ns.count(#list, "stack"))) end
    for _, u in ipairs(list) do
      ns.print(("  %s x%d%s"):format(u.link, u.count, u.unconfirmed and " (its sale was not confirmed)" or ""))
    end
    if #items > 0 then
      ns.print(("Remembered as unticked on this character (%s):"):format(ns.count(#items, "item")))
    end
    for _, item in ipairs(items) do
      ns.print("  " .. (item.name and ("%s (%d)"):format(item.name, item.id) or itemLabel(item.id)))
    end
    if #items > 0 then ns.print("Tick one in the AVB window, or /avb include <item>, to forget it.") end
    return
  end
  local all = command == "include" and rest:lower():match("^all%s*(.*)$")
  if all == "" or all == "confirm" then
    local n, problem, asks = Seller.TickAll(all == "confirm")
    if not n then return ns.print(problem .. (asks and " To do it: /avb include all confirm" or "")) end
    ns.print(problem or n > 0 and "Every reviewed stack is included again." or "Nothing was excluded.")
    if n > 0 and ns.Ui and ns.Ui.OnSelectionChanged then ns.Ui.OnSelectionChanged() end
    return
  end
  local id = ns.parseItemId(rest)
  if not id then
    return ns.print(("Usage: /avb %s <item link or ID>%s"):format(command, command == "include" and " | all" or ""))
  end
  local include, changed, found = command == "include", 0, 0
  if include and not Seller.IsMerchantOpen() then
    local held, still = Seller.Forget(id)
    if still then return ns.print(CANNOT_FORGET) end
    return ns.print((held and "%s is no longer remembered as unticked." or "%s was not remembered as unticked.")
      :format(itemLabel(id)))
  end
  local review, problem = Seller.BuildReview()
  if not review then return ns.print(problem) end
  if not include then
    local excluded, note = Seller.ExcludeItem(review, id)
    if not excluded then
      return ns.print(note or ("%s has no stack that may sell, so there is nothing to exclude."):format(itemLabel(id)))
    end
    ns.print(("Excluded %d stack(s) of %s%s."):format(excluded, itemLabel(id),
      note and "" or ", and any that turn up; remembered until you include or tick it"))
    if note then ns.print(note) end
    if ns.Ui and ns.Ui.OnSelectionChanged then ns.Ui.OnSelectionChanged() end
    return
  end
  local held = ns.Unticked.Holds(id)
  -- The listed stacks, then those set aside.
  local stacks = {}
  for _, list in ipairs({ review.rows, review.plan.aside }) do
    for _, v in ipairs(list) do stacks[#stacks + 1] = v end
  end
  for _, v in ipairs(stacks) do
    if v.item.itemID == id then
      found = found + 1
      if not v.selected then
        local ok, why = Seller.SetSelected(review, v, true)
        if not ok then return ns.print(why) end
        changed = changed + 1
      end
    end
  end
  local still = select(2, Seller.Forget(id))
  held = held and not still
  if found == 0 and not held then
    return ns.print(("%s is not in this batch's review, so there is nothing to include."):format(itemLabel(id)))
  end
  ns.print(("Included %d stack(s) of %s%s."):format(changed, itemLabel(id), still and " for this visit only"
    or held and "; no longer remembered as unticked" or ""))
  if still then ns.print(CANNOT_FORGET) end
  if (changed > 0 or held) and ns.Ui and ns.Ui.OnSelectionChanged then ns.Ui.OnSelectionChanged() end
end

Commands.DISENCHANT_SELL_WARNING = "Green and rare soulbound gear would no longer be kept for disenchanting, "
  .. "even if this character can disenchant (or AVB can't tell): its shards are given up for the vendor price."

Commands.EFFECTS_TEXT = "Soulbound gear with effects on (needs soulbound gear on): gear Forever Leveling BiS "
  .. "scores lower on every spec line may be offered despite procs or on-use effects. The score may miss them, so "
  .. "the review lists each one. Item sets, wish lists and other checks still hold."
Commands.UNUSABLE_TEXT = "Soulbound gear your class can never use on (needs soulbound gear on): armor and weapon "
  .. "types this class can never equip (not just untrained) may be offered unscored, for the vendor price. Wish "
  .. "lists, disenchant protection, keep and other checks still hold."
Commands.FUTURE_TEXT = "Gear for later levels on (needs soulbound gear on): soulbound gear you cannot wear for 5 or "
  .. "more levels may be offered for the vendor price. It is NOT scored and may be an upgrade once you can wear it. "
  .. "Rare gear needs /avb soulbound rare on. The review marks RARE and Forever Leveling BiS's blue and gold "
  .. "upgrade arrows. Its green arrow, effects, enchants, item sets, wish lists and anything unclear still hold."
Commands.WEAPONS_TEXT = "Manual weapon review on (needs soulbound gear on): while you wear a two-hander, plain "
  .. "common and uncommon one-handers that score lower are listed unticked. That does not prove a downgrade: you may "
  .. "want one with a shield or off hand. Only a tick on its own row, then Yes, sells one."
Commands.ENCHANTS_TEXT = "Ignoring enchants on (needs soulbound gear on): soulbound gear with an enchant or armor "
  .. "kit is compared without it, and may be offered when it is no upgrade. The enchant is lost with the item; the "
  .. "review names it. Unbound enchanted, gemmed and enchanted random-suffix gear stays held."
Commands.RECIPES_TEXT = "Recipes on: recipes (learned or not) may be offered when the AH net given up and the "
  .. "rebuy loss (AH price minus vendor, x count) are both within the per-stack limit, at today's scan-day price. "
  .. "That price is not proof one is listed now, and AVB can't tell if another character wants it: keep or untick "
  .. "any you want. Books, bound recipes and unknown types stay held."

--- What happens to enchanted soulbound gear, for /avb status and /avb upgrade.
function Commands.EnchantState()
  return ns.db.soulboundIgnoreEnchants and "ignored when comparing (lost if sold)" or "held"
end

--- `/avb soulbound on|off | rare on|off | max <n> | disenchant keep|sell [confirm]`
--- `| effects on|off | unusable on|off | future on|off | enchants on|off`.
function Commands.Soulbound(rest)
  local db = ns.db
  local words = {}
  for word in rest:lower():gmatch("%S+") do words[#words + 1] = word end
  local usage = "Usage: /avb soulbound on|off | rare on|off | effects on|off | unusable on|off | future on|off | "
    .. "enchants on|off | weapons on|off | max <1-12> | disenchant keep|sell"
  if words[1] == "on" or words[1] == "off" then
    db.sellSoulbound = words[1] == "on"
    if db.sellSoulbound then
      ns.Soulbound.Listen()
      ns.print("Soulbound non-upgrade gear on: bound armor, weapons, rings and necks that Forever Leveling BiS "
        .. "(API 6+) shows as worse than equipped on every spec line may be offered, for the vendor price only. "
        .. "Held: green and rare gear if this character can disenchant (or AVB can't tell), effects (unless "
        .. "/avb soulbound effects on), sets, empty slots and unknowns. Alt, transmog and off-spec value are not "
        .. "judged: review each row, and keep or untick anything you want." .. (db.soulboundRare and ""
        or " Rare stays off: /avb soulbound rare on."))
    else
      ns.print("Soulbound non-upgrade gear off: bound gear is never offered.")
    end
  elseif words[1] == "rare" and (words[2] == "on" or words[2] == "off") then
    db.soulboundRare = words[2] == "on"
    ns.print(db.soulboundRare and "Rare soulbound gear may be offered too (only while soulbound gear is on). "
      .. "Epic and better never sell." or "Rare soulbound gear off.")
  elseif words[1] == "effects" and (words[2] == "on" or words[2] == "off") and not words[3] then
    db.soulboundEffects = words[2] == "on"
    ns.print(db.soulboundEffects and Commands.EFFECTS_TEXT or "Soulbound gear with effects off: it stays held.")
  elseif words[1] == "unusable" and (words[2] == "on" or words[2] == "off") and not words[3] then
    db.soulboundUnusable = words[2] == "on"
    ns.print(db.soulboundUnusable and Commands.UNUSABLE_TEXT or "Soulbound gear your class cannot use off: it is "
      .. "compared like other soulbound gear (and held when it cannot be).")
  elseif words[1] == "future" and (words[2] == "on" or words[2] == "off") and not words[3] then
    db.soulboundFuture = words[2] == "on"
    ns.print(db.soulboundFuture and Commands.FUTURE_TEXT or "Gear for later levels off: soulbound gear you cannot "
      .. "wear yet stays held.")
  elseif words[1] == "weapons" and (words[2] == "on" or words[2] == "off") and not words[3] then
    db.soulboundWeaponReview = words[2] == "on"
    ns.print(db.soulboundWeaponReview and Commands.WEAPONS_TEXT or "Manual weapon review off: one-handers stay held "
      .. "while you wear a two-hander.")
  elseif words[1] == "enchants" and (words[2] == "on" or words[2] == "off") and not words[3] then
    db.soulboundIgnoreEnchants = words[2] == "on"
    ns.print(db.soulboundIgnoreEnchants and Commands.ENCHANTS_TEXT
      or "Ignoring enchants off: enchanted soulbound gear stays held.")
  elseif words[1] == "disenchant" and words[2] == "keep" and not words[3] then
    db.soulboundKeepDisenchant = true
    ns.print("Disenchant protection on: green and rare soulbound gear is held when this character can "
      .. "disenchant, or when that cannot be told.")
  elseif words[1] == "disenchant" and words[2] == "sell" and not words[3] then
    ns.print(Commands.DISENCHANT_SELL_WARNING .. " To turn protection off: /avb soulbound disenchant sell confirm")
  elseif words[1] == "disenchant" and words[2] == "sell" and words[3] == "confirm" and not words[4] then
    db.soulboundKeepDisenchant = false
    ns.print("Disenchant protection off: green and rare soulbound gear may be offered even for an enchanter. "
      .. "/avb soulbound disenchant keep turns it back on.")
  elseif words[1] == "max" and words[2] and words[2]:match("^%d+$") and not words[3] then
    local limits = ns.LIMITS.soulboundPerVisit
    db.soulboundPerVisit = ns.clamp(tonumber(words[2]), limits[1], limits[2])
    ns.print(("At most %d soulbound item(s) per confirmed batch (allowed %d-%d)."):format(db.soulboundPerVisit,
      limits[1], limits[2]))
  else
    ns.print(usage)
  end
end

-- The first bag slot holding the item (the exact link first, else its ID).
local function findInBags(id, link)
  local exact, any
  ns.Api.EachSlot(function(bag, slot)
    local item = ns.Api.ReadSlot(bag, slot)
    if item and item.itemID == id then
      if link and item.link == link and not exact then exact = item end
      if not any then any = item end
    end
  end)
  return exact or any
end

-- One provider call for /avb upgrade: its number, or nil and what it said.
local function providerNumber(api, name, ...)
  if type(api[name]) ~= "function" then return nil, "missing" end
  local ok, value, loading = pcall(api[name], ...)
  if not ok then return nil, "error" end
  if loading == true then return nil, "loading" end
  if type(value) ~= "number" then return nil, "no answer" end
  return value
end

-- Prints one provider answer for a link with and without its enchant.
local function printBoth(label, ask, link, bare)
  local with, withWhy = ask(link)
  local without, withoutWhy = ask(bare)
  local shape, verdict = "%.4g", "cannot compare"
  if with and without then
    verdict = with == without and "same" or "DIFFERENT"
    if with ~= without and shape:format(with) == shape:format(without) then shape = "%.17g" end
  end
  ns.print(("  %s: with it %s, without it %s (%s)"):format(label, with and shape:format(with) or withWhy,
    without and shape:format(without) or withoutWhy, verdict))
end

-- An enchanted item's lines in /avb upgrade: the tooltip line that names the
-- enchant, and the provider's answers for the exact link and for the link
-- without the enchant, scored for each slot AVB compares (both hands for a
-- dual wielder's one-hander). Read-only, whatever the settings. Returns true
-- when the link's enchant field is not empty.
local function enchantReport(item, info, api)
  local bare, id = ns.Gear.WithoutEnchant(item.link)
  if not bare then
    ns.print("  Enchant: unreadable (" .. tostring(id) .. ").")
    return true
  end
  if not id then return false end
  local enchant, problem = ns.Soulbound.Enchant(item, info, { enchant = id, plainLink = bare })
  ns.print(("  Enchant %s: %s"):format(id, enchant and ("tooltip line %q"):format(enchant.text)
    or ("not identified (" .. tostring(problem) .. ")")))
  if not api then return true end
  ns.print("  Forever Leveling BiS, main spec line:")
  printBoth("Gain (its best slot)", function(link)
    return providerNumber(api, "GetGain", link, 1, { carried = true })
  end, item.link, bare)
  local okSpec, _, setup = pcall(api.GetSpec)
  local slots, why = ns.Soulbound.CompareSlots(info, okSpec and setup or nil)
  if not slots then
    ns.print("  Score: not asked (" .. tostring(why) .. ").")
    return true
  end
  for _, s in ipairs(slots) do
    printBoth("Score, " .. s.name, function(link)
      return providerNumber(api, "ScoreItem", link, s.offHand, 1)
    end, item.link, bare)
  end
  return true
end

--- `/avb mana on|off`: mana potions for this character only; without a word,
--- the current state.
function Commands.Mana(rest)
  local value = rest:lower()
  if value ~= "on" and value ~= "off" then
    if value == "" then ns.print("Mana potions: " .. ns.Mana.State() .. ".") end
    return ns.print("Usage: /avb mana on|off (this character only)")
  end
  local ok, problem = ns.Mana.Set(value == "on")
  if not ok then return ns.print("Mana potions not changed: " .. problem .. ".") end
  if value == "off" then
    return ns.print("Mana potions off for this character: potions are never offered.")
  end
  ns.print("Mana potions on for this character only: potions that restore mana and nothing else may be offered for "
    .. "review, within the per-stack limit. All other potions stay held; use /avb keep for any you want to save."
    .. (ns.Mana.ClassUsesMana() and " Note: this character's class uses mana." or ""))
end

--- `/avb upgrade [item]`: read-only. The provider's state, and for an item in
--- the bags every step of the soulbound comparison and AVB's decision.
--- Nothing is sold or saved.
function Commands.Upgrade(rest)
  local Soulbound = ns.Soulbound
  local db = ns.db
  ns.print(("Soulbound non-upgrade gear: %s (rare %s, effects %s, never-usable %s, later levels %s, at most %d per "
    .. "batch). This check changes nothing."):format(db.sellSoulbound and "on" or "off",
    db.soulboundRare and "on" or "off", db.soulboundEffects and "on" or "off", db.soulboundUnusable and "on" or "off",
    db.soulboundFuture and "on" or "off", db.soulboundPerVisit))
  ns.print("Enchants and armor kits: " .. Commands.EnchantState() .. ".")
  ns.print("Manual weapon review: " .. (db.soulboundWeaponReview and "on" or "off") .. ".")
  local enchanter, enchanterWhy = Soulbound.Disenchanter()
  ns.print(("Disenchant protection: %s; this character %s."):format(
    db.soulboundKeepDisenchant and "on (green and rare held unless it cannot disenchant)" or "off",
    enchanter == nil and ("- cannot tell (" .. tostring(enchanterWhy) .. ")") or enchanterWhy))
  local api, version = Soulbound.Provider()
  if not api then
    ns.print("Provider: " .. tostring(version) .. ". Without it nothing soulbound can be judged or sold.")
  else
    ns.print(("Provider: Forever Leveling BiS API version %s."):format(tostring(version)))
    local listening = Soulbound.Listening(api)
    ns.print("  Change signals: " .. (listening and "registered" or ("not registered: "
      .. table.concat(Soulbound.SignalProblems(api), ", ")
      .. (db.sellSoulbound and " (tried again at each merchant and check)"
        or " (registered once soulbound gear is on)"))))
    local ok, spec, setup, classFile = pcall(api.GetSpec)
    if ok and type(spec) == "string" then
      ns.print(("  Main spec %s, weapon setup %s, class %s."):format(spec, tostring(setup), tostring(classFile)))
    else
      ns.print("  GetSpec gave no answer.")
    end
    local okLines, lines = pcall(api.GetSpecLines)
    if okLines and type(lines) == "table" then
      for i, line in ipairs(lines) do
        if type(line) == "table" then
          ns.print(("  Spec line %d: %s, %s, compared with %s."):format(i, tostring(line.spec), tostring(line.setup),
            tostring(line.compare)))
        end
      end
    else
      ns.print("  GetSpecLines gave no answer.")
    end
  end
  if rest == "" then return ns.print("Check one bag item: /avb upgrade <item link or ID>") end
  local id = ns.parseItemId(rest)
  if not id then return ns.print("Give an item link (shift-click) or item ID.") end
  local item = findInBags(id, rest:match("|c.-|r"))
  if not item then return ns.print(itemLabel(id) .. " is not in your bags.") end
  ns.print(("%s x%d in bag %d slot %d:"):format(item.link, item.count, item.bag, item.slot))
  local info = ns.Api.ItemInfo(item.link)
  if not info then return ns.print("  Item data is not cached yet.") end
  if not ns.Gear.IsGearClass(info.classID) then return ns.print("  Not armor or a weapon.") end
  local bound = ns.Api.IsBound(item)
  ns.print("  Bound: " .. (bound == nil and "unknown" or tostring(bound)) .. (bound == false
    and " (unbound gear is priced on the /avb gear track instead)" or ""))
  local action, code, detail, extra = ns.Gear.Check(item, info, ns.Rules.GearOptions(bound))
  if action then
    ns.print(("  Gear check: %s - %s"):format(action, ns.Rules.Label({ code = code, detail = detail })))
  else
    ns.print("  Gear check: passed (not in an equipment set, not warbound)" .. ns.Rules.GearNotes(extra) .. ".")
  end
  local enchanted = enchantReport(item, info, api)
  -- Judged as the rules would. An enchanted item the gear check holds never
  -- gets that far, and judging it with its enchant would name another reason.
  local judged = not (enchanted and action) and Soulbound.Judge(item, info, extra) or {}
  for _, line in ipairs(judged.trace or {}) do ns.print("  " .. line) end
  if enchanted and action then
    ns.print("  Comparison: not made - the gear check above already holds it.")
  elseif judged.ok and judged.unusable then
    ns.print("  Comparison: not scored - this class can never use its type. " .. judged.summary)
  elseif judged.ok and judged.future then
    ns.print("  Comparison: NOT scored - gear for a later level. " .. judged.summary)
  elseif judged.ok and judged.manualWeapon then
    ns.print("  Comparison: " .. judged.summary)
  elseif judged.ok then
    ns.print("  Comparison: strictly worse on every spec line. " .. judged.summary)
  else
    ns.print("  Comparison: held - " .. ns.Rules.Label({ code = judged.code, detail = judged.detail }))
  end
  if not db.soulboundUnusable and Soulbound.NeverUsable(info) == true then
    ns.print("  This class can never use its type: with /avb soulbound unusable on it would be offered for its "
      .. "vendor price without a score (other checks still apply).")
  end
  if bound == true and not db.soulboundFuture and Soulbound.AssessFuture(item, info, extra).ok then
    ns.print("  You cannot wear it for 5 or more levels: with /avb soulbound future on it would be offered for its "
      .. "vendor price, UNSCORED (other checks still apply).")
  end
  local v = ns.Rules.Evaluate(item)
  ns.print(("  AVB decision: %s - %s"):format(v.action, ns.Rules.Label(v)))
end

local LINK_FIELD_NAMES = { "itemID", "enchant", "gem1", "gem2", "gem3", "gem4", "suffix", "uniqueID",
  "linkLevel", "spec", "upgradeType", "context", "bonusIDs" }

local function guarded(fn, ...)
  if type(fn) ~= "function" then return "unavailable" end
  local ok, a = pcall(fn, ...)
  if not ok then return "error" end
  return a
end

--- `/avb gearinfo <item>`: read-only. What AVB reads from one bag item's link
--- and Auctionator, to explain variant and price holds. Nothing is saved.
function Commands.GearInfo(rest)
  local id = ns.parseItemId(rest)
  if not id then return ns.print("Usage: /avb gearinfo <item link or ID> (read-only)") end
  local item = findInBags(id, rest:match("|c.-|r"))
  if not item then return ns.print(itemLabel(id) .. " is not in your bags.") end
  ns.print(("%s x%d in bag %d slot %d (read-only):"):format(item.link, item.count, item.bag, item.slot))
  local fields, problem = ns.Gear.LinkFields(item.link)
  if fields then
    local parts = {}
    for i, field in ipairs(fields) do
      if field ~= "" then parts[#parts + 1] = ("%s=%s"):format(LINK_FIELD_NAMES[i] or ("f" .. i), field) end
    end
    ns.print("  Link fields: " .. table.concat(parts, " "))
  else
    ns.print("  Link fields: " .. tostring(problem))
  end
  local plain, why, _, modifier = ns.Gear.IsPlainLink(item.link, item.itemID)
  ns.print("  Plain link: " .. (plain and ("yes" .. (modifier and (", with modifier 28 = " .. modifier) or ""))
    or ("no (" .. tostring(why) .. ")")) .. "; suffix: " .. tostring(ns.Gear.SuffixName(item) or "none"))
  local C = type(C_Item) == "table" and C_Item or {}
  ns.print(("  Name: link %s, base %s; item level: link %s, base %s"):format(
    tostring(guarded(C.GetItemNameByID, item.link)), tostring(guarded(C.GetItemNameByID, item.itemID)),
    tostring(guarded(C.GetDetailedItemLevelInfo, item.link)),
    tostring(guarded(C.GetDetailedItemLevelInfo, item.itemID))))
  local upgrade = guarded(C.GetItemUpgradeInfo, item.link)
  local same = ns.Gear.SameStats(item.link, item.itemID)
  ns.print(("  Upgrade info: %s; stats equal the base item's: %s"):format(
    upgrade == nil and "none" or (type(upgrade) == "table" and ns.Gear.UpgradeText(upgrade) or tostring(upgrade)),
    same == nil and "cannot tell" or tostring(same)))
  local bound, warbound = ns.Api.IsBound(item), ns.Gear.IsWarbound(item)
  ns.print(("  Bound: %s; warbound until equipped: %s"):format(bound == nil and "unknown" or tostring(bound),
    warbound == nil and "unknown" or tostring(warbound)))
  local price = ns.Pricing.Lookup(item.itemID, item.link, ns.db.maxAgeDays)
  ns.print(("  Auctionator link: %s, age %s; item ID: %s, age %s"):format(tostring(price.linkPrice),
    tostring(price.linkAge), tostring(price.idPrice), tostring(price.idAge)))
  if not ns.Gear.SuffixName(item) then
    ns.print("  Suffix key: not a random-suffix item (priced by item ID like any plain item).")
  else
    local suffix = ns.Pricing.SuffixLookup(item.itemID, item.link, math.huge)
    ns.print(("  Suffix key: %s; %s"):format(tostring(suffix.key or "none"), suffix.ok
      and ("price %s, age %d"):format(ns.formatMoney(suffix.price), suffix.age)
      or ns.Rules.Label({ code = suffix.code, detail = suffix.detail })))
  end
  local v = ns.Rules.Evaluate(item)
  ns.print(("  AVB decision: %s - %s"):format(v.action, ns.Rules.Label(v)))
end

--- `/avb gear age <0-7>`: the price age limit of plain unbound gear. A value it
--- cannot use is refused, never clamped to a wider one. 0 turns price history
--- off as well (Rules.NoGearHistory).
function Commands.GearAge(value)
  local limits = ns.LIMITS.gearAgeDays
  local days = value and value:match("^%d+$") and tonumber(value)
  if not days or days < limits[1] or days > limits[2] then
    return ns.print(("Usage: /avb gear age <%d-%d> in scan days (0: today's scan day only). Now %d."):format(
      limits[1], limits[2], ns.db.gearAgeDays))
  end
  ns.db.gearAgeDays = days
  ns.print(("Plain armor and weapons: %s. Random-suffix gear, recipes and recorded materials still need "
    .. "today's. Gear last seen earlier: %s."):format(days == 0 and "only prices from today's scan day"
      or ("prices up to %s old, marked in the review"):format(ns.count(days, "scan day")), Commands.HistoryState()))
end

--- `/avb gear history on|off`.
function Commands.GearHistory(value)
  if value ~= "on" and value ~= "off" then return ns.print("Usage: /avb gear history on|off") end
  ns.db.gearHistory = value == "on"
  if not ns.db.gearHistory then
    return ns.print("Gear price history off: gear last seen before its price age limit is held.")
  end
  ns.print("Gear price history on: gear last seen before its price age limit may be judged on Auctionator's earlier "
    .. "scan days for the same item or suffix, marked [HIST]. It needs 3 or more recent scan days."
    .. (ns.db.gearAgeDays == 0 and " Not used now: the gear price age is 0 (/avb gear age)." or ""))
end

local handle

function Commands.Handle(input)
  Commands.Watch(handle, input)
end

handle = function(input)
  input = type(input) == "string" and input or ""
  local command, rest = input:match("^%s*(%S*)%s*(.-)%s*$")
  command = (command or ""):lower()
  rest = rest or ""
  local db = ns.db

  if command == "" or command == "help" then
    ns.print("Auction Vendor Bridge commands:")
    for _, line in ipairs(HELP) do ns.print("  " .. line) end
  elseif command == "status" or command == "diag" then
    Commands.Status()
  elseif command == "config" or command == "settings" or command == "options" then
    ns.Settings.Open()
  elseif command == "preview" then
    ns.Seller.PrintPlan(ns.Seller.Plan(), true)
  elseif command == "window" or command == "ui" then
    if not ns.Seller.IsMerchantOpen() then return ns.print("Open a merchant first.") end
    ns.Ui.Toggle()
  elseif command == "next" then
    if not ns.Seller.IsMerchantOpen() then return ns.print("Open a merchant first.") end
    if ns.Seller.IsBusy() then return ns.print("Already selling. Use /avb next when it ends.") end
    ns.Ui.ShowFresh()
  elseif command == "sell" then
    ns.Seller.RequestManualSale()
  elseif command == "confirm" then
    ns.Seller.ConfirmManualSale("chat")
  elseif command == "stop" then
    if ns.Seller.IsBusy() then ns.Seller.Stop("stopped by you") else ns.print("Not selling.") end
  elseif command == "mode" then
    local mode = rest:lower()
    if mode == "auto" then
      return ns.print("Automatic selling was removed in 1.3.0: every sale is reviewed (AVB on the merchant "
        .. "window, or /avb sell) and confirmed with Yes.")
    end
    if not ns.MODES[mode] then return ns.print("Usage: /avb mode preview|off") end
    db.mode = mode
    ns.print("Mode " .. mode .. ". Sales always need your review and confirmation.")
  elseif command == "keep" or command == "unkeep" then
    editList(db.keep, rest, command == "keep", "keep list")
  elseif command == "keeplist" then
    listIds(db.keep, "Keep list")
  elseif command == "allow" or command == "unallow" then
    editList(db.allow, rest, command == "allow", "craft allow list")
  elseif command == "allowlist" then
    listIds(db.allow, "Craft allow list")
  elseif command == "why" then
    Commands.Why(rest)
  elseif command == "set" then
    local key, value = rest:lower():match("^(%S+)%s+(%-?%d+)$")
    if rest:lower():match("^margin") then
      return ns.print("The per-item margin was replaced by the per-stack limit: see /avb limit.")
    end
    local field = key and SETTINGS[key]
    if not field then return ns.print("Usage: /avb set age|bait|max <whole number>") end
    local limits = ns.LIMITS[field]
    db[field] = ns.clamp(tonumber(value), limits[1], limits[2])
    ns.print(("%s set to %d (allowed %d-%d)."):format(key, db[field], limits[1], limits[2]))
  elseif command == "quality" then
    local chosen, bad = parseFlags(rest, ns.QUALITY_KEYS)
    if not chosen then return ns.print("Usage: /avb quality common[,uncommon]" .. unknownWord(bad)) end
    db.qualities = chosen
    ns.print("Qualities updated.")
  elseif command == "category" then
    local chosen, bad = parseFlags(rest, ns.CATEGORY_KEYS)
    if not chosen then return ns.print("Usage: /avb category tradegoods[,reagent,misc]" .. unknownWord(bad)) end
    db.categories = chosen
    ns.print("Item types updated.")
  elseif command == "food" then
    local value = rest:lower()
    if value ~= "on" and value ~= "off" then return ns.print("Usage: /avb food on|off") end
    db.sellFood = value == "on"
    ns.print("Plain food and drink " .. value .. ". XP, Well Fed and unknown effects stay held; use /avb keep "
      .. "for any food you want to save.")
  elseif command == "mana" then
    Commands.Mana(rest)
  elseif command == "gear" and rest:lower():match("^age") then
    Commands.GearAge(rest:lower():match("^age%s+(%S+)$"))
  elseif command == "gear" and rest:lower():match("^history") then
    Commands.GearHistory(rest:lower():match("^history%s+(%S+)$"))
  elseif command == "gear" and not rest:lower():match("^suffix") then
    local value = rest:lower()
    if value ~= "on" and value ~= "off" then
      return ns.print("Usage: /avb gear on|off | age <0-7> | history on|off | suffix on|off")
    end
    db.sellGear = value == "on"
    if db.sellGear then
      ns.print("Armor and weapons on: plain common" .. (db.qualities[2] and "/uncommon" or "")
        .. " gear priced " .. (db.gearAgeDays == 0 and "today" or ("within %s"):format(
          ns.count(db.gearAgeDays, "scan day"))) .. " (/avb gear age) may be offered for review" .. (db.gearSuffix
          and " (random suffixes only by that suffix's own price from today; /avb gear suffix off holds them)"
          or " (random suffixes are held: /avb gear suffix on)")
        .. "; older: " .. Commands.HistoryState() .. ". Held: enchanted, gemmed and other variants, sets, bound and "
        .. "unknown items. AVB does not judge upgrades, disenchanting, alt, transmog or set value: keep or untick "
        .. "gear you want."
        .. (db.qualities[2] and "" or " Uncommon gear also needs /avb quality common,uncommon."))
    else
      ns.print("Armor and weapons off: gear is never offered.")
    end
  elseif command == "gear" then
    local value = rest:lower():match("^suffix (%S+)$")
    if value ~= "on" and value ~= "off" then return ns.print("Usage: /avb gear suffix on|off") end
    db.gearSuffix = value == "on"
    ns.print(db.gearSuffix and "Random-suffix gear on (with armor and weapons on): priced only by Auctionator's own "
      .. "key for that suffix, from today's scan day; older: " .. Commands.HistoryState()
      .. "; an unclear or missing suffix price holds."
      or "Random-suffix gear off: it stays held as a variant.")
  elseif command == "recipes" or command == "recipe" then
    local value = rest:lower()
    if value ~= "on" and value ~= "off" then return ns.print("Usage: /avb recipes on|off") end
    db.sellRecipes = value == "on"
    ns.print(db.sellRecipes and Commands.RECIPES_TEXT or "Recipes off: recipes are protected.")
  elseif command == "gearinfo" then
    Commands.GearInfo(rest)
  elseif command == "soulbound" then
    Commands.Soulbound(rest)
  elseif command == "upgrade" then
    Commands.Upgrade(rest)
  elseif command == "exclude" or command == "include" or command == "excluded" then
    Commands.Exclude(command, rest)
  elseif command == "dejunk" then
    ns.print("The Dejunk policy was removed with automatic selling in 1.3.0. With Dejunk loaded, a confirmed "
      .. "sale still waits for " .. ns.Seller.DEJUNK_QUIET_SECONDS .. "s of quiet bags first; that lowers, but "
      .. "cannot rule out, overlap with Dejunk's own selling.")
  elseif command == "craft" then
    Commands.Craft(rest)
  elseif command == "material" or command == "reagent" then
    Commands.Material(rest)
  elseif command == "polestar" then
    local value = rest:lower()
    if value ~= "on" and value ~= "off" then return ns.print("Usage: /avb polestar on|off") end
    db.polestar = value == "on"
    local _, text = ns.Polestar.State()
    ns.print("Polestar quest check: " .. text)
  elseif command == "limit" or command == "threshold" then
    Commands.Limit(rest)
  elseif command == "log" then
    Commands.Log()
  elseif command == "verbose" then
    db.verbose = rest:lower() == "on"
    ns.print("Verbose " .. (db.verbose and "on" or "off") .. ".")
  else
    ns.print("Unknown command. /avb help lists them.")
  end
end

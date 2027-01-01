-- Sale rules: decides, for one bag slot, whether the item may be vendored.
--
-- A verdict has an `action`:
--   "sell" - every safeguard passed and the auction net is close to, or
--            below, the vendor price;
--   "hold" - the item is in scope but something blocks the sale (shown in
--            previews with the reason);
--   "skip" - the item is out of scope (shown only by `/avb why`).
-- Checks run in a fixed order and the first match decides.

local _, ns = ...

local Rules = {}
ns.Rules = Rules

local Api = ns.Api
local CLASS = Api.CLASS

-- Item classes that are never sold, whatever the settings. Weapons and armor
-- are the exception: with the opt-in gear setting on, Gear.lua decides.
local PROTECTED_CLASSES = {
  [CLASS.Container] = "bag",
  [CLASS.Weapon] = "weapon",
  [CLASS.Armor] = "armor",
  [CLASS.Gem] = "gem",
  [CLASS.Projectile] = "ammunition",
  [CLASS.ItemEnhancement] = "item enhancement",
  [CLASS.Recipe] = "recipe",
  [CLASS.Quiver] = "quiver",
  [CLASS.Questitem] = "quest item",
  [CLASS.Key] = "key",
}

-- Sale categories the owner can enable, by item class.
local CATEGORY_BY_CLASS = {
  [CLASS.Tradegoods] = "tradegoods",
  [CLASS.Reagent] = "reagent",
  [CLASS.Miscellaneous] = "misc",
}

-- Recipe subclasses that the opt-in recipe option may sell: the profession
-- recipes (Enum.ItemRecipeSubclass Leatherworking 1 ... Inscription 11).
-- Books (0) and anything unknown stay protected.
Rules.RECIPE_SUBCLASSES = {
  [1] = "Leatherworking", [2] = "Tailoring", [3] = "Engineering", [4] = "Blacksmithing", [5] = "Cooking",
  [6] = "Alchemy", [7] = "First Aid", [8] = "Enchanting", [9] = "Fishing", [10] = "Jewelcrafting",
  [11] = "Inscription",
}

-- Profession and class tools that some clients file as trade goods or
-- miscellaneous items. Fishing poles are also caught by weapon subclass.
Rules.TOOL_IDS = {
  [2901] = "Mining Pick",
  [7005] = "Skinning Knife",
  [5956] = "Blacksmith Hammer",
  [6219] = "Arclight Spanner",
  [10498] = "Gyromatic Micro-Adjustor",
  [6218] = "Runed Copper Rod",
  [6339] = "Runed Silver Rod",
  [11130] = "Runed Golden Rod",
  [11145] = "Runed Truesilver Rod",
  [16207] = "Runed Arcanite Rod",
  [4471] = "Flint and Tinder",
  [9149] = "Philosopher's Stone",
  [5060] = "Thieves' Tools",
  [6256] = "Fishing Pole",
  [6365] = "Strong Fishing Pole",
  [6366] = "Darkwood Fishing Pole",
  [6367] = "Big Iron Fishing Pole",
  [12225] = "Blump Family Fishing Pole",
  [19022] = "Nat Pagle's Extreme Angler FC-5000",
  [19970] = "Arcanite Fishing Pole",
}

-- GetItemInfo equip locations that mean "not equippable". Classic clients
-- return "" for these items. WoW Forever returns "INVTYPE_NON_EQUIP_IGNORE"
-- (observed in game: Long Tail Feather, item 5116, with IsEquippableItem
-- false); "INVTYPE_NON_EQUIP" is the same sentinel's older name and has not
-- been observed. Only these explicit values pass; any other location is
-- treated as gear, and IsEquippableItem must also say false.
Rules.NON_EQUIP_LOCATIONS = {
  [""] = true,
  INVTYPE_NON_EQUIP = true,
  INVTYPE_NON_EQUIP_IGNORE = true,
}

Rules.LABELS = {
  ["sell"] = "sell",
  ["no-value"] = "merchant does not buy it",
  ["item-info-pending"] = "item data is not cached yet",
  ["gray"] = "poor quality (left to junk sellers)",
  ["quality"] = "quality not enabled",
  ["protected-class"] = "protected item type",
  ["food-protected"] = "food or drink is protected",
  ["food-unknown"] = "food or drink could not be confirmed as plain",
  ["mana-unknown"] = "potion not proven to restore mana only",
  ["equippable"] = "equippable",
  ["gear-protected"] = "gear type that is never sold",
  ["gear-unknown"] = "gear safety could not be confirmed",
  ["gear-variant"] = "gear variant (enchanted, suffixed, upgraded or otherwise not the plain item); "
    .. "its price cannot be matched",
  ["equipment-set"] = "in an equipment set",
  ["equipment-set-unknown"] = "cannot tell whether it is in an equipment set",
  ["gear-stale"] = "gear price is too old",
  ["soulbound-no-provider"] = "soulbound gear needs Forever Leveling BiS (API version 6 or later)",
  ["soulbound-unknown"] = "soulbound gear comparison could not be confirmed",
  ["soulbound-pending"] = "soulbound gear comparison is still loading",
  ["soulbound-upgrade"] = "soulbound gear is not strictly worse than what you wear",
  ["soulbound-config"] = "soulbound gear cannot be compared with your current slots and weapon setup",
  ["soulbound-weapon-review"] = "manual weapon review: only a tick on its row in the AVB window can sell it",
  ["soulbound-effect"] = "soulbound gear has an effect or tooltip line that a score may miss",
  ["soulbound-future"] = "soulbound gear for a later level",
  ["soulbound-wish"] = "soulbound gear on a Forever Leveling BiS wish list",
  ["soulbound-limit"] = "soulbound per-batch limit reached",
  ["soulbound-disenchant"] = "green or rare soulbound gear kept for disenchanting",
  ["soulbound-enchant"] = "soulbound gear whose enchant or armor kit cannot be identified",
  ["soulbound-variant"] = "soulbound gear that is not the plain item (enchanted, gemmed, random suffix or "
    .. "otherwise modified): only plain items are compared",
  ["equippable-unknown"] = "cannot tell whether it is equippable",
  ["tool"] = "profession or class tool",
  ["category"] = "item type not enabled",
  ["keep"] = "on the keep list",
  ["locked"] = "locked",
  ["bound"] = "bound (cannot be auctioned)",
  ["bound-unknown"] = "cannot tell whether it is bound",
  ["specialty-bag"] = "in a specialty bag",
  ["specialty-bag-unknown"] = "cannot tell whether its bag is a specialty bag",
  ["openable"] = "has loot inside",
  ["quest"] = "quest item",
  ["quest-unknown"] = "cannot tell whether it is a quest item",
  ["refundable"] = "still refundable",
  ["refund-unknown"] = "cannot tell whether it is refundable",
  ["dejunk"] = "Dejunk treats it as junk",
  ["dejunk-unknown"] = "Dejunk is loaded but cannot answer",
  ["craft-reagent"] = "material a known recipe can still use for skill-ups",
  ["craft-unconfirmed"] = "material not confirmed by a current profession scan",
  ["craft-outgrown"] = "outgrown material (material selling is off)",
  ["material-stale"] = "outgrown materials need a price from today's scan day",
  ["material-limit"] = "replacement loss is above the material limit",
  ["quest-polestar"] = "Polestar: a quest still needs it",
  ["quest-polestar-unknown"] = "Polestar is loaded but could not answer",
  ["craft-coverage"] = "craft guard: this character's learned recipes are not all recorded",
  ["auctionator-missing"] = "Auctionator price API unavailable",
  ["auctionator-error"] = "Auctionator lookup failed",
  ["no-price"] = "no Auctionator price",
  ["bad-price"] = "invalid Auctionator price",
  ["no-age"] = "no Auctionator scan age",
  ["bad-age"] = "invalid Auctionator scan age",
  ["key-mismatch"] = "price and age cannot be matched to one key",
  ["stale"] = "Auctionator price is too old",
  ["bait"] = "suspiciously low auction price",
  ["suffix-unverified"] = "random-suffix price cannot be tied to Auctionator's own key for this suffix",
  ["suffix-unpriced"] = "no Auctionator price for this random suffix",
  ["recipe-stale"] = "recipes need a price from today's scan day",
  ["recipe-limit"] = "buy-back loss (full AH price minus vendor) is above the per-stack limit",
  ["auction-better"] = "gives up more AH proceeds than the per-stack limit",
  ["relative-limit"] = "gives up more than the relative cap of its AH value",
  ["limit-unknown"] = "per-stack limit unavailable",
}

local function verdict(v, action, code, detail)
  v.action, v.code, v.detail = action, code, detail
  return v
end

--- Evaluates one bag item snapshot (from `Api.ReadSlot`).
--- `opts.limitCap` (copper) keeps the per-stack limit at or below a run's
--- starting limit.
function Rules.Evaluate(item, opts)
  local db = ns.db
  local v = { item = item }

  if item.hasNoValue then return verdict(v, "skip", "no-value") end

  local info = Api.ItemInfo(item.link)
  if not info then return verdict(v, "hold", "item-info-pending") end
  v.info = info
  v.unitVendor = info.sellPrice
  if info.sellPrice <= 0 then return verdict(v, "skip", "no-value") end

  local quality = item.quality
  if type(quality) ~= "number" then return verdict(v, "hold", "item-info-pending", "quality unknown") end
  if quality == 0 then return verdict(v, "skip", "gray") end
  local gearClass = ns.Gear.IsGearClass(info.classID)
  -- Rare gear only on the soulbound track, with its own opt-in; epic never.
  local rare = quality == 3 and gearClass and db.sellSoulbound and db.soulboundRare
  if not rare and not (ns.QUALITY_NAMES[quality] and db.qualities[quality]) then
    return verdict(v, "skip", "quality")
  end

  local consumable = info.classID == CLASS.Consumable
  local food = consumable and info.subclassID == 5
  -- This character's opt-in brings every potion into scope; only those proven
  -- to restore mana and nothing else get past the check below.
  local potion = consumable and info.subclassID == ns.Mana.SUBCLASS and ns.Mana.Enabled()
  if consumable and not (food and db.sellFood) and not potion then
    return verdict(v, "skip", "protected-class", "consumable")
  end
  local gear = (db.sellGear or db.sellSoulbound) and gearClass
  if food then
    local plain, reason = ns.Food.IsPlain(item, info)
    if plain == false then return verdict(v, "hold", "food-protected", reason) end
    if plain ~= true then return verdict(v, "hold", "food-unknown", reason) end
  elseif potion then
    local proven, reason = ns.Mana.IsManaOnly(item, info)
    if proven ~= true then return verdict(v, "hold", "mana-unknown", reason) end
    v.manaPotion = true
  elseif gear then
    v.gear = true
  elseif info.classID == CLASS.Recipe and db.sellRecipes then
    if not Rules.RECIPE_SUBCLASSES[info.subclassID] then
      return verdict(v, "skip", "protected-class", info.subclassID == 0 and "recipe book" or "recipe type")
    end
    v.recipe = true
  elseif PROTECTED_CLASSES[info.classID] then
    return verdict(v, "skip", "protected-class", PROTECTED_CLASSES[info.classID])
  end
  if info.bindType == Api.BIND_QUEST then return verdict(v, "skip", "quest") end
  if Rules.TOOL_IDS[item.itemID] then return verdict(v, "skip", "tool", Rules.TOOL_IDS[item.itemID]) end

  if gear then
    -- Opt-in gear: only plain, provably unmodified armor and weapons; random
    -- suffixes with their own Auctionator price; on the soulbound track also
    -- rings, necks and random suffixes (scored on the exact link). Unknown
    -- bound state uses the strict checks and holds below.
    local boundNow = Api.IsBound(item)
    local action, code, detail, extra = ns.Gear.Check(item, info, Rules.GearOptions(boundNow))
    if action then
      -- A bound variant has no auction price to mismatch: say why it really
      -- holds (only plain items are compared, or bound gear cannot sell).
      if code == "gear-variant" and Api.IsBound(item) == true then
        if db.sellSoulbound then return verdict(v, "hold", "soulbound-variant", detail) end
        return verdict(v, "hold", "bound")
      end
      -- Ignoring enchants never reaches unbound gear; say why.
      if code == "gear-variant" and boundNow == false and db.soulboundIgnoreEnchants then
        -- Nil and a reason for an unreadable link: its own hold reason stays.
        local bare, enchant = ns.Gear.WithoutEnchant(item.link)
        if bare and enchant then
          detail = detail .. "; its enchant is not ignored while unbound: Auctionator prices only the plain item"
        end
      end
      return verdict(v, action, code, detail)
    end
    v.gearExtra = extra
    -- Unbound gear sells only on the priced gear track, and never at rare.
    if rare or not db.sellGear then
      local bound = Api.IsBound(item)
      if bound == nil then return verdict(v, "hold", "bound-unknown") end
      if not bound then
        if rare then return verdict(v, "skip", "quality", "rare gear sells only when soulbound") end
        return verdict(v, "skip", "protected-class", "unbound gear (the armor and weapons option is off)")
      end
    end
  else
    local equippable = Api.IsEquippable(item.link)
    if equippable == nil then return verdict(v, "hold", "equippable-unknown") end
    if type(info.equipLoc) ~= "string" then
      return verdict(v, "hold", "equippable-unknown", "equip location unreadable")
    end
    if equippable or not Rules.NON_EQUIP_LOCATIONS[info.equipLoc] then
      return verdict(v, "skip", "equippable", info.equipLoc ~= "" and info.equipLoc or nil)
    end

    local category = CATEGORY_BY_CLASS[info.classID]
    if not food and not potion and not v.recipe and not (category and db.categories[category]) then
      return verdict(v, "skip", "category")
    end
  end

  -- In scope from here on: anything that stops the sale is a hold.
  if db.keep[item.itemID] then return verdict(v, "hold", "keep") end
  if item.locked then return verdict(v, "hold", "locked") end
  if item.hasLoot then return verdict(v, "hold", "openable") end

  local specialty = Api.IsSpecialtyBag(item.bag)
  if specialty == nil then return verdict(v, "hold", "specialty-bag-unknown") end
  if specialty then return verdict(v, "hold", "specialty-bag") end

  local bound = Api.IsBound(item)
  if bound == nil then return verdict(v, "hold", "bound-unknown") end
  if bound then
    if not (gear and db.sellSoulbound) then return verdict(v, "hold", "bound") end
    v.soulbound = true
  end

  local quest = Api.IsQuestSlot(item.bag, item.slot)
  if quest == nil then return verdict(v, "hold", "quest-unknown") end
  if quest then return verdict(v, "hold", "quest") end

  -- Polestar's public quest check (Polestar.lua). Before the craft guard and
  -- its allow list, so an allowed item still keeps its quest protection.
  local polestarNeeded, polestarWhy, polestarState = ns.Polestar.IsItemNeeded(item.itemID)
  if polestarNeeded == true then return verdict(v, "hold", "quest-polestar") end
  if polestarState == "error" then return verdict(v, "hold", "quest-polestar-unknown", polestarWhy) end

  local refundable = Api.IsRefundable(item.bag, item.slot)
  if refundable == nil then return verdict(v, "hold", "refund-unknown") end
  if refundable then return verdict(v, "hold", "refundable") end

  local junk, junkError = ns.Dejunk.IsJunk(item.bag, item.slot)
  if junk == nil then return verdict(v, "hold", "dejunk-unknown", junkError) end
  if junk then return verdict(v, "skip", "dejunk") end

  if db.craftGuard and not db.allow[item.itemID] then
    local class = ns.Craft.Classify(item.itemID, opts and opts.craftModel)
    if class then
      v.material = class
      if class.tier == "active" and db.materialActiveHold then
        return verdict(v, "hold", "craft-reagent", class.reason)
      elseif class.tier == "unconfirmed" then
        return verdict(v, "hold", "craft-unconfirmed", class.reason)
      elseif class.tier == "outgrown" and not db.materialSell then
        return verdict(v, "hold", "craft-outgrown", class.reason)
      end
    end
    local covered, why = ns.Craft.Coverage()
    if not covered then return verdict(v, "hold", "craft-coverage", why) end
  end

  -- Soulbound gear: no auction price exists. Only a strict non-upgrade on
  -- every spec line may sell, for its vendor price (Soulbound.lua).
  if v.soulbound then
    -- Green and rare gear can be disenchanted; protected by default when this
    -- character can disenchant, or when that cannot be told.
    if quality >= 2 and db.soulboundKeepDisenchant then
      local enchanter, why = ns.Soulbound.Disenchanter()
      if enchanter ~= false then
        return verdict(v, "hold", "soulbound-disenchant", enchanter and ("this character " .. why)
          or ("cannot tell whether this character can disenchant: " .. tostring(why)))
      end
    end
    -- The change signals withdraw a stale review or confirmation; without
    -- them registered, nothing soulbound is offered (tried again each time).
    local listening, missing = ns.Soulbound.Listen()
    if not listening and ns.Soulbound.Provider() then
      local _, names = ns.Soulbound.Listening()
      return verdict(v, "hold", "soulbound-unknown", "Forever Leveling BiS change signals not registered ("
        .. table.concat(names or missing or {}, ", ") .. ")")
    end
    local judged = ns.Soulbound.Judge(item, info, v.gearExtra)
    v.enchant = judged.enchant
    v.trace = judged.trace
    if not judged.ok then return verdict(v, "hold", judged.code, judged.detail) end
    v.comparison, v.compared = judged.comparison, judged.slots
    v.effects, v.unusable, v.future = judged.effects, judged.unusable, judged.future
    local detail = judged.summary .. Rules.GearNotes(v.gearExtra)
    if judged.manualWeapon then
      v.manualWeapon = true
      return verdict(v, "hold", "soulbound-weapon-review", detail)
    end
    return verdict(v, "sell", "sell", detail)
  end

  -- Gear has age limits of its own, checked next, instead of the general one.
  local price
  if v.gearExtra and v.gearExtra.suffix then
    -- Only Auctionator's own key for this suffix; never the item-ID price.
    price = ns.Pricing.SuffixLookup(item.itemID, item.link, math.huge)
    v.priceKey = price.key
  else
    price = ns.Pricing.Lookup(item.itemID, item.link, v.gear and math.huge or db.maxAgeDays)
  end
  v.price = price
  if not price.ok then return verdict(v, "hold", price.code, price.detail) end
  if v.gear then
    local ageLimit, rule, noHistory = Rules.GearAgeLimit(v, opts and opts.craftModel)
    if price.age > ageLimit then
      -- Too old by itself. Enough recent scan days of the same key may still
      -- give a careful estimate; a quote within its limit never gets here.
      if not noHistory then
        v.history = ns.Pricing.History(price.key or tostring(item.itemID), price.price, price.age)
        noHistory = v.history.detail
      end
      if noHistory then
        return verdict(v, "hold", "gear-stale", ("last seen %s ago; %s; price history: %s"):format(
          ns.count(price.age, "scan day"), rule, noHistory))
      end
      -- What a confirmation is bound to: the limit and every history input.
      v.historyId = ageLimit .. "|" .. v.history.id
    end
  end
  local history = v.history
  -- Recipe prices move with every listing: only today's scan day counts (still
  -- a scan-day price, not proof of what is listed now).
  if v.recipe and price.age ~= 0 then
    return verdict(v, "hold", "recipe-stale", ("last seen %d scan day(s) ago"):format(price.age))
  end

  v.unitAuction = history and history.price or price.price
  v.unitNet = history and history.net or price.net
  -- Shown wherever the stack is offered; 0 is the current scan day.
  v.priceAge = price.age

  -- A 1c listing, or one far below what a merchant pays, is more likely bait
  -- or a mistake than a market price. With a history too, this looks at the
  -- latest price: an estimate is never below it. One exception: a quote of 1c,
  -- itself within its age limit, for an item a merchant also buys at exactly 1c.
  -- No lower price exists there, so 1c is no sign of bait (1.22.0).
  local parity = not history and price.price == 1 and info.sellPrice == 1
  if not parity and (price.price <= 1 or price.price * 100 < info.sellPrice * db.baitFloorPercent) then
    return verdict(v, "hold", "bait", ("auction %s vs vendor %s"):format(
      ns.formatMoney(price.price), ns.formatMoney(info.sellPrice)))
  end

  -- Per-stack sacrifice limit (Threshold.lua): the estimated AH proceeds this
  -- whole stack gives up by being vendored must be within the current limit.
  local limit, limitProblem = ns.Threshold.Effective(opts and opts.limitCap)
  if not limit then return verdict(v, "hold", "limit-unknown", limitProblem) end
  local sells, delta, why = ns.Threshold.Judge(limit, v.unitNet, info.sellPrice, item.count)
  v.delta, v.limit = delta, limit
  local detail = ("gives up %s of AH net for x%d: net %s vs vendor %s each; limit %s, %s"):format(
    ns.formatMoney(delta), item.count, ns.formatMoney(v.unitNet), ns.formatMoney(info.sellPrice),
    ns.formatMoney(limit.copper), limit.mode) .. Rules.GearNotes(v.gearExtra, v.priceKey)
    .. (v.manaPotion and "; mana potion: restores mana only" or "")
    .. (history and Rules.HistoryNote(history)
      or price.age > 0 and ("; OLDER PRICE: last seen %s ago"):format(ns.count(price.age, "scan day")) or "")
  -- A recipe also needs its buy-back loss (the full AH price you would pay
  -- for another, minus the vendor price, x count) within the per-stack limit.
  if sells and v.recipe then
    local perUnit = price.price - info.sellPrice
    if perUnit < 0 then perUnit = 0 end
    local loss = perUnit * item.count
    v.replacementLoss = loss
    local math_ = ("%s recipe: buy-back loss %s = max(0, AH %s - vendor %s) x %d, limit %s; a scan-day price, "
      .. "not proof one is listed now; not checked whether it is learned or wanted by another character"):format(
      Rules.RECIPE_SUBCLASSES[info.subclassID], ns.formatMoney(loss), ns.formatMoney(price.price),
      ns.formatMoney(info.sellPrice), item.count, ns.formatMoney(limit.copper))
    if loss > limit.copper then return verdict(v, "hold", "recipe-limit", math_) end
    return verdict(v, "sell", "sell", detail .. "; " .. math_)
  end
  -- A crafting material that may sell (outgrown, or active with its hold
  -- off) also needs today's price and a replacement loss, at the full AH
  -- price you would pay to buy it back, within the material limit.
  local class = v.material
  if sells and class then
    if price.age ~= 0 then
      return verdict(v, "hold", "material-stale", ("last seen %d scan day(s) ago; %s"):format(price.age, class.reason))
    end
    local perUnit = price.price - info.sellPrice
    if perUnit < 0 then perUnit = 0 end
    local loss = perUnit * item.count
    local materialLimit = ns.Threshold.MaterialLimit(limit, class.tier)
    v.materialLoss, v.materialLimit = loss, materialLimit
    local math_ = ("%s material: replacement loss %s = max(0, AH %s - vendor %s) x %d; material limit %s; %s"):format(
      class.tier, ns.formatMoney(loss), ns.formatMoney(price.price), ns.formatMoney(info.sellPrice), item.count,
      ns.formatMoney(materialLimit), class.reason)
    if loss > materialLimit then return verdict(v, "hold", "material-limit", math_) end
    return verdict(v, "sell", "sell", detail .. "; " .. math_)
  end
  if sells then return verdict(v, "sell", "sell", detail) end
  if why == "relative" then
    return verdict(v, "hold", "relative-limit", detail .. (", relative cap %d%%"):format(db.relativePercent))
  end
  return verdict(v, "hold", "auction-better", detail)
end

--- The oldest quote, in scan days, that the unbound gear of verdict `v` may
--- sell at, the rule as text, and why price history may not stand in for an
--- older quote (nil when it may). Only plain gear has the adjustable limit. A
--- random suffix needs a quote from today's scan day, or its own history. Gear
--- that is also a recorded crafting material (also with the craft guard off or
--- on the allow list) always needs today's.
function Rules.GearAgeLimit(v, model)
  if v.material or ns.Craft.Classify(v.item.itemID, model) then
    return 0, "gear that is also a recorded crafting material always needs a price from today's scan day",
      "never used for recorded materials"
  end
  local days = ns.db.gearAgeDays
  local noHistory = Rules.NoGearHistory()
  if v.gearExtra and v.gearExtra.suffix then
    return 0, "the random-suffix gear limit is today's scan day", noHistory
  end
  return days, ("the plain gear limit is %s (/avb gear age 0-7)"):format(
    days == 0 and "today's scan day" or ns.count(days, "scan day")), noHistory
end

--- Why no gear may use price history, or nil when it may. A gear price age of
--- 0 asks for today's prices only, so it turns history off too.
function Rules.NoGearHistory()
  if ns.db.gearAgeDays == 0 then return "not used while the gear price age is 0 (/avb gear age)" end
  if not ns.db.gearHistory then return "off (/avb gear history on)" end
end

--- The review note of a price estimated from history, starting with "; ".
function Rules.HistoryNote(history)
  return ("; HISTORY PRICE, not a current one: last %s, seen %s ago; weighted %s over %s; judged at the higher, %s")
    :format(ns.formatMoney(history.last), ns.count(history.age, "scan day"), ns.formatMoney(history.estimate),
    ns.count(history.days, "scan day"), ns.formatMoney(history.price))
end

--- Gear.Check's options for a stack whose bound state is `bound` (true,
--- false or nil): the soulbound track (bound, soulbound selling on) takes
--- rings and necks, upgrade info and random suffixes (scored on the exact
--- link), and with its option an ignored enchant; unbound gear takes random
--- suffixes with the suffix option, and never an enchant.
function Rules.GearOptions(bound)
  local db = ns.db
  local soulboundTrack = bound == true and db.sellSoulbound or false
  return { jewelry = soulboundTrack, bound = soulboundTrack,
    ignoreEnchant = soulboundTrack and db.soulboundIgnoreEnchants or false,
    suffix = soulboundTrack or (bound == false and db.sellGear and db.gearSuffix) or false }
end

--- Review notes for a gear stack's link details (Gear.Check's extra table),
--- each starting with "; ".
function Rules.GearNotes(extra, priceKey)
  if type(extra) ~= "table" then return "" end
  local notes = {}
  if extra.suffix then
    notes[#notes + 1] = priceKey and ("random suffix %q, priced only from Auctionator's suffix key %s"):format(
      extra.suffix, priceKey) or ("random suffix %q"):format(extra.suffix)
  end
  if extra.modifier then
    notes[#notes + 1] = "link modifier 28 (meaning unverified; name, item level and stats match the base item)"
  end
  if extra.zeroUpgrade then
    notes[#notes + 1] = "upgrade info all zero (as seen on plain WoW Forever gear)"
  end
  if extra.upgrade then
    notes[#notes + 1] = "upgrade info present (meaning unverified on WoW Forever: " .. extra.upgrade .. ")"
  end
  if #notes == 0 then return "" end
  return "; " .. table.concat(notes, "; ")
end

function Rules.Label(v)
  local label = Rules.LABELS[v.code] or v.code
  if v.detail then label = label .. " (" .. v.detail .. ")" end
  return label
end

local function stackValue(v)
  return (v.unitVendor or 0) * v.item.count
end

--- Evaluates every carried bag slot. Returns a plan with `sell` (best vendor
--- value first), `hold` and `skip` lists, and the `unreadable` slot and
--- `unreadableBags` counts. `opts.setAside(sell)` may name verdicts (a set) to
--- move from `sell` to `aside` before the soulbound cap: they never sell and
--- take no place.
function Rules.Plan(opts)
  local plan = { sell = {}, hold = {}, skip = {}, manualWeapons = {}, unreadable = 0, total = 0, sacrificed = 0 }
  -- Plan runs synchronously. Build the account-wide graph once, not once per
  -- bag slot. The seller independently rebuilds it at each sale recheck.
  local options = { limitCap = opts and opts.limitCap,
    craftModel = (ns.db.craftGuard or ns.db.sellGear) and ns.Craft.Model() or nil }
  plan.unreadableBags = Api.EachSlot(function(bag, slot)
    local item = Api.ReadSlot(bag, slot)
    if item == nil then
      plan.unreadable = plan.unreadable + 1
    elseif item then
      local v = Rules.Evaluate(item, options)
      -- Held unless its own row was ticked; listed apart, so a window can offer it.
      if v.manualWeapon then
        if opts and opts.weaponApproved and opts.weaponApproved(v) then
          v.action, v.code = "sell", "sell"
        else
          plan.manualWeapons[#plan.manualWeapons + 1] = v
        end
      end
      local list = plan[v.action]
      list[#list + 1] = v
      if v.action == "sell" then
        plan.total = plan.total + stackValue(v)
        plan.sacrificed = plan.sacrificed + (v.delta or 0)
      end
    end
  end)
  plan.limit, plan.limitProblem = ns.Threshold.Effective(opts and opts.limitCap)
  table.sort(plan.sell, function(a, b)
    -- A manual weapon comes last: it never takes an ordinary stack's place.
    if a.manualWeapon ~= b.manualWeapon then return not a.manualWeapon end
    local av, bv = stackValue(a), stackValue(b)
    if av ~= bv then return av > bv end
    if a.item.bag ~= b.item.bag then return a.item.bag < b.item.bag end
    return a.item.slot < b.item.slot
  end)
  plan.aside = {}
  if opts and opts.setAside then
    local aside, left = opts.setAside(plan.sell), {}
    for _, v in ipairs(plan.sell) do
      if aside[v] then
        plan.aside[#plan.aside + 1] = v
        plan.total = plan.total - stackValue(v)
        plan.sacrificed = plan.sacrificed - (v.delta or 0)
      else
        left[#left + 1] = v
      end
    end
    plan.sell = left
  end
  -- At most soulboundPerVisit soulbound items per batch (counting those a
  -- running sale already sold); the rest wait, held.
  local room = ns.db.soulboundPerVisit - Rules.SoulboundSold()
  local kept = {}
  for _, v in ipairs(plan.sell) do
    if v.soulbound and room <= 0 then
      v.action, v.code, v.detail = "hold", "soulbound-limit", ("%d per batch"):format(ns.db.soulboundPerVisit)
      plan.hold[#plan.hold + 1] = v
      plan.total = plan.total - stackValue(v)
    else
      if v.soulbound then room = room - 1 end
      kept[#kept + 1] = v
    end
  end
  plan.sell = kept
  return plan
end

Rules.StackValue = stackValue

--- Soulbound items the running batch has sold (0 when none runs).
function Rules.SoulboundSold()
  local Seller = ns.Seller
  return Seller and Seller.SoulboundSoldThisBatch and Seller.SoulboundSoldThisBatch() or 0
end

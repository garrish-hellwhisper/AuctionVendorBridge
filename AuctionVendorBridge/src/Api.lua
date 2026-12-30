-- Game API wrappers. Every call is presence-gated and pcall-guarded; an API
-- that is missing or errors reports "unknown", and callers treat unknown as
-- "do not sell".

local _, ns = ...

local Api = {}
ns.Api = Api

-- Enum.ItemClass values, with the numeric IDs as a fallback.
local function itemClass(name, fallback)
  local enum = type(Enum) == "table" and type(Enum.ItemClass) == "table" and Enum.ItemClass[name]
  return type(enum) == "number" and enum or fallback
end

Api.CLASS = {
  Consumable = itemClass("Consumable", 0),
  Container = itemClass("Container", 1),
  Weapon = itemClass("Weapon", 2),
  Gem = itemClass("Gem", 3),
  Armor = itemClass("Armor", 4),
  Reagent = itemClass("Reagent", 5),
  Projectile = itemClass("Projectile", 6),
  Tradegoods = itemClass("Tradegoods", 7),
  ItemEnhancement = itemClass("ItemEnhancement", 8),
  Recipe = itemClass("Recipe", 9),
  Quiver = itemClass("Quiver", 11),
  Questitem = itemClass("Questitem", 12),
  Key = itemClass("Key", 13),
  Miscellaneous = itemClass("Miscellaneous", 15),
}

-- Enum.ItemWeaponSubclass.Fishingpole.
Api.FISHING_POLE_SUBCLASS = type(Enum) == "table" and type(Enum.ItemWeaponSubclass) == "table"
  and Enum.ItemWeaponSubclass.Fishingpole or 20

-- Enum.ItemBind.Quest.
Api.BIND_QUEST = type(Enum) == "table" and type(Enum.ItemBind) == "table" and Enum.ItemBind.Quest or 4

local function safe(fn, ...)
  if type(fn) ~= "function" then return false, "missing" end
  return pcall(fn, ...)
end

function Api.Now()
  if type(GetTime) == "function" then
    local ok, now = pcall(GetTime)
    if ok and type(now) == "number" then return now end
  end
  return 0
end

--- Runs `fn` after `seconds`. Returns false when no timer API exists.
function Api.After(seconds, fn)
  if type(C_Timer) ~= "table" then return false end
  local ok = safe(C_Timer.After, seconds, fn)
  return ok
end

-- ============================================================================
-- Bags
-- ============================================================================

function Api.FirstBag()
  return type(BACKPACK_CONTAINER) == "number" and BACKPACK_CONTAINER or 0
end

function Api.LastBag()
  local n = NUM_TOTAL_EQUIPPED_BAG_SLOTS or NUM_BAG_SLOTS
  return type(n) == "number" and n or 4
end

--- Returns the slot count of a bag (0 when no bag is equipped there), or
--- `nil` when it cannot be read.
function Api.NumSlots(bag)
  local ok, n = safe(type(C_Container) == "table" and C_Container.GetContainerNumSlots, bag)
  if ok and type(n) == "number" and n >= 0 then return n end
  return nil
end

--- Returns a snapshot of the item in a bag slot, `false` for an empty slot,
--- or `nil` and a reason when the slot cannot be read. `isBound` is the raw
--- container field (nil when the client does not report it); use Api.IsBound.
function Api.ReadSlot(bag, slot)
  if type(C_Container) ~= "table" then return nil, "container API missing" end
  local ok, info = safe(C_Container.GetContainerItemInfo, bag, slot)
  if not ok then return nil, "container read failed" end
  if info == nil then return false end
  if type(info) ~= "table" then return nil, "container read failed" end
  local itemID = ns.toInteger(info.itemID)
  local count = ns.toInteger(info.stackCount)
  local link = info.hyperlink
  if not itemID or not count or count < 1 or type(link) ~= "string" then
    return nil, "item data incomplete"
  end
  local isBound = nil
  if type(info.isBound) == "boolean" then isBound = info.isBound end
  return {
    bag = bag,
    slot = slot,
    itemID = itemID,
    link = link,
    count = count,
    quality = info.quality,
    locked = info.isLocked == true,
    hasLoot = info.hasLoot == true,
    hasNoValue = info.hasNoValue == true,
    isBound = isBound,
  }
end

--- Calls `fn(bag, slot)` for every carried bag slot. Returns the number of
--- bags whose size could not be read (their slots are not visited).
function Api.EachSlot(fn)
  local unreadable = 0
  for bag = Api.FirstBag(), Api.LastBag() do
    local slots = Api.NumSlots(bag)
    if slots == nil then
      unreadable = unreadable + 1
    else
      for slot = 1, slots do fn(bag, slot) end
    end
  end
  return unreadable
end

--- Returns true if any carried item is locked (being moved, sold or used),
--- `nil` if a bag or slot cannot be read.
function Api.AnySlotLocked()
  local locked, unknown = false, false
  local unreadableBags = Api.EachSlot(function(bag, slot)
    local item = Api.ReadSlot(bag, slot)
    if item == nil then unknown = true elseif item and item.locked then locked = true end
  end)
  if locked then return true end
  if unknown or unreadableBags > 0 then return nil end
  return false
end

--- Returns true, false, or nil (unknown) for a refundable purchase. A missing
--- API is unknown. A nil answer from the API means "no purchase info", which
--- is how the client reports items that were not bought (as Dejunk reads it).
function Api.IsRefundable(bag, slot)
  if type(C_Container) ~= "table" or type(C_Container.GetContainerItemPurchaseInfo) ~= "function" then
    return nil
  end
  local ok, info = pcall(C_Container.GetContainerItemPurchaseInfo, bag, slot, false)
  if not ok then return nil end
  if info == nil then return false end
  if type(info) ~= "table" then return nil end
  local seconds = info.refundSeconds
  if seconds == nil then return false end
  if type(seconds) ~= "number" then return nil end
  return seconds > 0
end

--- Returns true, false, or nil (unknown) for a quest item or quest starter.
--- A missing API or an answer that is not a table is unknown.
function Api.IsQuestSlot(bag, slot)
  if type(C_Container) ~= "table" or type(C_Container.GetContainerItemQuestInfo) ~= "function" then
    return nil
  end
  local ok, info = pcall(C_Container.GetContainerItemQuestInfo, bag, slot)
  if not ok or type(info) ~= "table" then return nil end
  return info.isQuestItem == true or (type(info.questID) == "number" and info.questID > 0)
end

--- Returns true, false, or nil (unknown) for a soulbound or account-bound item.
--- Prefers C_Item.IsBound(ItemLocation); falls back to the container field.
function Api.IsBound(item)
  if type(C_Item) == "table" and type(C_Item.IsBound) == "function"
    and type(ItemLocation) == "table" and type(ItemLocation.CreateFromBagAndSlot) == "function" then
    local okLocation, location = pcall(ItemLocation.CreateFromBagAndSlot, ItemLocation, item.bag, item.slot)
    if not okLocation or location == nil then return nil end
    local ok, bound = pcall(C_Item.IsBound, location)
    if not ok or type(bound) ~= "boolean" then return nil end
    return bound
  end
  return item.isBound
end

--- Returns true when the bag is a specialty bag (herb, enchanting, soul,
--- quiver, ammo and similar), false for a normal bag, nil when unknown.
function Api.IsSpecialtyBag(bag)
  if bag == Api.FirstBag() then return false end
  if type(C_Container) ~= "table" then return nil end
  local ok, _, family = safe(C_Container.GetContainerNumFreeSlots, bag)
  if not ok or type(family) ~= "number" then return nil end
  return family ~= 0
end

--- Sells (uses) the item in a slot. Returns true if the call did not error.
function Api.UseSlot(bag, slot)
  if type(C_Container) ~= "table" then return false end
  local ok = safe(C_Container.UseContainerItem, bag, slot)
  return ok
end

-- ============================================================================
-- Items
-- ============================================================================

local function getItemInfoFn()
  if type(C_Item) == "table" and type(C_Item.GetItemInfo) == "function" then return C_Item.GetItemInfo end
  if type(GetItemInfo) == "function" then return GetItemInfo end
  return nil
end

--- Returns static item data, or `nil` while the client has not cached it.
function Api.ItemInfo(item)
  -- name, link, quality, itemLevel, minLevel, type, subType, stackCount,
  -- equipLoc, texture, sellPrice, classID, subclassID, bindType, expansionID,
  -- setID (nilable), isCraftingReagent (ItemDocumentation.lua, C_Item.GetItemInfo).
  local ok, name, _, _, _, minLevel, _, _, _, equipLoc, _, sellPrice, classID, subclassID, bindType, _, setID,
    isCraftingReagent = safe(getItemInfoFn(), item)
  if not ok or type(name) ~= "string" then return nil end
  sellPrice = ns.toInteger(sellPrice)
  if sellPrice == nil or type(classID) ~= "number" then return nil end
  return {
    name = name,
    equipLoc = equipLoc,
    sellPrice = sellPrice,
    classID = classID,
    subclassID = subclassID,
    bindType = bindType,
    minLevel = minLevel,
    setID = setID,
    isCraftingReagent = isCraftingReagent == true,
  }
end

--- Returns true, false or nil (unknown).
function Api.IsEquippable(item)
  local fn = (type(C_Item) == "table" and C_Item.IsEquippableItem) or IsEquippableItem
  local ok, result = safe(fn, item)
  if not ok then return nil end
  return result == true
end

function Api.ItemName(itemID)
  local info = Api.ItemInfo(itemID)
  return info and info.name or nil
end

-- ============================================================================
-- Merchant and UI state
-- ============================================================================

local function frameVisible(frame)
  if type(frame) ~= "table" then return false end
  local method = frame.IsVisible or frame.IsShown
  if type(method) ~= "function" then return false end
  local ok, visible = pcall(method, frame)
  return ok and visible == true
end

function Api.MerchantVisible()
  return frameVisible(MerchantFrame)
end

-- Frames that change what using a bag item does: with any of them open, a
-- "sale" could put the item in a trade, a mail, a bank or an auction instead.
local CONFLICTING_FRAMES = {
  "TradeFrame", "SendMailFrame", "MailFrame", "BankFrame", "GuildBankFrame",
  "AuctionFrame", "AuctionHouseFrame", "BlackMarketFrame",
}

-- Conflicting interactions in deterministic check order. `reconcile = true`
-- marks NPC/object interactions whose stale event flags may be cleared on
-- merchant show only when the live interaction API confirms false (and none of
-- their frames are visible). Trade can coexist with a merchant and is never
-- reconciled on merchant show.
local CONFLICTING_INTERACTIONS = {
  { kind = "trade", types = { "TradePartner" }, frames = { "TradeFrame" }, reconcile = false },
  { kind = "mailbox", types = { "MailInfo" }, frames = { "SendMailFrame", "MailFrame" }, reconcile = true },
  { kind = "bank", types = { "Banker", "CharacterBanker", "AccountBanker" }, frames = { "BankFrame" },
    reconcile = true },
  { kind = "guild bank", types = { "GuildBanker" }, frames = { "GuildBankFrame" }, reconcile = true },
  { kind = "auction house", types = { "Auctioneer", "BlackMarketAuctioneer" },
    frames = { "AuctionFrame", "AuctionHouseFrame", "BlackMarketFrame" }, reconcile = true },
}

local MERCHANT_INTERACTION_TYPES = { "Merchant", "Vendor" }

-- The same interactions, tracked by their open and close events so that a
-- renamed or replaced frame is still noticed, plus modern interaction-manager
-- events and loading-screen resets.
Api.INTERACTION_EVENTS = {
  TRADE_SHOW = { "trade", true }, TRADE_CLOSED = { "trade", false },
  MAIL_SHOW = { "mailbox", true }, MAIL_CLOSED = { "mailbox", false },
  BANKFRAME_OPENED = { "bank", true }, BANKFRAME_CLOSED = { "bank", false },
  GUILDBANKFRAME_OPENED = { "guild bank", true }, GUILDBANKFRAME_CLOSED = { "guild bank", false },
  AUCTION_HOUSE_SHOW = { "auction house", true }, AUCTION_HOUSE_CLOSED = { "auction house", false },
  PLAYER_INTERACTION_MANAGER_FRAME_SHOW = { "manager", true },
  PLAYER_INTERACTION_MANAGER_FRAME_HIDE = { "manager", false },
  PLAYER_ENTERING_WORLD = { "world", false },
}
local openInteractions = {}

local function interactionEnum()
  return type(Enum) == "table" and type(Enum.PlayerInteractionType) == "table" and Enum.PlayerInteractionType or nil
end

local function interactionKindForType(interactionType)
  if type(interactionType) ~= "number" then return nil end
  local enum = interactionEnum()
  if not enum then return nil end
  for _, entry in ipairs(CONFLICTING_INTERACTIONS) do
    for _, name in ipairs(entry.types) do
      if type(enum[name]) == "number" and enum[name] == interactionType then return entry.kind end
    end
  end
  return nil
end

local function isMerchantInteractionType(interactionType)
  if type(interactionType) ~= "number" then return false end
  local enum = interactionEnum()
  if not enum then return false end
  for _, name in ipairs(MERCHANT_INTERACTION_TYPES) do
    if type(enum[name]) == "number" and enum[name] == interactionType then return true end
  end
  return false
end

local function anyFrameVisible(names)
  for _, name in ipairs(names) do
    if frameVisible(_G[name]) then return true end
  end
  return false
end

-- Queries C_PlayerInteractionManager.IsInteractingWithNpcOfType for one entry.
-- Returns:
--   true, nil    - client confirms this interaction is active;
--   false, nil   - client confirms every known enum type for it is inactive;
--   nil, reason  - live API exists but errored or gave a non-boolean answer;
--   nil, nil     - live API or enum is unavailable on this client.
local function liveInteractionState(entry)
  local mgr = rawget(_G, "C_PlayerInteractionManager")
  if type(mgr) ~= "table" or type(mgr.IsInteractingWithNpcOfType) ~= "function" then
    return nil, nil
  end
  local enum = interactionEnum()
  if not enum then return nil, nil end
  local checked = 0
  for _, name in ipairs(entry.types) do
    local id = enum[name]
    if type(id) == "number" then
      checked = checked + 1
      local ok, active = pcall(mgr.IsInteractingWithNpcOfType, id)
      if not ok or type(active) ~= "boolean" then
        return nil, "cannot check " .. entry.kind .. " interaction"
      end
      if active then return true, nil end
    end
  end
  if checked == 0 then return nil, nil end
  return false, nil
end

--- Reconciles stale NPC/object interaction flags when a merchant opens.
--- Only clears a non-trade flag when the live interaction API confirms false
--- and none of that interaction's frames are visible. Trade is never cleared.
function Api.OnMerchantShow()
  for _, entry in ipairs(CONFLICTING_INTERACTIONS) do
    if entry.reconcile and openInteractions[entry.kind] and not anyFrameVisible(entry.frames) then
      local live, err = liveInteractionState(entry)
      if live == false and not err then
        openInteractions[entry.kind] = nil
      end
    end
  end
end

function Api.OnInteractionEvent(event, interactionType)
  local entry = Api.INTERACTION_EVENTS[event]
  if not entry then return end
  local kind, opened = entry[1], entry[2]
  if kind == "world" then
    openInteractions = {}
    return
  end
  if kind == "manager" then
    if opened and isMerchantInteractionType(interactionType) then
      Api.OnMerchantShow()
      return
    end
    local mapped = interactionKindForType(interactionType)
    if mapped then openInteractions[mapped] = opened or nil end
    return
  end
  openInteractions[kind] = opened or nil
end

--- Returns a reason when using a bag item would not be a plain sale. A
--- missing cursor or targeting API counts as blocking.
function Api.BlockingState()
  if type(CursorHasItem) ~= "function" then return "cannot check the cursor" end
  local okCursor, has = pcall(CursorHasItem)
  if not okCursor or has then return "an item is on the cursor" end
  if type(SpellIsTargeting) ~= "function" then return "cannot check spell targeting" end
  local okSpell, targeting = pcall(SpellIsTargeting)
  if not okSpell or targeting then return "a spell is waiting for a target" end
  for _, name in ipairs(CONFLICTING_FRAMES) do
    if frameVisible(_G[name]) then return name .. " is open" end
  end
  for _, entry in ipairs(CONFLICTING_INTERACTIONS) do
    local live, err = liveInteractionState(entry)
    if err then return err end
    if live then return "the " .. entry.kind .. " is open" end
  end
  local kind = next(openInteractions)
  if kind then return "the " .. kind .. " is open" end
  return nil
end

-- Upper bounds for plausible answers; anything larger is treated as unknown.
Api.MAX_MONEY = 1e12
Api.MAX_LEVEL = 1000

--- Returns the copper carried by the character (not banked), or nil and a reason.
function Api.Money()
  if type(GetMoney) ~= "function" then return nil, "GetMoney unavailable" end
  local ok, money = pcall(GetMoney)
  money = ok and ns.toInteger(money) or nil
  if not money or money < 0 or money > Api.MAX_MONEY then return nil, "carried money unavailable" end
  return money
end

--- Returns the character's level, or nil and a reason.
function Api.PlayerLevel()
  if type(UnitLevel) ~= "function" then return nil, "UnitLevel unavailable" end
  local ok, level = pcall(UnitLevel, "player")
  level = ok and ns.toInteger(level) or nil
  if not level or level < 1 or level > Api.MAX_LEVEL then return nil, "character level unavailable" end
  return level
end

--- The character's class token ("ROGUE"), or nil when it cannot be read.
function Api.PlayerClass()
  if type(UnitClass) ~= "function" then return nil end
  local ok, _, class = pcall(UnitClass, "player")
  if not ok or (type(issecretvalue) == "function" and issecretvalue(class)) then return nil end
  return type(class) == "string" and class:match("^%u+$") or nil
end

function Api.CharacterKey()
  local name = type(UnitName) == "function" and UnitName("player") or nil
  if type(name) ~= "string" or name == "" then return nil end
  local realm = type(GetRealmName) == "function" and GetRealmName() or nil
  if type(realm) == "string" and realm ~= "" then return name .. "-" .. realm end
  return name
end

function Api.IsAddOnLoaded(name)
  local fn = (type(C_AddOns) == "table" and C_AddOns.IsAddOnLoaded) or IsAddOnLoaded
  local ok, loaded = safe(fn, name)
  return ok and loaded and true or false
end

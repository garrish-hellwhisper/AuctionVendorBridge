-- Event wiring and slash registration.

local _, ns = ...

local Events = {}
ns.Events = Events

local BAG_ACTIVITY = {
  BAG_UPDATE = true,
  BAG_UPDATE_DELAYED = true,
  ITEM_LOCK_CHANGED = true,
  ITEM_LOCKED = true,
  ITEM_UNLOCKED = true,
  MERCHANT_UPDATE = true,
}

-- What a soulbound gear comparison depends on (Soulbound.lua): equipped
-- gear, talents and level.
local GEAR_CHANGES = {
  PLAYER_EQUIPMENT_CHANGED = "equipped gear changed",
  ACTIVE_TALENT_GROUP_CHANGED = "talents changed",
  PLAYER_TALENT_UPDATE = "talents changed",
  PLAYER_LEVEL_UP = "level changed",
}
Events.GEAR_CHANGES = GEAR_CHANGES

function Events.Dispatch(event, ...)
  if ns.db and ns.Book.SEEN_EVENTS[event] then pcall(ns.Book.OnSeenEvent) end
  if event == "ADDON_LOADED" then
    if ... == ns.NAME then ns.initDb() end
  elseif event == "PLAYER_LOGIN" then
    if not ns.db then ns.initDb() end
    ns.Dejunk.Listen(ns.Seller.NoteBagActivity)
    ns.Commands.ShowPendingNotice()
    -- Forever Leveling BiS loads first (OptionalDeps); register its change
    -- signals now rather than at the first soulbound check, which an earlier
    -- hold may never reach. Only while soulbound selling is on; retried later.
    pcall(ns.Soulbound.Listen)
    if ns.Settings then pcall(ns.Settings.Register) end
    -- A rank that dropped while the addon was not running.
    pcall(ns.Craft.NoteRanks)
    -- Recipes learned while the addon was not running.
    ns.Book.OnLogin()
  elseif not ns.db then
    return
  elseif event == "MERCHANT_SHOW" then
    if ns.Api.OnMerchantShow then ns.Api.OnMerchantShow() end
    pcall(ns.Soulbound.Listen)
    ns.Seller.OnMerchantShow()
    ns.Ui.OnMerchantShow()
    if ns.Settings then pcall(ns.Settings.Refresh) end
  elseif event == "MERCHANT_CLOSED" then
    ns.Seller.OnMerchantClosed()
    ns.Ui.OnMerchantClosed()
    if ns.Settings then pcall(ns.Settings.Refresh) end
  elseif event == "UI_ERROR_MESSAGE" then
    -- Modern clients pass (errorType, message); older ones pass (message).
    local a, b = ...
    ns.Seller.OnUIError(type(b) == "string" and b or a)
  elseif BAG_ACTIVITY[event] then
    ns.Seller.OnBagActivity()
    ns.Ui.OnBagActivity()
  elseif GEAR_CHANGES[event] then
    if event == "PLAYER_LEVEL_UP" then ns.Soulbound.NoteLevel((...)) end
    ns.Soulbound.OnChanged(GEAR_CHANGES[event])
    -- Gear can change a profession's rank modifier.
    ns.Commands.Watch(ns.Craft.NoteRanks)
  elseif ns.Craft.SCAN_EVENTS[event] then
    -- A scan or a stale mark can change what is protected: a shown review and
    -- a waiting confirmation must not outlive that.
    ns.Commands.Watch(ns.Craft.OnScanEvent, event)
  elseif ns.Craft.LEARN_EVENTS[event] then
    -- Marks are made in the event itself, so a learn can never wait behind
    -- a sale (the arguments say what was learned).
    ns.Commands.Watch(ns.Craft.OnLearnEvent, event, ...)
  elseif ns.Craft.SKILL_EVENTS[event] then
    ns.Commands.Watch(ns.Craft.NoteRanks)
  elseif ns.Api.INTERACTION_EVENTS[event] then
    ns.Api.OnInteractionEvent(event, ...)
  end
end

function Events.Register()
  if type(CreateFrame) ~= "function" then return nil end
  local frame = CreateFrame("Frame")
  local events = { "ADDON_LOADED", "PLAYER_LOGIN", "MERCHANT_SHOW", "MERCHANT_CLOSED", "UI_ERROR_MESSAGE" }
  for event in pairs(BAG_ACTIVITY) do events[#events + 1] = event end
  for _, set in ipairs({ ns.Craft.SCAN_EVENTS, ns.Craft.LEARN_EVENTS, ns.Craft.SKILL_EVENTS,
    ns.Book.SEEN_EVENTS, ns.Api.INTERACTION_EVENTS, GEAR_CHANGES }) do
    for event in pairs(set) do events[#events + 1] = event end
  end
  for _, event in ipairs(events) do
    -- Not every event exists on every client; registering an unknown one errors.
    pcall(frame.RegisterEvent, frame, event)
  end
  frame:SetScript("OnEvent", function(_, event, ...) Events.Dispatch(event, ...) end)
  Events.frame = frame
  return frame
end

SLASH_AUCTIONVENDORBRIDGE1 = "/avb"
SLASH_AUCTIONVENDORBRIDGE2 = "/auctionvendorbridge"
if type(SlashCmdList) == "table" then
  SlashCmdList.AUCTIONVENDORBRIDGE = function(input)
    if not ns.db then ns.initDb() end
    ns.Commands.Handle(input)
  end
end

Events.Register()

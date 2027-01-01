-- Merchant sessions, reviewed sale requests and sale runs.
--
-- A merchant session runs from MERCHANT_SHOW to MERCHANT_CLOSED. Each session
-- and each run has an ID; every delayed step checks that its IDs are still
-- current, so a step from a closed visit never sells anything.
--
-- Nothing sells without the owner (1.3.0 removed automatic selling):
--   1. a review lists the exact stacks that may sell in this batch (the
--      merchant window's preview, or `/avb sell` in chat), with their totals;
--   2. the owner asks to sell them; the list is re-planned and refused if any
--      reviewed stack, price, reason or the limit changed, or a new stack would
--      join it;
--   3. a Yes/No popup (or `/avb confirm`) confirms the reviewed stacks.
-- The owner may untick reviewed stacks: they stay in the bags. Unticking never
-- pulls another stack in from beyond the per-batch limit; a confirmation
-- covers only the ticked stacks, and any change to the ticks withdraws a
-- waiting confirmation.
--
-- Unticked items are remembered (1.18.0, Unticked.lua): from the next visit on,
-- every stack of that item ID starts unticked for that character, until the
-- owner ticks or includes it again. Within the visit, unticking a row is still
-- about one stack: the item's other ticked rows of that batch keep their ticks
-- (`ticked`). Every stack the owner had not seen ticked there starts unticked:
-- those beyond the batch, held ones, and any that turns up later (split,
-- merged, looted, moved). `/avb exclude <item>` unticks them all. Remembered
-- stacks are set aside before the limits, so they
-- never take a place in a batch; reviews list them in `plan.aside`. The keep
-- list is not touched.
--
-- Batches (1.13.0): the limits count one confirmed batch, not the visit. When
-- a run has ended, the owner may ask for a new review at the same merchant.
-- Nothing continues by itself: the new list is planned from the live bags and
-- needs its own Yes. Reviews and confirmations carry the batch they were made
-- for (`seq`), so one made before a run is never good after it. Stacks
-- excluded in an earlier batch stay excluded and no longer take a place in
-- the list. A sale whose result was still open when its run stopped blocks
-- new reviews until it settles (`unsettled`); if the item is still there, it
-- is excluded for the visit instead of being offered again.
--
-- A run then sells only those confirmed stacks via pipelined ticks:
--   a. first wait until the bags are quiet (no bag, lock, merchant or Dejunk
--      events for QUIET_SECONDS, longer with Dejunk loaded; no locked items;
--      every bag readable), or give up after MAX_WAIT;
--   b. re-plan from the live bags and keep only the confirmed stacks;
--   c. dispatch at most one confirmed stack every PACE_SECONDS, with at most
--      MAX_IN_FLIGHT stacks awaiting server confirmation at once, and only
--      when every bag slot outside this run's own in-flight sales is unlocked
--      (another addon's sale or move in flight pauses dispatch up to
--      LOCK_WAIT_SECONDS);
--   d. immediately before each UseContainerItem: the session is open, the
--      merchant frame is visible, nothing would turn the click into a trade,
--      mail, bank or spell target, sold + in-flight is below the per-batch
--      limit, the slot is not already in flight, still holds the same full
--      link and count, every rule still says "sell" (within the limit
--      confirmed, never a higher one), and the prices are exactly the ones
--      confirmed (vendor, AH and AH net per unit) with no larger sacrifice or
--      replacement loss: any price change since confirmation skips the stack.
--      A price from history also needs every scan day behind it unchanged;
--   e. every dispatched slot is tracked until it empties (including delayed
--      or out-of-order confirmations). A slot that still holds the item after
--      CONFIRM_TIMEOUT, holds something else, or any game error stops the run
--      at once and reports every still-in-flight stack as unconfirmed. Nothing
--      is ever retried by itself.
--
-- Tradeoff vs. waiting for each slot to empty before starting the next:
--   * 5 stacks dispatch in ~0.24 s and 10 stacks in ~0.54 s (on par with
--     Polestar and Dejunk), instead of ~3 s sequentially;
--   * up to MAX_IN_FLIGHT confirmed stacks may be in flight simultaneously if
--     the merchant closes, an async game error arrives, or the server stalls.
--     Every dispatched stack was still reviewed, confirmed, and individually
--     verified right before UseContainerItem, and every unconfirmed attempt is
--     logged and reported honestly.
--
-- Other sellers (Polestar's grey sales and repairs, Dejunk) run on their own
-- and have no public "busy" signal. The quiet-bags wait and the locked-item
-- gate lower the chance of overlapping them; they cannot rule it out. The
-- per-slot checks still stop a shifted or emptied slot from selling.

local _, ns = ...

local Seller = {}
ns.Seller = Seller

local Api = ns.Api

Seller.START_DELAY = 0.5
Seller.QUIET_SECONDS = 1.5
-- Longer while Dejunk is loaded: its runs pause up to ~0.4 s between batches.
Seller.DEJUNK_QUIET_SECONDS = 2.5
Seller.MAX_WAIT_SECONDS = 15
Seller.POLL_SECONDS = 0.25
Seller.CONFIRM_TIMEOUT = 3
-- Pipelined pace between confirmed stack dispatches and max concurrent
-- unconfirmed sales in flight at once.
Seller.PACE_SECONDS = 0.06
Seller.MAX_IN_FLIGHT = 6
Seller.LOCK_POLL_SECONDS = 0.1
Seller.LOCK_WAIT_SECONDS = 5
Seller.LOG_SIZE = 50

-- `seq` counts the runs started and `batches` those that sent a sale.
local session = { id = 0, open = false, sold = 0, seq = 0, batches = 0 }
-- Stacks unticked this visit: { key, pos, link, count } each. A visit's own
-- record: what lasts is in Unticked.lua. `carried`: from
-- an earlier batch, so it takes no place in the list. `unconfirmed`: added
-- because its sale was not confirmed; `watch`: its slot has held it since.
local unticked = {}
-- This visit's ticked stacks of remembered items: slot key -> item. A tick is
-- for that stack only and ends when it leaves its slot or changes (pruneTicks).
local ticked = {}
-- Ticked manual weapon rows: slot key -> what its row showed (snapshot). Set
-- only by a click on that very row; never saved, and never set by Include all
-- or a chat command. Ends with any bag, gear or settings change, a Refresh, a
-- started batch, or when the weapon has no place in the batch (BuildReview).
local weaponTicks = {}
-- Item IDs unticked this visit. They hold like remembered ones, also when they
-- could not be saved.
local visitHeld = {}
-- Item IDs first remembered this visit: Include all may forget them unasked.
local newlyRemembered = {}
-- What Include all last asked, so a Yes only ever answers that very question.
local asked = nil
-- Sales whose result was open when their run stopped: { key, pos, bag, slot,
-- link, count, deadline, session } each. Outlives the visit.
local unsettled = {}
-- Since login or reload: sale calls made, and stacks confirmed sold.
local sentTotal, soldTotal = 0, 0
local run = nil
local runCounter = 0
local lastActivity = 0

Seller.log = {}

local function addLog(outcome, link, count, reason)
  local log = Seller.log
  log[#log + 1] = { outcome = outcome, link = link, count = count, reason = reason }
  while #log > Seller.LOG_SIZE do table.remove(log, 1) end
end

local function slotKey(item)
  return item.bag .. ":" .. item.slot .. ":" .. item.count .. ":" .. item.link
end

local function slotPos(item)
  return item.bag .. ":" .. item.slot
end

-- Returns true if any slot outside this run's own in-flight sales is locked,
-- nil if any bag or slot cannot be read, or false when every other slot is
-- unlocked.
local function anyOtherSlotLocked(r)
  local locked, unknown = false, false
  local unreadableBags = Api.EachSlot(function(bag, slot)
    if r.inFlight[bag .. ":" .. slot] then return end
    local item = Api.ReadSlot(bag, slot)
    if item == nil then
      unknown = true
    elseif item and item.locked then
      locked = true
    end
  end)
  if locked then return true end
  if unknown or unreadableBags > 0 then return nil end
  return false
end

local function removeInFlight(r, pos)
  if not r.inFlight[pos] then return end
  r.inFlight[pos] = nil
  r.inFlightCount = r.inFlightCount - 1
  for i = #r.inFlightOrder, 1, -1 do
    if r.inFlightOrder[i] == pos then
      table.remove(r.inFlightOrder, i)
      break
    end
  end
end

local function noteUnsettled(r, pending)
  local entry = pending.entry
  unsettled[#unsettled + 1] = { key = slotKey(entry), pos = pending.pos, bag = entry.bag, slot = entry.slot,
    link = entry.link, count = entry.count, deadline = pending.deadline, session = r.session }
end

-- A slot emptied after its run had stopped: the sale most likely went through.
local function noteLateSale(u)
  soldTotal = soldTotal + 1
  if u.session == session.id then session.sold = session.sold + 1 end
  addLog("settled", u.link, u.count, "left the bag after the run stopped (sold, or moved)")
end

-- Settles the sales left open by stopped runs. Returns how many are still
-- open: their slot is locked or unreadable, or their time is not up yet.
local function settle()
  for i = #unsettled, 1, -1 do
    local u = unsettled[i]
    local current = Api.ReadSlot(u.bag, u.slot)
    if current == false then
      table.remove(unsettled, i)
      noteLateSale(u)
    elseif current and not current.locked and Api.Now() >= u.deadline then
      table.remove(unsettled, i)
      -- Not offered again this visit unless the owner includes it.
      if u.session == session.id then
        unticked[#unticked + 1] = { key = u.key, pos = u.pos, bag = u.bag, slot = u.slot, link = u.link,
          count = u.count, session = u.session, carried = true, unconfirmed = true, watch = true }
      end
    end
  end
  for i = #unticked, 1, -1 do
    local u = unticked[i]
    if u.watch then
      local current = Api.ReadSlot(u.bag, u.slot)
      if current == false then
        table.remove(unticked, i)
        noteLateSale(u)
      elseif current and (current.link ~= u.link or current.count ~= u.count) then
        u.watch = false
      end
    end
  end
  return #unsettled
end

-- What the owner confirmed for one stack: its prices and losses as shown, or
-- for soulbound gear its vendor price and the whole gear comparison (provider
-- version, spec lines, gains, the equipped links compared and their scores).
local function snapshot(v)
  if v.soulbound then
    return { soulbound = true, unitVendor = v.unitVendor, comparison = v.comparison, manualWeapon = v.manualWeapon }
  end
  return { unitVendor = v.unitVendor, unitAuction = v.unitAuction, unitNet = v.unitNet, delta = v.delta,
    materialLoss = v.materialLoss, replacementLoss = v.replacementLoss, priceKey = v.priceKey,
    priceAge = v.priceAge, historyId = v.historyId }
end

-- Returns nil when the live verdict sells at the confirmed amounts, or a reason.
local function priceMismatch(snap, v)
  if type(snap) ~= "table" then return "not confirmed" end
  if snap.soulbound or v.soulbound then
    if not (snap.soulbound and v.soulbound) then return "its soulbound state changed since you confirmed it" end
    if type(snap.unitVendor) ~= "number" or v.unitVendor ~= snap.unitVendor then
      return "price changed since you confirmed it; review again"
    end
    if snap.manualWeapon ~= v.manualWeapon or type(snap.comparison) ~= "string" or v.comparison ~= snap.comparison then
      return "the gear comparison changed since you confirmed it (equipped gear, spec, scores); review again"
    end
    return nil
  end
  if v.historyId ~= snap.historyId then
    return (v.historyId and snap.historyId) and "its price history changed since you confirmed it; review again"
      or "its price now comes from a different source (latest quote or history); review again"
  end
  for _, key in ipairs({ "unitVendor", "unitAuction", "unitNet" }) do
    if type(snap[key]) ~= "number" or v[key] ~= snap[key] then
      return "price changed since you confirmed it; review again"
    end
  end
  if (v.priceAge or 0) > (snap.priceAge or 0) then
    return "its price is older than you confirmed; review again"
  end
  if type(snap.delta) ~= "number" or type(v.delta) ~= "number" or v.delta > snap.delta then
    return "it would give up more AH net than you confirmed"
  end
  if snap.materialLoss ~= nil or v.materialLoss ~= nil then
    if type(snap.materialLoss) ~= "number" or type(v.materialLoss) ~= "number"
      or v.materialLoss > snap.materialLoss then
      return "its crafting-material tier or replacement loss changed since you confirmed it"
    end
  end
  if snap.replacementLoss ~= nil or v.replacementLoss ~= nil then
    if type(snap.replacementLoss) ~= "number" or type(v.replacementLoss) ~= "number"
      or v.replacementLoss > snap.replacementLoss then
      return "its recipe buy-back loss changed since you confirmed it"
    end
  end
  if snap.priceKey ~= v.priceKey then return "its Auctionator price key changed since you confirmed it" end
  return nil
end

local function weaponApproved(snap, v)
  return v.manualWeapon == true and type(snap) == "table" and snap.manualWeapon == true
    and priceMismatch(snap, v) == nil
end

--- Ends every manual weapon tick, and a confirmation that may include one.
function Seller.ClearWeaponReview()
  if next(weaponTicks) == nil then return end
  weaponTicks = {}
  Seller.InvalidateConfirmation("bags, gear, settings or ticks changed after a weapon was ticked")
end

function Seller.IsMerchantOpen()
  return session.open
end

function Seller.IsBusy()
  return run ~= nil
end

function Seller.SessionId()
  return session.id
end

function Seller.SoldThisVisit()
  return session.sold
end

--- Soulbound items the running batch has sold (0 when none runs).
function Seller.SoulboundSoldThisBatch()
  return run and run.soldSoulbound or 0
end

--- Whether a batch was sent at this still-open merchant, so the next review
--- is for a further one.
function Seller.IsNextBatch()
  return session.open and session.batches > 0
end

--- The buyback warning, one short line per fact, once AVB has sent any sale
--- since login or reload; an empty list before that. Buyback is shared by
--- every vendor, so a new merchant visit does not end the warning.
function Seller.BuybackLines()
  if sentTotal == 0 then return {} end
  return {
    soldTotal > 0 and ("AVB sold since login/reload: " .. ns.count(soldTotal, "stack"))
      or "Earlier AVB sales were not confirmed",
    ("Buyback: only %d, all vendors/addons/manual"):format(ns.BUYBACK_SLOTS),
    "Older items may be pushed out for good",
  }
end

--- How the estimated AH net given up reads for `count` stacks of which
--- `soulbound` are soulbound (they have no auction value, so they never count
--- as a loss, not even as 0c).
function Seller.LossText(sacrificed, count, soulbound)
  soulbound = soulbound or 0
  if soulbound > 0 and soulbound >= count then
    return "no auction value given up (soulbound items: vendor price only)"
  end
  local text = "estimated AH net given up " .. ns.formatMoney(sacrificed or 0)
  if soulbound > 0 then text = text .. " on unbound items" end
  return text
end

--- The same as one "label: value" line for the confirmation and the window.
function Seller.LossLine(sacrificed, count, soulbound)
  soulbound = soulbound or 0
  if soulbound > 0 and soulbound >= count then return "No AH value given up (soulbound only)" end
  return "Est. AH net given up: " .. ns.formatMoney(sacrificed or 0) .. (soulbound > 0 and " (unbound only)" or "")
end

local function soulboundIn(list)
  local n = 0
  for _, v in ipairs(list) do if v.soulbound then n = n + 1 end end
  return n
end

--- Records bag activity: another addon may be moving or selling.
function Seller.NoteBagActivity()
  lastActivity = Api.Now()
end

-- ============================================================================
-- Run control
-- ============================================================================

local function isCurrent(r)
  return run ~= nil and run == r and r.session == session.id and session.open
end

-- Polls until the bags are quiet, then calls `onQuiet()`. Calls
-- `onGiveUp(reason)` after MAX_WAIT_SECONDS or without a timer API, and stops
-- silently once `isValid()` is false.
local function whenQuiet(isValid, onQuiet, onGiveUp)
  local startedAt = Api.Now()
  local function poll()
    if not isValid() then return end
    local now = Api.Now()
    local quiet = ns.Dejunk.IsLoaded() and Seller.DEJUNK_QUIET_SECONDS or Seller.QUIET_SECONDS
    if now - lastActivity >= quiet and Api.AnySlotLocked() == false then return onQuiet() end
    if now - startedAt >= Seller.MAX_WAIT_SECONDS then
      return onGiveUp("the bags did not settle (another addon may be selling, or a bag could not be read)")
    end
    if not Api.After(Seller.POLL_SECONDS, poll) then onGiveUp("the timer API is unavailable") end
  end
  poll()
end

local function schedule(r, seconds, fn)
  if not Api.After(seconds, function() if isCurrent(r) then fn() end end) then
    Seller.Stop("the timer API is unavailable")
  end
end

-- The settings page locks its controls while a run is active.
local function refreshSettingsPage()
  if ns.Settings and ns.Settings.Refresh then pcall(ns.Settings.Refresh) end
end

-- After a batch finished normally at a still-open merchant: once the bags are
-- quiet, one chat line when more could be reviewed. It only informs.
local function hintNextBatch()
  local id, seq = session.id, session.seq
  local function valid()
    return session.open and session.id == id and session.seq == seq and not run and ns.db.mode == "preview"
  end
  whenQuiet(valid, function()
    local review = Seller.BuildReview()
    if not review or #review.rows == 0 or Seller.HasPendingConfirmation() then return end
    ns.print(("%s still ready - %s. Click AVB: Next batch (or /avb next) to review."):format(
      ns.count(#review.plan.sell, "stack"), ns.formatMoney(review.plan.total)))
  end, function() end)
end

--- Ends the current run and prints what it did. `reason` explains an early stop.
function Seller.Stop(reason)
  local r = run
  if not r then return end
  run = nil
  if r.dispatched > 0 and r.session == session.id then
    session.batches = session.batches + 1
    -- This batch's exclusions hold for the rest of the visit, without taking
    -- places in the next lists.
    for _, u in ipairs(unticked) do u.carried = true end
  end
  refreshSettingsPage()
  local parts = {}
  if r.sold > 0 then
    parts[#parts + 1] = ("Sold %s for %s."):format(ns.count(r.sold, "stack"), ns.formatMoney(r.value))
  elseif r.selling then
    parts[#parts + 1] = "No sales confirmed."
  end
  if reason then
    parts[#parts + 1] = "Stopped: " .. reason .. "."
    addLog("stopped", nil, nil, reason)
  end
  for _, pos in ipairs(r.inFlightOrder) do
    local pending = r.inFlight[pos]
    if pending then
      local link = pending.entry.link
      parts[#parts + 1] = ("The sale of %s was not confirmed; check the buyback tab."):format(link)
      addLog("unconfirmed", link, pending.entry.count, "run stopped while the sale was pending")
      noteUnsettled(r, pending)
    end
  end
  if #parts > 0 then ns.print(table.concat(parts, " ")) end
  if ns.Ui and ns.Ui.OnRunEnded then pcall(ns.Ui.OnRunEnded) end
  if not reason and r.sold > 0 then hintNextBatch() end
end

-- Ends the ticks of stacks that sold, moved or changed, so that another stack
-- arriving in the same slot never inherits one. An unreadable slot proves
-- nothing.
local function pruneTicks()
  for key, item in pairs(ticked) do
    local current = Api.ReadSlot(item.bag, item.slot)
    if current == false or current and slotKey(current) ~= key then ticked[key] = nil end
  end
end

-- Whether the stack's item is remembered as unticked and the owner has not
-- ticked this very stack during the visit.
local function remembered(item)
  return (visitHeld[item.itemID] or ns.Unticked.Holds(item.itemID)) and not ticked[slotKey(item)]
end

-- Whether a live slot is unticked (a backstop for the run; a confirmation
-- never includes an unticked stack).
local function untickedSlot(item)
  if remembered(item) then return true end
  local key, pos = slotKey(item), slotPos(item)
  for _, u in ipairs(unticked) do
    if u.key == key or u.pos == pos then return true end
  end
  return false
end

--- Why a manual weapon cannot be ticked: "remembered" (its item is saved as
--- unticked), "this visit", or nil. A click on its row never clears either.
function Seller.WeaponExcluded(item)
  if ns.Unticked.Holds(item.itemID) then return "remembered" end
  if visitHeld[item.itemID] or untickedSlot(item) then return "this visit" end
end

--- How many unticked manual weapons of a plan may still be ticked.
function Seller.OpenWeapons(plan)
  local n = 0
  for _, v in ipairs(plan.manualWeapons or {}) do
    if not Seller.WeaponExcluded(v.item) then n = n + 1 end
  end
  return n
end

-- Returns `nil` when the sale may go ahead, or ("fatal" | "skip", reason).
local function checkBeforeSale(r, entry)
  if not isCurrent(r) then return "fatal", "the merchant closed" end
  if not Api.MerchantVisible() then return "fatal", "the merchant window is not visible" end
  local blocking = Api.BlockingState()
  if blocking then return "fatal", blocking end
  if r.sold + r.inFlightCount >= ns.db.maxSalesPerVisit then return "fatal", "reached the per-batch limit" end
  if r.inFlight[slotPos(entry)] then return "skip", "slot already in flight" end

  local current, readError = Api.ReadSlot(entry.bag, entry.slot)
  if current == nil then return "skip", readError or "slot unreadable" end
  if current == false then return "skip", "slot is now empty" end
  if current.itemID ~= entry.itemID or current.link ~= entry.link or current.count ~= entry.count then
    return "skip", "slot changed"
  end
  if untickedSlot(current) then return "skip", "you unticked it" end
  local v = ns.Rules.Evaluate(current, { limitCap = r.limitCap })
  local snap = r.allowed[slotKey(current)]
  -- The rules hold a manual weapon; the comparison with what was confirmed
  -- (priceMismatch, below) passes it only when it was ticked as one.
  if v.action ~= "sell" and not v.manualWeapon then return "skip", ns.Rules.Label(v) end
  if v.soulbound then
    local busy = r.soldSoulbound
    for _, pending in pairs(r.inFlight) do
      if pending.verdict.soulbound then busy = busy + 1 end
    end
    if busy >= ns.db.soulboundPerVisit then return "skip", "the soulbound per-batch limit is reached" end
  end
  local mismatch = priceMismatch(snap, v)
  if mismatch then return "skip", mismatch end
  return nil, v
end

local sellNext

-- Schedules the next pipelined dispatch after PACE_SECONDS, waiting for every
-- bag slot outside this run's own in-flight sales to unlock before firing.
local function scheduleDispatch(r)
  if r.dispatchPending or r.inFlightCount >= Seller.MAX_IN_FLIGHT then return end
  if #r.queue == 0 then
    if r.inFlightCount == 0 then return Seller.Stop() end
    return
  end
  r.dispatchPending = true
  local waitFrom
  local function gate()
    if r.inFlightCount >= Seller.MAX_IN_FLIGHT then
      r.dispatchPending = false
      return
    end
    waitFrom = waitFrom or Api.Now()
    local locked = anyOtherSlotLocked(r)
    if locked == false then return sellNext(r) end
    if Api.Now() - waitFrom >= Seller.LOCK_WAIT_SECONDS then
      r.dispatchPending = false
      return Seller.Stop(locked == nil and "a bag could not be read" or
        "an item in the bags stayed locked (another addon may be selling or moving items)")
    end
    schedule(r, Seller.LOCK_POLL_SECONDS, gate)
  end
  schedule(r, Seller.PACE_SECONDS, gate)
end

local function confirmPending(r)
  if not isCurrent(r) or r.inFlightCount == 0 then return end
  local positions = {}
  for i = 1, #r.inFlightOrder do positions[i] = r.inFlightOrder[i] end

  -- Pass 1: settle every slot that already emptied before handling any swap or
  -- timeout on another in-flight slot, so confirmed sales are never misreported
  -- as unconfirmed when an earlier slot fails on the same tick.
  local remaining = {}
  for _, pos in ipairs(positions) do
    if not isCurrent(r) then return end
    local pending = r.inFlight[pos]
    if pending then
      local entry = pending.entry
      local current = Api.ReadSlot(entry.bag, entry.slot)
      if current == false then
        removeInFlight(r, pos)
        r.sold = r.sold + 1
        session.sold = session.sold + 1
        soldTotal = soldTotal + 1
        if pending.verdict.soulbound then r.soldSoulbound = r.soldSoulbound + 1 end
        local value = pending.verdict.unitVendor * entry.count
        r.value = r.value + value
        ticked[slotKey(entry)] = nil
        addLog("sold", entry.link, entry.count, pending.verdict.detail)
        -- One summary line at the end of the run; per-stack lines only with
        -- /avb verbose on (every sale is in /avb log either way).
        ns.debug(("Sold %s x%d for %s (%s)."):format(entry.link, entry.count, ns.formatMoney(value),
          pending.verdict.detail or ""))
      else
        remaining[#remaining + 1] = { pos = pos, pending = pending, current = current }
      end
    end
  end

  -- Pass 2: check non-empty in-flight slots for swaps or confirmation timeouts.
  for _, item in ipairs(remaining) do
    if not isCurrent(r) then return end
    local pos, pending, current = item.pos, item.pending, item.current
    if r.inFlight[pos] == pending then
      local entry = pending.entry
      if current and (current.link ~= entry.link or current.count ~= entry.count) then
        removeInFlight(r, pos)
        addLog("uncertain", entry.link, entry.count, "slot changed during the sale")
        noteUnsettled(r, pending)
        return Seller.Stop("the slot changed during a sale, so the result is uncertain")
      end
      if Api.Now() >= pending.deadline then
        removeInFlight(r, pos)
        addLog("unconfirmed", entry.link, entry.count, "still in bags")
        noteUnsettled(r, pending)
        return Seller.Stop(("the sale of %s was not confirmed"):format(entry.link))
      end
    end
  end

  if not isCurrent(r) then return end
  if r.inFlightCount == 0 then
    if #r.queue == 0 then return Seller.Stop() end
    return scheduleDispatch(r)
  end

  if #r.queue > 0 and r.inFlightCount < Seller.MAX_IN_FLIGHT then
    scheduleDispatch(r)
  end

  if not r.polling then
    r.polling = true
    schedule(r, Seller.POLL_SECONDS, function()
      r.polling = false
      confirmPending(r)
    end)
  end
end

sellNext = function(r)
  r.dispatchPending = false
  if not isCurrent(r) or r.inFlightCount >= Seller.MAX_IN_FLIGHT then return end

  local entry = table.remove(r.queue, 1)
  if not entry then
    if r.inFlightCount == 0 then return Seller.Stop() end
    return
  end

  local problem, result = checkBeforeSale(r, entry)
  if problem == "fatal" then return Seller.Stop(result) end
  if problem == "skip" then
    addLog("skipped", entry.link, entry.count, result)
    ns.debug(("Skipped %s: %s"):format(entry.link, result))
    return sellNext(r)
  end

  local pos = slotPos(entry)
  local pending = { pos = pos, entry = entry, verdict = result, deadline = Api.Now() + Seller.CONFIRM_TIMEOUT }
  r.inFlight[pos] = pending
  r.inFlightOrder[#r.inFlightOrder + 1] = pos
  r.inFlightCount = r.inFlightCount + 1
  r.dispatched = r.dispatched + 1
  sentTotal = sentTotal + 1

  if not Api.UseSlot(entry.bag, entry.slot) then
    removeInFlight(r, pos)
    noteUnsettled(r, pending)
    addLog("failed", entry.link, entry.count, "UseContainerItem failed")
    return Seller.Stop("the game refused the sale call")
  end
  -- A game error raised during the call may already have stopped the run.
  if run ~= r then return end
  confirmPending(r)
  if run ~= r then return end
  if #r.queue > 0 and r.inFlightCount < Seller.MAX_IN_FLIGHT then
    scheduleDispatch(r)
  end
end

local function beginSelling(r)
  -- The per-stack limit is fixed at its value now (and never above the
  -- confirmation's): every later check uses min(this, current), so money
  -- earned by the run's own sales cannot let it sell more.
  local start = ns.Threshold.Effective(r.limitCap)
  r.limitCap = start and start.copper or r.limitCap
  -- Only confirmed stacks count towards the soulbound cap here: an excluded or
  -- new one must not take a confirmed one's place.
  local plan = ns.Rules.Plan({ limitCap = r.limitCap, weaponApproved = function(v)
    return weaponApproved(r.allowed[slotKey(v.item)], v)
  end, setAside = function(sell)
    local aside = {}
    for _, v in ipairs(sell) do aside[v] = r.allowed[slotKey(v.item)] == nil end
    return aside
  end })
  r.selling = true
  r.queue = {}
  for _, v in ipairs(plan.sell) do
    if r.allowed[slotKey(v.item)] then r.queue[#r.queue + 1] = v.item end
  end
  if #r.queue == 0 then return Seller.Stop("nothing confirmed is still sellable") end
  sellNext(r)
end

--- Starts a run limited to the confirmed stacks (`allowed`: slot key ->
--- confirmed prices and losses) and to the per-stack limit shown when they
--- were confirmed.
function Seller.StartRun(allowed, limitCap)
  if run then
    ns.print("Already selling.")
    return false
  end
  if not session.open then
    ns.print("Open a merchant first.")
    return false
  end
  if type(allowed) ~= "table" or next(allowed) == nil then
    ns.print("Nothing was confirmed.")
    return false
  end
  weaponTicks = {}
  runCounter = runCounter + 1
  session.seq = session.seq + 1 -- every review made before this run is over
  run = {
    id = runCounter,
    session = session.id,
    allowed = allowed,
    limitCap = limitCap,
    sold = 0,
    soldSoulbound = 0,
    dispatched = 0,
    value = 0,
    startedAt = Api.Now(),
    queue = {},
    inFlight = {},
    inFlightOrder = {},
    inFlightCount = 0,
    dispatchPending = false,
    polling = false,
  }
  local r = run
  refreshSettingsPage()
  whenQuiet(function() return isCurrent(r) end, function() beginSelling(r) end,
    function(why) Seller.Stop(why .. "; nothing was sold") end)
  return true
end

-- ============================================================================
-- Reviews
-- ============================================================================

-- Whether unticked entry `u` covers row `v`: the same exact stack; the same
-- bag slot (whatever it holds now, so a changed slot stays unticked); or a
-- stack with the same link and count while the unticked stack itself is no
-- longer listed (it moved). Errs towards keeping stacks unticked.
local function covers(u, v, listed)
  local item = v.item
  if u.key == slotKey(item) or u.pos == slotPos(item) then return true end
  return not listed[u.key] and u.link == item.link and u.count == item.count
end

-- Slot keys of every stack in the given lists of verdicts.
local function keysOf(...)
  local listed = {}
  for _, list in ipairs({ ... }) do
    for _, v in ipairs(list) do listed[slotKey(v.item)] = true end
  end
  return listed
end

local function listedKeys(review)
  return keysOf(review.plan.sell, review.plan.aside)
end

-- Which sellable stacks are set aside from a review (Rules.Plan's setAside):
-- those an earlier batch's exclusions cover, and those of remembered items.
-- A stack unticked in this batch keeps its place in the list instead.
local function setAside(sell)
  local listed, aside = keysOf(sell), {}
  for _, v in ipairs(sell) do
    local inBatch = false
    for _, u in ipairs(unticked) do
      if covers(u, v, listed) then
        if u.carried then
          aside[v], v.unconfirmed = true, u.unconfirmed
          break
        end
        inBatch = true
      end
    end
    if not aside[v] and not inBatch and remembered(v.item) then aside[v] = true end
  end
  return aside
end

--- What would sell and what is held or set aside now, without a review.
--- `allowManual`: ticked manual weapons count as sellable.
function Seller.Plan(allowManual)
  pruneTicks()
  return ns.Rules.Plan({ setAside = setAside, weaponApproved = allowManual and function(v)
    return not Seller.WeaponExcluded(v.item) and weaponApproved(weaponTicks[slotKey(v.item)], v)
  end or nil })
end

--- Identifies one exact stack: its slot, count and link.
Seller.StackKey = slotKey

--- How many stacks stay excluded: this batch's, those of earlier batches and
--- those of remembered items.
function Seller.ExcludedCount(review)
  return (review.unselected or 0) + (review.asideCount or 0)
end

--- The ticked stacks judged on a quote that is not from the current scan day,
--- and the oldest of those: "3 stacks: AH price up to 7 scan days old".
function Seller.AgedLine(review)
  return ("%s: AH price %s%s old"):format(ns.count(review.agedCount, "stack"),
    review.agedCount > 1 and "up to " or "", ns.count(review.oldestAge, "scan day"))
end

--- The ticked stacks judged on price history, and the oldest of their latest
--- prices: "2 stacks: HISTORY estimate, up to 9d old".
function Seller.HistoryLine(review)
  return ("%s: HISTORY estimate, %s%dd old"):format(ns.count(review.historyCount, "stack"),
    review.historyCount > 1 and "up to " or "", review.oldestHistory)
end

--- The Yes/No confirmation: one short line per fact, and only the facts that
--- apply. Counts are stacks unless they say items; soulbound gear never
--- stacks, and recipes are counted as items.
function Seller.ConfirmText(review)
  local lines = {}
  local function add(text) lines[#lines + 1] = text end
  local stacks, items = review.selectedCount, review.itemCount or review.selectedCount
  add(("AVB: Sell %s%s for %s?"):format(ns.count(stacks, "stack"),
    items ~= stacks and (" (%d items)"):format(items) or "", ns.formatMoney(review.total)))
  add(Seller.LossLine(review.sacrificed, stacks, review.soulboundCount))
  if (review.agedCount or 0) > 0 then add(Seller.AgedLine(review)) end
  if (review.historyCount or 0) > 0 then add(Seller.HistoryLine(review)) end
  local soulbound, unusable = review.soulboundCount or 0, review.unusableCount or 0
  local future = review.futureCount or 0
  local effects, manual = review.effectsCount or 0, review.manualWeaponCount or 0
  if soulbound > unusable + future + manual then
    add(("%d soulbound: no upgrade vs equipped (FLBiS)"):format(soulbound - unusable - future - manual))
  end
  if manual > 0 then
    add(("%d MANUAL WEAPON, not a proven downgrade: %s"):format(manual, table.concat(review.manualWeaponLinks, ", ")))
  end
  if unusable > 0 then add(("%d soulbound: class can never use (unscored)"):format(unusable)) end
  if future > 0 then add(("%d not wearable yet: UNSCORED, maybe upgrade"):format(future)) end
  if (review.futureRareCount or 0) > 0 then
    add(("%d RARE, not wearable yet, UNSCORED"):format(review.futureRareCount))
  end
  if (review.laterCount or 0) > 0 then
    add(("%d UPGRADE once wearable (FLBiS blue arrow)"):format(review.laterCount))
  end
  if (review.sixtyCount or 0) > 0 then
    add(("%d UPGRADE at level 60 (FLBiS gold arrow)"):format(review.sixtyCount))
  end
  if effects > 0 then
    add(("%d %s EFFECTS (procs...) the score may miss"):format(effects, effects == 1 and "HAS" or "HAVE"))
  end
  if (review.enchantCount or 0) > 0 then
    add(("%d ENCHANTED: enchant/kit ignored and lost"):format(review.enchantCount))
  end
  local recipes = review.recipeItems or review.recipeCount or 0
  if recipes > 0 then
    add(("%s: rebuy loss %s"):format(ns.count(recipes, "recipe"), ns.formatMoney(review.replacementLoss)))
    add("Scan-day price: may not be on the AH now")
  end
  if (review.manaCount or 0) > 0 then
    add(("%s: restore mana only"):format(ns.count(review.manaCount, "mana potion stack")))
  end
  local excluded = Seller.ExcludedCount(review)
  if excluded > 0 then
    add(("%s excluded: %s in your bags"):format(ns.count(excluded, "stack"), excluded == 1 and "stays" or "stay"))
  end
  if (review.overflow or 0) > 0 then
    add(("%d more %s the next batch (limit %d)"):format(review.overflow,
      review.overflow == 1 and "waits for" or "wait for", ns.db.maxSalesPerVisit))
  end
  for _, line in ipairs(Seller.BuybackLines()) do add(line) end
  return table.concat(lines, "\n")
end

--- Applies the ticks to `review.rows` and recomputes the totals of
--- the ticked stacks. Rows never change: an unticked row stays listed, and no
--- stack beyond the per-batch limit takes its place.
function Seller.ApplySelection(review)
  local listed = listedKeys(review)
  review.total, review.sacrificed, review.selectedCount, review.soulboundCount = 0, 0, 0, 0
  review.effectsCount, review.unusableCount, review.recipeCount, review.replacementLoss = 0, 0, 0, 0
  review.itemCount, review.recipeItems, review.enchantCount, review.manaCount = 0, 0, 0, 0
  review.futureCount, review.agedCount, review.oldestAge = 0, 0, 0
  review.futureRareCount, review.laterCount, review.sixtyCount = 0, 0, 0
  review.historyCount, review.oldestHistory = 0, 0
  review.manualWeaponCount, review.manualWeaponLinks = 0, {}
  for _, v in ipairs(review.rows) do
    v.selected = not remembered(v.item) and (not v.manualWeapon or weaponApproved(weaponTicks[slotKey(v.item)], v))
    for _, u in ipairs(unticked) do
      if covers(u, v, listed) then v.selected = false; break end
    end
    if v.selected then
      review.selectedCount = review.selectedCount + 1
      review.itemCount = review.itemCount + v.item.count
      review.total = review.total + (v.unitVendor or 0) * v.item.count
      review.sacrificed = review.sacrificed + (v.delta or 0)
      if v.soulbound then review.soulboundCount = review.soulboundCount + 1 end
      if v.effects then review.effectsCount = review.effectsCount + 1 end
      if v.manaPotion then review.manaCount = review.manaCount + 1 end
      if v.enchant then review.enchantCount = review.enchantCount + 1 end
      if v.unusable then review.unusableCount = review.unusableCount + 1 end
      if v.manualWeapon then
        review.manualWeaponCount = review.manualWeaponCount + 1
        review.manualWeaponLinks[review.manualWeaponCount] = v.item.link
      end
      if v.future then
        review.futureCount = review.futureCount + 1
        if v.future.rare then review.futureRareCount = review.futureRareCount + 1 end
        if v.future.arrow == "later" then review.laterCount = review.laterCount + 1 end
        if v.future.arrow == "sixty" then review.sixtyCount = review.sixtyCount + 1 end
      end
      if v.history then
        review.historyCount = review.historyCount + 1
        review.oldestHistory = math.max(review.oldestHistory, v.priceAge)
      elseif (v.priceAge or 0) > 0 then
        review.agedCount = review.agedCount + 1
        review.oldestAge = math.max(review.oldestAge, v.priceAge)
      end
      if v.replacementLoss then
        review.recipeCount = review.recipeCount + 1
        review.recipeItems = review.recipeItems + v.item.count
        review.replacementLoss = review.replacementLoss + v.replacementLoss
      end
    end
  end
  review.unselected = #review.rows - review.selectedCount
  return review
end

-- Records an explicit exclusion for one exact stack (once). `carried`: it
-- keeps the standing of an exclusion from an earlier batch.
local function addUnticked(item, carried)
  local key = slotKey(item)
  for _, u in ipairs(unticked) do
    if u.key == key then
      u.watch, u.unconfirmed = nil, nil -- the owner's own choice from now on
      return
    end
  end
  unticked[#unticked + 1] = { key = key, pos = slotPos(item), link = item.link, count = item.count,
    carried = carried }
end

-- Calls `fn(item)` for every readable bag stack of the item ID. Returns
-- whether every slot could be read.
local function eachStackOf(itemID, fn)
  local complete = true
  local unreadable = Api.EachSlot(function(bag, slot)
    local item = Api.ReadSlot(bag, slot)
    if item == nil then complete = false elseif item and item.itemID == itemID then fn(item) end
  end)
  return complete and unreadable == 0
end

-- Whether an entry of this visit covers the stack.
local function coveredItem(item, listed)
  for _, u in ipairs(unticked) do
    if covers(u, { item = item }, listed) then return true end
  end
  return false
end

-- After ticks changed: forgets the item, unless a stack of it in the bags is
-- still unticked (held ones too, which no list shows) or a slot cannot be
-- read. Returns whether nothing is remembered any more.
local function forgetIfAllTicked(itemID, listed)
  if not visitHeld[itemID] and not ns.Unticked.Holds(itemID) then return true end
  local allTicked = true
  local complete = eachStackOf(itemID, function(item)
    if not ticked[slotKey(item)] or coveredItem(item, listed) then allTicked = false end
  end)
  if not (allTicked and complete and ns.Unticked.Clear(itemID)) then return false end
  visitHeld[itemID] = nil
  return true
end

-- Remembers an unticked item: every stack of it without a tick of its own is
-- unticked from now on. Returns whether it was saved.
local function remember(item)
  local id = item.itemID
  if not visitHeld[id] and not ns.Unticked.Holds(id) then newlyRemembered[id] = true end
  visitHeld[id] = true
  ticked[slotKey(item)] = nil
  return ns.Unticked.Add(item)
end

-- After an untick: takes what is set aside and what waits from a fresh plan,
-- because the item's stacks beyond the batch are set aside now. The rows stay
-- as they were drawn, so a sale is refused when they changed meanwhile.
local function syncAside(review)
  local fresh = Seller.BuildReview()
  if not fresh then return end
  review.plan, review.asideCount, review.overflow = fresh.plan, fresh.asideCount, fresh.overflow
end

Seller.NOT_SAVED = "Unticked for this visit only: AVB cannot tell which character this is."
Seller.STILL_REMEMBERED = "Ticked for this visit. The item stays remembered as unticked: another stack of it is "
  .. "unticked or held (/avb include <item> forgets it)."
Seller.TICK_NOT_SAVED = "Ticked for this visit only: AVB cannot tell which character this is."
Seller.TICK_LOST = "Ticked for this visit. Some saved unticked items could not be read: Include all starts "
  .. "over."
Seller.CANNOT_INCLUDE_ALL = "Include all changed nothing: AVB cannot tell which character this is, so it cannot "
  .. "clear the saved unticked items. A stack you tick yourself may sell on this visit."

-- Why ticks cannot change now, or nil.
local function tickProblem(review)
  if run then return "Already selling." end
  if not session.open or type(review) ~= "table" or review.session ~= session.id then
    return "The merchant visit ended."
  end
  if review.seq ~= session.seq then return "This list is from an earlier batch. Refresh it first." end
end

-- After any change of ticks: no earlier question or confirmation counts.
local function ticksChanged(review)
  asked = nil
  Seller.InvalidateConfirmation("the excluded stacks changed")
  if review then Seller.ApplySelection(review) end
end

--- Ticks or unticks one reviewed row (`v`, a row of `review` or one of its set
--- aside stacks). Unticking remembers the item, and only the item's other
--- ticked rows of this batch stay ticked; ticking its last unticked stack
--- forgets it. Withdraws a waiting confirmation and re-applies the ticks to
--- `review`; a stack ticked from `plan.aside` joins the next BuildReview.
--- Refused while selling or with no merchant open. Returns true and, when the
--- choice did not last as expected, a note.
function Seller.SetSelected(review, v, selected)
  local problem = tickProblem(review)
  if problem then return false, problem end
  local item, note = v.item, nil
  if v.manualWeapon then
    local inBatch, offered = false, false
    for _, row in ipairs(review.rows) do if row == v then inBatch = true end end
    for _, row in ipairs(review.plan.manualWeapons) do if row == v then offered = true end end
    if not (inBatch or offered) then return false, "Refresh before choosing this weapon." end
    local why = selected and Seller.WeaponExcluded(item)
    if why then
      return false, (why == "remembered" or visitHeld[item.itemID])
        and "You excluded this weapon. Type /avb include <item>, press Refresh, then tick it."
        or "Excluded for this visit. Reopen the merchant, or /avb include all, before you tick it."
    end
    if selected and not inBatch
      and (#review.rows >= review.limit or soulboundIn(review.rows) >= ns.db.soulboundPerVisit) then
      return false, "This batch is full. Tick this weapon in a later batch."
    end
    weaponTicks[slotKey(item)] = selected and snapshot(v) or nil
    ticksChanged(review)
    return true
  end
  if selected then
    -- An entry covering this row may also cover other stacks (its old slot,
    -- a moved stack, an identical twin). Before removing it, give every other
    -- stack it covers an explicit entry of its own, so ticking this row never
    -- silently ticks another one.
    local listed, kept, others = listedKeys(review), {}, {}
    local key = slotKey(item)
    for _, u in ipairs(unticked) do
      if covers(u, v, listed) then
        for _, list in ipairs({ review.plan.sell, review.plan.aside }) do
          for _, other in ipairs(list) do
            if slotKey(other.item) ~= key and covers(u, other, listed) then
              others[#others + 1] = { item = other.item, carried = u.carried }
            end
          end
        end
      else
        kept[#kept + 1] = u
      end
    end
    unticked = kept
    for _, other in ipairs(others) do addUnticked(other.item, other.carried) end
    ticked[key] = item
    if not forgetIfAllTicked(item.itemID, listed) then
      local lost = ns.Unticked.Lost()
      if lost and ns.Unticked.CanClearLost() then
        note = Seller.TICK_LOST
      elseif lost or not Api.CharacterKey() or not ns.Unticked.CanClear(item.itemID) then
        note = Seller.TICK_NOT_SAVED
      else
        note = Seller.STILL_REMEMBERED
      end
    end
  else
    -- Only rows the owner saw ticked keep their ticks.
    Seller.ApplySelection(review)
    for _, other in ipairs(review.rows) do
      if other.selected and other.item.itemID == item.itemID then ticked[slotKey(other.item)] = other.item end
    end
    if not remember(item) then note = Seller.NOT_SAVED end
    -- Recorded even when another entry already covers it, so ticking a
    -- different stack later never re-ticks this one.
    addUnticked(item)
    syncAside(review)
  end
  ticksChanged(review)
  return true, note
end

--- Unticks every stack of an item, also those beyond this batch and any that
--- turns up later (`/avb exclude <item>`). Returns how many stacks that newly
--- excludes and a note when it could not be saved; nil and a reason when ticks
--- cannot change; or nil when no stack of the item may sell.
function Seller.ExcludeItem(review, itemID)
  local problem = tickProblem(review)
  if problem then return nil, problem end
  Seller.ApplySelection(review)
  local found, changed = nil, 0
  for i, v in ipairs(review.plan.sell) do
    if v.item.itemID == itemID then
      found = v.item
      if i > #review.rows or v.selected then changed = changed + 1 end
      -- A weapon's own tick just ends (below): an entry would outlast
      -- `/avb include <item>`.
      if i <= #review.rows and not v.manualWeapon then addUnticked(v.item) end
    end
  end
  for _, v in ipairs(review.plan.aside) do
    if v.item.itemID == itemID then
      found = v.item
      -- A stack whose sale was not confirmed becomes the owner's own choice.
      if v.unconfirmed then
        addUnticked(v.item)
        changed = changed + 1
      end
    end
  end
  for _, v in ipairs(review.plan.manualWeapons) do
    if v.item.itemID == itemID then found, changed = v.item, changed + 1 end
  end
  if not found then return nil end
  weaponTicks = {}
  for key, item in pairs(ticked) do if item.itemID == itemID then ticked[key] = nil end end
  local saved = remember(found)
  syncAside(review)
  ticksChanged(review)
  return changed, not saved and Seller.NOT_SAVED or nil
end

-- Asks a question of Include all, unless `confirmed` answers that very one.
-- `ids`: the items it is about.
local function answered(confirmed, kind, ids)
  table.sort(ids)
  local question = kind .. ":" .. table.concat(ids, ",")
  if confirmed and asked == question then
    asked = nil
    return true
  end
  asked = question
  return false
end

-- Include all while saved data is damaged: only ends that state. Items whose
-- entries could be read stay unticked; forgetting them is a separate question.
local function startOver(confirmed)
  if not ns.Unticked.CanClearLost() then return nil, Seller.CANNOT_INCLUDE_ALL end
  local ids = {}
  for i, item in ipairs(ns.Unticked.List()) do ids[i] = item.id end
  local kept = #ids > 0 and (" %s that could be read %s unticked."):format(ns.count(#ids, "item"),
    #ids == 1 and "stays" or "stay") or ""
  if not answered(confirmed, "lost", ids) then
    return nil, ("Some saved unticked items could not be read. Starting over ticks every %sstack, those items "
      .. "too."):format(#ids > 0 and "other " or "") .. kept, #ids
  end
  if not ns.Unticked.ClearLost() then return nil, Seller.CANNOT_INCLUDE_ALL end
  ticksChanged()
  return 1, "Saved list started over." .. kept
end

--- Ticks every listed and set aside stack again and forgets their items.
--- Returns how many stacks were excluded and maybe a note. Nothing changes, and
--- nil and a text are returned, when
---   * it needs an answer first (a third value: how many items it is about).
---     Items unticked on earlier visits are forgotten, and damaged saved data
---     is started over, only when `confirmed` follows that same question;
---   * the saved items cannot be cleared for certain.
function Seller.TickAll(confirmed)
  local review, problem = Seller.BuildReview(false)
  if not review then return nil, problem end
  if ns.Unticked.Lost() then return startOver(confirmed) end
  local ids, older = {}, {}
  for _, list in ipairs({ review.plan.sell, review.plan.aside }) do
    for _, v in ipairs(list) do
      local id = v.item.itemID
      if remembered(v.item) and not newlyRemembered[id] and not ids[id] then older[#older + 1] = id end
      ids[id] = ids[id] or remembered(v.item) or newlyRemembered[id] or false
    end
  end
  for id, clear in pairs(ids) do
    if clear and not ns.Unticked.CanClear(id) then return nil, Seller.CANNOT_INCLUDE_ALL end
  end
  if #older > 0 and not answered(confirmed, "forget", older) then
    return nil, ("This ticks every stack and forgets %s you unticked on earlier visits."):format(
      ns.count(#older, "item")), #older
  end
  local n = math.max(#unticked, Seller.ExcludedCount(review))
  unticked = {}
  -- What this undoes is forgotten whatever else of the item is in the bags.
  for id, clear in pairs(ids) do
    if not clear then forgetIfAllTicked(id, {}) elseif ns.Unticked.Clear(id) then visitHeld[id] = nil end
  end
  if n > 0 then ticksChanged() end
  return n
end

--- Forgets an item for good, whatever stacks of it are in the bags (`/avb
--- include <item>`). Returns whether it was remembered, and whether it still is.
function Seller.Forget(itemID)
  if run then return false, true end
  local held = ns.Unticked.Holds(itemID)
  if not ns.Unticked.Clear(itemID) then return held, true end
  if held or visitHeld[itemID] then ticksChanged() end
  visitHeld[itemID] = nil
  return held, false
end

--- The stacks unticked this visit: { link, count, bag, slot, unconfirmed } each.
function Seller.Unticked()
  local out = {}
  for i, u in ipairs(unticked) do
    local bag, slot = u.pos:match("^(-?%d+):(%d+)$")
    out[i] = { link = u.link, count = u.count, bag = tonumber(bag), slot = tonumber(slot),
      unconfirmed = u.unconfirmed == true }
  end
  return out
end

--- Builds a review: the stacks that may sell in the next batch (the first
--- `limit` of the plan, best stack value first), which of them are ticked, and
--- the ticked stacks' totals. Always planned from the live bags. Returns nil
--- and a reason when no review can be made: no merchant, a run still going, or
--- an earlier run's sales not settled yet. Nothing is sold. With `allowManual`
--- false (chat and Include all) no manual weapon is in it, ticked or not.
function Seller.BuildReview(allowManual)
  if not session.open or not Api.MerchantVisible() then return nil, "Open a merchant first." end
  if run then return nil, "Already selling." end
  if settle() > 0 then return nil, "The last sales are still settling. Try again in a few seconds." end
  local limit = ns.db.maxSalesPerVisit
  local plan = Seller.Plan(allowManual ~= false)
  local review = { session = session.id, seq = session.seq, limit = limit, plan = plan, rows = {},
    asideCount = #plan.aside, limitCopper = plan.limit and plan.limit.copper or nil }
  for i = 1, math.min(#plan.sell, limit) do review.rows[i] = plan.sell[i] end
  if allowManual ~= false then
    -- A weapon's tick never waits for a later batch: one that changed or has no
    -- place in this batch is unticked, and the list is made again without it.
    local placed, dropped = keysOf(review.rows), false
    for key in pairs(weaponTicks) do
      if not placed[key] then weaponTicks[key], dropped = nil, true end
    end
    if dropped then return Seller.BuildReview(allowManual) end
  end
  for _, v in ipairs(plan.aside) do v.selected = false end
  review.overflow = #plan.sell - #review.rows
  return Seller.ApplySelection(review)
end

-- What makes two reviewed rows the same: the stack, its prices and the
-- reason (which carries the limit and the arithmetic shown to the owner).
local function sameRow(a, b)
  local x, y = a.item, b.item
  return x.bag == y.bag and x.slot == y.slot and x.itemID == y.itemID and x.link == y.link and x.count == y.count
    and a.unitVendor == b.unitVendor and a.unitAuction == b.unitAuction and a.unitNet == b.unitNet
    and a.historyId == b.historyId and a.detail == b.detail and a.selected == b.selected
    and a.soulbound == b.soulbound and a.manualWeapon == b.manualWeapon and a.comparison == b.comparison
end

--- True when `fresh` lists exactly the stacks `reviewed` showed, unchanged,
--- with the same stacks ticked, and no run started in between.
function Seller.SameReview(reviewed, fresh)
  if type(reviewed) ~= "table" or type(fresh) ~= "table" then return false end
  if reviewed.session ~= fresh.session or reviewed.seq ~= fresh.seq or reviewed.limit ~= fresh.limit
    or reviewed.asideCount ~= fresh.asideCount or reviewed.limitCopper ~= fresh.limitCopper
    or #reviewed.rows ~= #fresh.rows then
    return false
  end
  for i, row in ipairs(reviewed.rows) do
    if not sameRow(row, fresh.rows[i]) then return false end
  end
  return true
end

-- ============================================================================
-- Merchant visit
-- ============================================================================

function Seller.PrintPlan(plan, full)
  if plan.limit then
    ns.print("Per-stack limit now: " .. ns.Threshold.Describe(plan.limit) .. ".")
    ns.print("Outgrown material limit now: " .. ns.Threshold.DescribeMaterial(plan.limit) .. ".")
  else
    ns.print("Per-stack limit unavailable (" .. tostring(plan.limitProblem) .. "), so nothing can sell.")
  end
  if #plan.sell == 0 then
    ns.print("Nothing to sell.")
  else
    local items = 0
    for _, v in ipairs(plan.sell) do items = items + v.item.count end
    ns.print(("Would sell %s (%s) for %s."):format(ns.count(#plan.sell, "stack"), ns.count(items, "item"),
      ns.formatMoney(plan.total)))
    ns.print(Seller.LossLine(plan.sacrificed, #plan.sell, soulboundIn(plan.sell)))
    local limit = full and #plan.sell or math.min(#plan.sell, 5)
    for i = 1, limit do
      local v = plan.sell[i]
      ns.print(("  %s x%d - %s"):format(v.item.link, v.item.count, v.detail))
    end
    if limit < #plan.sell then ns.print(("  ...and %d more (/avb preview)"):format(#plan.sell - limit)) end
  end
  if full then
    for _, v in ipairs(plan.aside or {}) do
      ns.print(("  unticked %s x%d - would sell if you tick it (%s)"):format(v.item.link, v.item.count, v.detail))
    end
    for _, v in ipairs(plan.hold) do
      ns.print(("  held %s x%d - %s"):format(v.item.link, v.item.count, ns.Rules.Label(v)))
    end
    if plan.unreadable > 0 then ns.print(("  %d slot(s) could not be read."):format(plan.unreadable)) end
  end
  if plan.unreadableBags and plan.unreadableBags > 0 then
    ns.print(("  %d bag(s) could not be read and were skipped."):format(plan.unreadableBags))
  end
end

--- The short chat hint at a merchant: count and vendor value only. The AVB
--- window (and /avb sell) shows each stack, the AH net given up and asks to confirm.
function Seller.VisitHint(plan)
  local excluded = plan.aside and #plan.aside or 0
  return ("%s ready - %s%s. Click AVB to review."):format(ns.count(#plan.sell, "stack"), ns.formatMoney(plan.total),
    excluded > 0 and (" (%d excluded)"):format(excluded) or "")
end

-- Once the bags settle after a merchant opens: a one-line hint, never a sale.
local function onVisitSettled()
  if ns.db.mode ~= "preview" then return end
  local plan = Seller.Plan()
  if #plan.sell == 0 then
    local weapons = Seller.OpenWeapons(plan)
    if weapons > 0 then ns.print(ns.count(weapons, "weapon") .. " to review yourself (unticked). Click AVB.") end
    return
  end
  ns.print(Seller.VisitHint(plan))
  local soulbound = soulboundIn(plan.sell)
  if soulbound == 0 then
    ns.debug(("Giving up %s of estimated AH net in total (/avb preview for details)."):format(
      ns.formatMoney(plan.sacrificed)))
  else
    local loss = Seller.LossText(plan.sacrificed, #plan.sell, soulbound)
    ns.debug(loss:sub(1, 1):upper() .. loss:sub(2) .. " (/avb preview for details).")
  end
end

local function onVisitReady(id)
  local function valid() return id == session.id and session.open end
  if not valid() or ns.db.mode ~= "preview" then return end
  whenQuiet(valid, function() onVisitSettled() end, function(why)
    ns.print("Merchant visit: " .. why .. ", so nothing was previewed.")
  end)
end

local POPUP = "AUCTIONVENDORBRIDGE_CONFIRM_SALE"
local pendingConfirmation = nil
local confirmationCounter = 0

local function hidePopup()
  if type(StaticPopup_Hide) == "function" then pcall(StaticPopup_Hide, POPUP) end
end

-- What only this visit knows about ticks; remembered items stay saved.
local function resetTicks()
  unticked, ticked, visitHeld, newlyRemembered, asked = {}, {}, {}, {}, nil
  weaponTicks = {}
end

function Seller.OnMerchantShow()
  if run then Seller.Stop("a new merchant visit started") end
  resetTicks()
  -- A confirmation from an earlier visit stays refused by its session ID.
  hidePopup()
  session.id = session.id + 1
  session.open = true
  session.sold, session.batches = 0, 0
  Seller.NoteBagActivity()
  local id = session.id
  if ns.db.mode == "preview" and not Api.After(Seller.START_DELAY, function() onVisitReady(id) end) then
    ns.print("The timer API is unavailable, so merchant visits are not previewed.")
  end
end

function Seller.OnMerchantClosed()
  local wasOpen = session.open
  session.open = false
  session.id = session.id + 1
  pendingConfirmation = nil
  resetTicks()
  hidePopup()
  if run then Seller.Stop("the merchant closed") end
  return wasOpen
end

function Seller.OnUIError(message)
  if run then
    Seller.Stop("the game reported an error: " .. tostring(message))
  end
end

function Seller.OnBagActivity()
  Seller.ClearWeaponReview()
  Seller.NoteBagActivity()
  settle()
  pruneTicks()
  if run and run.inFlightCount > 0 then confirmPending(run) end
end

-- ============================================================================
-- Confirmation
-- ============================================================================

--- Confirms a sale prepared by `RequestManualSale`. The confirmation belongs
--- to the merchant visit and the batch it was made for. A popup passes the token it was shown
--- with, so an old popup cannot confirm a newer request; `/avb confirm` passes
--- "chat" and confirms the latest request.
function Seller.ConfirmManualSale(token)
  local confirmation = pendingConfirmation
  if not confirmation then
    ns.print("Nothing is waiting for confirmation. Use /avb sell first.")
    return false
  end
  if token ~= "chat" and token ~= confirmation.token then
    ns.print("That confirmation is out of date. Use /avb sell again.")
    return false
  end
  pendingConfirmation = nil
  if confirmation.session ~= session.id or not session.open then
    ns.print("The merchant visit ended, so nothing was sold.")
    return false
  end
  if confirmation.seq ~= session.seq then
    ns.print("That confirmation was for an earlier batch, so nothing was sold. Review again.")
    return false
  end
  return Seller.StartRun(confirmation.allowed, confirmation.limitCap)
end

--- How many stacks a waiting confirmation would allow to sell (0 when none waits).
function Seller.PendingStackCount()
  local n = 0
  if pendingConfirmation then
    for _ in pairs(pendingConfirmation.allowed) do n = n + 1 end
  end
  return n
end

--- Whether a sale confirmation is waiting for Yes/No.
function Seller.HasPendingConfirmation()
  return pendingConfirmation ~= nil
end

--- Withdraws a waiting confirmation (settings changed since it was reviewed).
--- Returns true when one was withdrawn.
function Seller.InvalidateConfirmation(reason)
  if not pendingConfirmation then return false end
  pendingConfirmation = nil
  hidePopup()
  ns.print("The waiting sale confirmation was withdrawn: " .. tostring(reason) .. ". Review again.")
  return true
end

--- Cancels the request the popup was shown for; an older popup's cancel
--- leaves a newer request alone.
function Seller.CancelManualSale(token)
  if pendingConfirmation and pendingConfirmation.token == token then pendingConfirmation = nil end
end

--- Asks the owner to confirm the reviewed stacks. Nothing is requested while
--- a trade, mail, bank, cursor item or spell target would block the sale
--- ("blocked") or a bag or slot cannot be read ("unreadable"). With
--- `reviewed` (from the merchant window) the live list must still match it
--- exactly; otherwise false, "changed", fresh review are returned.
--- Without it (`/avb sell`), the stacks are listed in chat first, and those
--- listed are the ones confirmed. Returns true when a confirmation is waiting.
function Seller.RequestManualSale(reviewed)
  local fresh, problem = Seller.BuildReview(reviewed ~= nil)
  if not fresh then
    ns.print(problem)
    return false, "unavailable", nil, problem
  end
  -- Never offer a confirmation the run would refuse at once.
  local blocking = Api.BlockingState()
  if blocking then
    local text = "Cannot sell now: " .. blocking .. "."
    ns.print(text)
    return false, "blocked", fresh, text
  end
  if fresh.plan.unreadable > 0 or (fresh.plan.unreadableBags or 0) > 0 then
    local text = "Cannot sell now: some bags or slots could not be read."
    ns.print(text)
    return false, "unreadable", fresh, text
  end
  if reviewed and not Seller.SameReview(reviewed, fresh) then
    ns.print("The sale preview changed. Review the updated list before confirming.")
    return false, "changed", fresh
  end
  if #fresh.rows == 0 then
    if not reviewed and fresh.asideCount > 0 then
      ns.print(("Every stack left is excluded: %d (/avb excluded lists them; tick them in the window)."):format(
        fresh.asideCount))
    elseif not reviewed then
      Seller.PrintPlan(fresh.plan, false)
    end
    return false, "empty", fresh
  end
  local excluded = Seller.ExcludedCount(fresh)
  local untickedNote = excluded > 0
    and (" %s excluded (/avb excluded lists them)."):format(ns.count(excluded, "stack")) or ""
  if fresh.selectedCount == 0 then
    ns.print("Every reviewed stack is excluded, so nothing would sell." .. untickedNote)
    return false, "none-selected", fresh
  end
  if not reviewed then
    -- Chat review: list exactly the stacks the confirmation covers.
    ns.print(("%s would sell:"):format(ns.count(fresh.selectedCount, "stack")))
    for _, v in ipairs(fresh.rows) do
      if v.selected then ns.print(("  %s x%d - %s"):format(v.item.link, v.item.count, v.detail)) end
    end
    if untickedNote ~= "" then ns.print(untickedNote:sub(2)) end
  end

  -- Only the ticked stacks are confirmed; an unticked one can never sell.
  local allowed = {}
  for _, v in ipairs(fresh.rows) do
    if v.selected then allowed[slotKey(v.item)] = snapshot(v) end
  end
  confirmationCounter = confirmationCounter + 1
  local token = confirmationCounter
  pendingConfirmation = { session = session.id, seq = session.seq, allowed = allowed, token = token,
    limitCap = fresh.limitCopper }

  local text = Seller.ConfirmText(fresh)
  if type(StaticPopupDialogs) == "table" and type(StaticPopup_Show) == "function" then
    StaticPopupDialogs[POPUP] = {
      text = "%s",
      button1 = YES or "Yes",
      button2 = NO or "No",
      OnAccept = function(_, data) Seller.ConfirmManualSale(data) end,
      OnCancel = function(_, data) Seller.CancelManualSale(data) end,
      timeout = 0,
      whileDead = false,
      hideOnEscape = true,
      preferredIndex = 3,
    }
    hidePopup()
    StaticPopup_Show(POPUP, text, nil, token)
  else
    -- Chat lines already carry the AVB prefix.
    for line in text:gsub("^AVB: ", ""):gmatch("[^\n]+") do ns.print(line) end
    ns.print("Type /avb confirm to sell, or do nothing to keep everything.")
  end
  return true
end

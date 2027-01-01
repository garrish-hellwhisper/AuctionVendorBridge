-- Merchant-window preview: an "AVB" button on the merchant frame opens
-- a panel listing exactly the stacks that may sell in this batch, with totals.
-- Nothing here sells: "Sell reviewed..." asks the seller to re-check the list
-- against the live bags (refusing any change, blocking window or unreadable
-- bag) and then shows a Yes/No confirmation. Bag activity marks the shown list
-- out of date until Refresh. Each row has a tick box: untick a stack to leave
-- it unsold; its item is then remembered as unticked for this character until
-- it is ticked again (Unticked.lua; the keep list is never changed). An
-- unticked row stays listed, no other stack takes its place, and the totals
-- count only ticked stacks. Stacks of remembered items are listed after the
-- batch, on further pages when they do not fit, and take no place in it. While
-- ticks change, every stack keeps its row, so a second click never lands on
-- another stack; Refresh sorts the list anew. After a batch the
-- button reads "AVB: Next batch" and opens a new list from the live bags, with
-- a buyback warning; it needs its own Yes/No. A manual weapon ("[REVIEW]")
-- starts unticked below the batch; only a click on its own row ticks it, and
-- unticking it again is not remembered.
-- Only this addon's own ordinary frames are created;
-- no Blizzard, Dejunk or Polestar frame is hooked, and no secure action is used.

local _, ns = ...

local Ui = {}
ns.Ui = Ui

Ui.CONFIRM_SECONDS = 1 -- a second press of Include all counts after this, so a double click never answers
Ui.MAX_ROWS = 12 -- per page: the largest per-batch limit (ns.BUYBACK_SLOTS)

-- Layout (pixels). Every text area has a fixed box with a line cap, so a long
-- summary, warning, item name or amount is cut off inside its own box and can
-- never run into its neighbour. The rows and buttons sit below the largest
-- boxes; the panel is clamped to the screen.
Ui.LAYOUT = {
  WIDTH = 460,
  PAD = 14,
  SUMMARY_TOP = 30,
  SUMMARY_LINES = 9, -- Ui.SummaryText's most lines
  WARNING_LINES = 5,
  LINE = 12,
  GAP = 4,
  HEADER = 14,
  ROW = 24,
  CHECK = 22,
  ICON = 20,
  MONEY = 88, -- each money column: fits "9999g 99s 99c"
  PAGER = 22, -- page strip below the rows
  BOTTOM = 44, -- button strip
}
do
  local L = Ui.LAYOUT
  L.INNER = L.WIDTH - 2 * L.PAD
  L.SUMMARY_HEIGHT = L.SUMMARY_LINES * L.LINE
  L.WARNING_TOP = L.SUMMARY_TOP + L.SUMMARY_HEIGHT + L.GAP
  L.WARNING_HEIGHT = L.WARNING_LINES * L.LINE
  L.HEADER_TOP = L.WARNING_TOP + L.WARNING_HEIGHT + L.GAP
  L.ROWS_TOP = L.HEADER_TOP + L.HEADER
  L.PAGER_TOP = L.ROWS_TOP + Ui.MAX_ROWS * L.ROW + 2
  L.HEIGHT = L.PAGER_TOP + L.PAGER + 2 + L.BOTTOM
  -- Row columns: tick box, icon, name, vendor value, AH net given up.
  L.LABEL_LEFT = L.CHECK + 2 + L.ICON + 5
  L.LABEL_WIDTH = L.INNER - L.LABEL_LEFT - 2 * (L.MONEY + 6)
end

-- The built widgets, published only once every one of them exists.
local ui = nil
local review = nil  -- the review the panel shows, or nil
local stale = false -- bag activity since it was shown

local ended = false -- a run ended while the panel was open; no list since
-- The rows of every page, in the order of the last full list:
-- { key, verdict, waits = ticked, but the batch has no room } each.
local entries = {}
local page = 1
local includeArmed = false -- when Include all was pressed and asked again (a time)
local drawnWarning = "" -- what the warning says without that question

local NORMAL_WARNING = "Untick a stack to keep it: AVB remembers the item for next time. Sell reviewed... asks a "
  .. "final Yes/No."
local LOST_WARNING = "Some saved unticked items could not be read, so every stack starts unticked. Include all "
  .. "starts over."
local LOST_UNKNOWN_WARNING = "Every stack starts unticked: saved unticked items could not be read, and AVB cannot "
  .. "tell which character this is."
local WAITS_WARNING = "This batch is full: a stack marked \"next batch\" waits for the next one."
local CHANGED_WARNING = "The list changed. Check it, then sell again."

-- The merchant button's two texts and widths.
local BUTTON = { text = "AVB", width = 80 }
local NEXT_BUTTON = { text = "AVB: Next batch", width = 120 }

-- `text`, plus the buyback warning once AVB has sold anything.
local function withBuyback(text)
  local lines = ns.Seller.BuybackLines()
  if #lines == 0 then return text end
  return ("%s\n%s. Buyback keeps only the last %d sales, shared by all vendors, addons and manual sales: "
    .. "older items may be pushed out for good."):format(text, lines[1], ns.BUYBACK_SLOTS)
end

local function updateButton()
  local face = ns.Seller.IsNextBatch() and NEXT_BUTTON or BUTTON
  ui.button:SetText(face.text)
  ui.button:SetSize(face.width, 22)
end

local function shown(frame)
  return frame ~= nil and type(frame.IsShown) == "function" and frame:IsShown() and true or false
end

-- Hides the game tooltip only when one of this addon's rows owns it.
local function hideTooltip()
  if not ui or type(GameTooltip) ~= "table" then return end
  local owner
  if type(GameTooltip.GetOwner) == "function" then
    local ok, value = pcall(GameTooltip.GetOwner, GameTooltip)
    owner = ok and value or nil
  end
  for _, row in ipairs(ui.rows) do
    if owner == row or owner == row.check then
      pcall(GameTooltip.Hide, GameTooltip)
      return
    end
  end
end

local function itemIcon(id)
  local fn = type(C_Item) == "table" and C_Item.GetItemIconByID or GetItemIcon
  if type(fn) == "function" then
    local ok, icon = pcall(fn, id)
    if ok and icon then return icon end
  end
  return 134400 -- question-mark icon while the item is uncached
end

local function setEnabled(frame, enabled)
  if enabled then frame:Enable() else frame:Disable() end
end

-- Tick boxes and Include all work only on a current list.
local function setSelectionEnabled(enabled)
  for _, row in ipairs(ui.rows) do setEnabled(row.check, enabled and not row.waits) end
  setEnabled(ui.includeButton, enabled)
end

--- The summary above the rows: one short line per fact, only those that apply.
--- The craft guard warning stands above the details, so if a wider font ever
--- wraps a line, the box cuts off a detail and not the warning.
function Ui.SummaryText(current)
  local plan, lines = current.plan, {}
  local items, excluded = current.itemCount or current.selectedCount, ns.Seller.ExcludedCount(current)
  lines[1] = ("%s%s for %s%s"):format(ns.count(current.selectedCount, "stack"),
    items ~= current.selectedCount and (" (%d items)"):format(items) or "", ns.formatMoney(current.total),
    excluded > 0 and (" · %d excluded"):format(excluded) or "")
  lines[2] = ns.Seller.LossLine(current.sacrificed, current.selectedCount, current.soulboundCount or 0)
  if not ns.db.craftGuard then lines[#lines + 1] = "Craft guard is off: crafting materials are not protected." end
  lines[#lines + 1] = plan.limit and ("Limit: %s per stack (%s mode)"):format(ns.formatMoney(plan.limit.copper),
    plan.limit.mode) or "Per-stack limit unavailable: nothing can sell"
  local weapons = ns.Seller.OpenWeapons(plan)
  if weapons > 0 then lines[#lines + 1] = ns.count(weapons, "weapon") .. " to review yourself (unticked)" end
  local aged = {}
  if (current.agedCount or 0) > 0 then aged[1] = ns.Seller.AgedLine(current) end
  if (current.historyCount or 0) > 0 then aged[#aged + 1] = ns.Seller.HistoryLine(current) end
  if #aged > 0 then lines[#lines + 1] = table.concat(aged, " · ") end
  if (current.soulboundCount or 0) > 0 then
    local arrows = (current.laterCount or 0) + (current.sixtyCount or 0)
    lines[#lines + 1] = ("%d soulbound (%s%s%s%s%s)"):format(current.soulboundCount,
      (current.futureCount or 0) > 0 and ("%d UNSCORED"):format(current.futureCount) or "vendor only",
      (current.futureRareCount or 0) > 0 and (", %d RARE"):format(current.futureRareCount) or "",
      arrows > 0 and (", %d UPGRADE"):format(arrows) or "",
      (current.enchantCount or 0) > 0 and (", %d enchanted"):format(current.enchantCount) or "",
      (current.manualWeaponCount or 0) > 0 and (", %d manual"):format(current.manualWeaponCount) or "")
  end
  local special = {}
  if (current.manaCount or 0) > 0 then special[1] = ns.count(current.manaCount, "mana potion stack") end
  local recipes = current.recipeItems or current.recipeCount or 0
  if recipes > 0 then
    special[#special + 1] = ("%s (rebuy loss %s)"):format(ns.count(recipes, "recipe"),
      ns.formatMoney(current.replacementLoss))
  end
  if #special > 0 then lines[#lines + 1] = table.concat(special, " · ") end
  local later = {}
  if current.overflow > 0 then
    later[#later + 1] = ("%d more wait for the next batch (limit %d)"):format(current.overflow,
      ns.db.maxSalesPerVisit)
  end
  local held = #plan.hold - #(plan.manualWeapons or {}) -- those have rows of their own
  if held > 0 then later[#later + 1] = ("%d held (/avb preview)"):format(held) end
  if #later > 0 then lines[#lines + 1] = table.concat(later, " · ") end
  return table.concat(lines, "\n")
end

--- A row's reason as tooltip lines: its "; "-separated parts, one per line.
function Ui.DetailLines(detail)
  local out = {}
  for part in (tostring(detail) .. "; "):gmatch("(.-); ") do
    if part ~= "" then out[#out + 1] = part end
  end
  return out
end

-- Takes back the question of Include all: the next press asks again.
local function disarm()
  if not includeArmed then return end
  includeArmed = false
  ui.includeButton:SetText("Include all")
  ui.warning:SetText(drawnWarning)
end

-- Orders the rows: the batch, then the stacks set aside. With `keep`, stacks
-- stay where they are, a stack without a place now is marked as waiting, and
-- stacks newly set aside follow at the end; anything new in the batch makes a
-- new order from the first page.
local function arrange(current, keep)
  local fresh, byKey = {}, {}
  for _, list in ipairs({ current.rows, current.plan.aside or {}, current.plan.manualWeapons or {} }) do
    for _, v in ipairs(list) do
      local entry = { key = ns.Seller.StackKey(v.item), verdict = v }
      fresh[#fresh + 1], byKey[entry.key] = entry, v
    end
  end
  if keep then
    local known, waiting = {}, false
    for _, entry in ipairs(entries) do known[entry.key] = true end
    for _, v in ipairs(current.rows) do keep = keep and known[ns.Seller.StackKey(v.item)] end
    if keep then
      for _, entry in ipairs(fresh) do
        if not known[entry.key] then entries[#entries + 1] = entry end
      end
      for _, entry in ipairs(entries) do
        entry.waits = byKey[entry.key] == nil
        entry.verdict = byKey[entry.key] or entry.verdict
        waiting = waiting or entry.waits
      end
      return waiting
    end
  end
  entries, page = fresh, 1
  return false
end

-- Draws one row. A stack that is not ticked shows why and for how long.
local function drawRow(row, entry)
  local v = entry and entry.verdict
  row.verdict, row.waits = v, entry and entry.waits or false
  if not v then return row:Hide() end
  row.icon:SetTexture(itemIcon(v.item.itemID))
  -- A price from an earlier scan day is marked first, so a long name never
  -- cuts it off: "[3d]" is 3 scan days (the tooltip and summary say so).
  -- So is a price estimated from history, "[HIST 5d]", and gear nobody scored.
  row.label:SetText((v.history and ("[HIST %dd] "):format(v.priceAge)
    or (v.priceAge or 0) > 0 and ("[%dd] "):format(v.priceAge)
    or v.manualWeapon and "[REVIEW] " or v.future and (v.future.rare and "[RARE, UNSCORED] " or "[UNSCORED] ") or "")
    .. v.item.link .. " x"
    .. v.item.count)
  local sells = v.selected and not row.waits
  row.check:SetChecked(v.selected or row.waits)
  if sells then
    row.value:SetText(ns.formatMoney((v.unitVendor or 0) * v.item.count))
    -- Soulbound gear has no auction value: never show an AH loss for it.
    -- Effects, ignored enchants and never-usable rows say so in the row.
    row.loss:SetText(v.soulbound and (v.effects and "HAS EFFECTS" or v.enchant and "ENCHANTED"
      or v.unusable and "can't use" or v.future and Ui.FutureLabel(v.future) or v.manualWeapon and "manual"
      or "vendor only")
      or ns.formatMoney(v.delta or 0))
  elseif row.waits then
    row.value:SetText("next batch")
    row.loss:SetText("")
  elseif v.manualWeapon and not ns.Seller.WeaponExcluded(v.item) then
    row.value:SetText(ns.formatMoney((v.unitVendor or 0) * v.item.count))
    row.loss:SetText("not ticked")
  else
    row.value:SetText("excluded")
    row.loss:SetText(ns.Unticked.Holds(v.item.itemID) and "remembered" or "this visit")
  end
  row.icon:SetAlpha(sells and 1 or 0.4)
  row.label:SetAlpha(sells and 1 or 0.4)
  row:Show()
end

-- Draws the current page. Never changes what is ticked or out of date.
local function drawPage()
  local pages = math.max(1, math.ceil(#entries / Ui.MAX_ROWS))
  page = math.min(math.max(page, 1), pages)
  local first = (page - 1) * Ui.MAX_ROWS
  for i, row in ipairs(ui.rows) do drawRow(row, entries[first + i]) end
  if pages > 1 then
    ui.pageText:SetText(("Page %d of %d (excluded stacks come last)"):format(page, pages))
    setEnabled(ui.previousButton, page > 1)
    setEnabled(ui.nextButton, page < pages)
    ui.pager:Show()
  else
    ui.pager:Hide()
  end
end

-- Draws `current` (a review), or a reason when there is none. `keep`: ticks
-- changed, so every stack keeps its row; `note`: what to say about it. Returns
-- the warning shown, and whether it is only the normal one (nothing is wrong).
local function draw(current, problem, keep, note)
  review, stale, ended, includeArmed = current, false, false, false
  ui.includeButton:SetText("Include all")
  if not current then
    ui.summary:SetText(problem or "Preview unavailable.")
    drawnWarning = ""
    ui.warning:SetText("")
    setEnabled(ui.sellButton, false)
    ui.includeButton:Hide()
    ui.header:Hide()
    entries, page = {}, 1
    drawPage()
    return ""
  end
  local waiting = arrange(current, keep)
  local plan = current.plan
  ui.summary:SetText(Ui.SummaryText(current))
  local blocking = ns.Api.BlockingState()
  local unreadable = plan.unreadable > 0 or (plan.unreadableBags or 0) > 0
  local text
  local normal = false
  if blocking then
    text = "Cannot sell: " .. blocking .. "."
  elseif unreadable then
    text = "Some bags or slots can't be read, so nothing can sell. Try Refresh."
  elseif note then
    text, normal = withBuyback(note), true
  elseif ns.Unticked.Lost() and #entries > 0 then
    text, normal = withBuyback(ns.Unticked.CanClearLost() and LOST_WARNING or LOST_UNKNOWN_WARNING), true
  elseif #current.rows == 0 and ns.Seller.OpenWeapons(plan) > 0 then
    text = "A lower score does not prove a downgrade here. Tick a weapon only if you have no use for it."
  elseif #current.rows == 0 and (current.asideCount or 0) > 0 then
    text = "Every stack left is excluded. Tick what may sell, or press Include all."
  elseif #current.rows == 0 then
    text = "Nothing to sell."
  elseif current.selectedCount == 0 then
    text = "Every stack is excluded. Tick one or press Include all."
  elseif waiting then
    text, normal = withBuyback(WAITS_WARNING), true
  else
    text, normal = withBuyback(NORMAL_WARNING), true
  end
  drawnWarning = text
  ui.warning:SetText(text)
  setEnabled(ui.sellButton, current.selectedCount > 0 and not blocking and not unreadable)
  if ns.Seller.ExcludedCount(current) > 0 then ui.includeButton:Show() else ui.includeButton:Hide() end
  if #entries > 0 then ui.header:Show() else ui.header:Hide() end
  drawPage()
  setSelectionEnabled(true)
  return text, normal
end

--- The last column of gear for a later level: when it can be worn, or that
--- Forever Leveling BiS marks it as an upgrade by then or at 60.
function Ui.FutureLabel(future)
  if future.arrow == "sixty" then return "UPGRADE 60" end
  return (future.arrow == "later" and "UPGRADE %d+" or "level %d+"):format(future.unlock)
end

--- Rebuilds the shown list from the live bags.
function Ui.Refresh()
  if not ui or not shown(ui.panel) then return end
  ns.Seller.ClearWeaponReview()
  draw(ns.Seller.BuildReview())
end

-- Shows another page of the same list.
local function turnPage(by)
  hideTooltip()
  disarm()
  page = page + by
  drawPage()
  setSelectionEnabled(not stale)
end

-- A tick box was clicked: tick or untick that exact stack. A list that is out
-- of date must be refreshed first.
local function onCheckClicked(row)
  local v = row.verdict
  if not v or not review then return end
  disarm()
  if stale or row.waits then
    row.check:SetChecked(v.selected or row.waits)
    return
  end
  local inBatch = false
  for _, other in ipairs(review.rows) do inBatch = inBatch or other == v end
  local ok, problem = ns.Seller.SetSelected(review, v, row.check:GetChecked() and true or false)
  if not ok then
    row.check:SetChecked(v.selected)
    ui.warning:SetText(problem)
    return
  end
  -- A stack that was set aside joins the batch: plan it anew.
  local fresh, why = review, nil
  if not inBatch or v.manualWeapon then fresh, why = ns.Seller.BuildReview() end
  draw(fresh, why, true, problem)
end

local function onIncludeAllClicked()
  -- An out-of-date list never changes exclusions: Refresh first.
  if not review or stale then return end
  local now = ns.Api.Now()
  if includeArmed and now - includeArmed < Ui.CONFIRM_SECONDS then return end
  local n, problem, asks = ns.Seller.TickAll(includeArmed and true or false)
  if n then
    local fresh, why = ns.Seller.BuildReview()
    draw(fresh, why, false, problem)
    return
  end
  disarm()
  if asks then
    includeArmed = now
    ui.includeButton:SetText("Really all?")
    problem = problem .. " Press the button again to do it, or Refresh not to."
  end
  ui.warning:SetText(problem)
end

local function onSellClicked()
  if not review or stale then return end
  local ok, reason, fresh, problem = ns.Seller.RequestManualSale(review)
  if ok then
    ui.panel:Hide()
    hideTooltip()
    review = nil
    return
  end
  -- Show the live state; a blocked, unreadable or empty state keeps its own
  -- warning, with a note when the list also changed.
  local text, normal = draw(fresh, problem or "Preview unavailable.")
  if reason == "changed" then
    if normal then
      ui.warning:SetText(withBuyback(CHANGED_WARNING))
    else
      ui.warning:SetText(text .. " The list also changed.")
    end
  end
end

-- Sets a font string to one line where the client supports it.
local function singleLine(fontString)
  if type(fontString.SetWordWrap) == "function" then fontString:SetWordWrap(false) end
  if type(fontString.SetMaxLines) == "function" then fontString:SetMaxLines(1) end
end

-- Builds every widget into a table. Anything that errors leaves nothing
-- published; Ui.Create hides whatever was made.
local function build(made)
  if type(CreateFrame) ~= "function" or type(MerchantFrame) ~= "table" then return nil end
  local t = { rows = {} }
  local function frame(...)
    local f = CreateFrame(...)
    made[#made + 1] = f
    return f
  end

  t.button = frame("Button", nil, MerchantFrame, "UIPanelButtonTemplate")
  t.button:Hide()
  t.button:SetSize(BUTTON.width, 22)
  t.button:SetPoint("TOPRIGHT", MerchantFrame, "BOTTOMRIGHT", -2, -4)
  t.button:SetText(BUTTON.text)
  t.button:SetScript("OnClick", function() Ui.Toggle() end)

  t.panel = frame("Frame", nil, MerchantFrame, "BasicFrameTemplateWithInset")
  t.panel:Hide()
  local L = Ui.LAYOUT
  t.panel:SetSize(L.WIDTH, L.HEIGHT)
  t.panel:SetPoint("TOPLEFT", MerchantFrame, "TOPRIGHT", 6, 0)
  t.panel:SetClampedToScreen(true)
  t.panel:SetFrameStrata("HIGH")
  if t.panel.TitleText then
    t.panel.TitleText:SetText("AVB: Vendor Preview")
  else
    local title = t.panel:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    title:SetPoint("TOP", t.panel, "TOP", 0, -6)
    title:SetText("AVB: Vendor Preview")
  end
  local function textBox(font, top, lines)
    local fs = t.panel:CreateFontString(nil, "OVERLAY", font)
    fs:SetPoint("TOPLEFT", t.panel, "TOPLEFT", L.PAD, -top)
    fs:SetSize(L.INNER, lines * L.LINE)
    fs:SetJustifyH("LEFT")
    if type(fs.SetJustifyV) == "function" then fs:SetJustifyV("TOP") end
    if type(fs.SetMaxLines) == "function" then fs:SetMaxLines(lines) end
    return fs
  end
  t.summary = textBox("GameFontHighlightSmall", L.SUMMARY_TOP, L.SUMMARY_LINES)
  t.warning = textBox("GameFontNormalSmall", L.WARNING_TOP, L.WARNING_LINES)

  -- Column titles above the rows.
  t.header = frame("Frame", nil, t.panel)
  t.header:SetSize(L.INNER, L.HEADER)
  t.header:SetPoint("TOPLEFT", t.panel, "TOPLEFT", L.PAD, -L.HEADER_TOP)
  t.header:Hide()
  local function title(text, point, x, width, justify)
    local fs = t.header:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    fs:SetPoint(point, t.header, point, x, 0)
    fs:SetSize(width, L.HEADER)
    fs:SetJustifyH(justify)
    fs:SetText(text)
    return fs
  end
  t.headerItem = title("Sell? Stack", "LEFT", 0, L.LABEL_LEFT + L.LABEL_WIDTH, "LEFT")
  t.headerVendor = title("Vendor", "RIGHT", -(L.MONEY + 6), L.MONEY, "RIGHT")
  t.headerLoss = title("Gives up", "RIGHT", 0, L.MONEY, "RIGHT")

  for i = 1, Ui.MAX_ROWS do
    local row = frame("Button", nil, t.panel)
    row:Hide()
    row:SetSize(L.INNER, L.ROW)
    row:SetPoint("TOPLEFT", t.panel, "TOPLEFT", L.PAD, -L.ROWS_TOP - (i - 1) * L.ROW)
    row.check = frame("CheckButton", nil, row, "UICheckButtonTemplate")
    row.check:SetSize(L.CHECK, L.CHECK)
    row.check:SetPoint("LEFT", row, "LEFT", 0, 0)
    row.check:SetScript("OnClick", function() onCheckClicked(row) end)
    row.check:SetScript("OnEnter", function(self)
      if type(GameTooltip) ~= "table" then return end
      pcall(function()
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        local text = row.verdict and row.verdict.manualWeapon
          and "Ticked: sells if you confirm.\nUnticked: stays in your bags. It starts unticked every time, and "
          .. "Include all never ticks it."
          or "Ticked: sells if you confirm.\nUnticked: stays in your bags. AVB remembers the item "
          .. "(every stack of it) on this character until you tick it again."
        GameTooltip:SetText(text, 1, 1, 1, 1, true)
        GameTooltip:Show()
      end)
    end)
    row.check:SetScript("OnLeave", hideTooltip)
    row.icon = row:CreateTexture(nil, "ARTWORK")
    row.icon:SetSize(L.ICON, L.ICON)
    row.icon:SetPoint("LEFT", row.check, "RIGHT", 2, 0)
    local function cell(point, x, width, justify)
      local fs = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
      fs:SetPoint(point, row, point, x, 0)
      fs:SetSize(width, L.LINE)
      fs:SetJustifyH(justify)
      singleLine(fs)
      return fs
    end
    row.label = cell("LEFT", L.LABEL_LEFT, L.LABEL_WIDTH, "LEFT")
    row.value = cell("RIGHT", -(L.MONEY + 6), L.MONEY, "RIGHT")
    row.loss = cell("RIGHT", 0, L.MONEY, "RIGHT")
    row:SetScript("OnEnter", function(self)
      local v = self.verdict
      if not v or type(GameTooltip) ~= "table" then return end
      pcall(function()
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetHyperlink(v.item.link)
        for _, line in ipairs(Ui.DetailLines(v.detail or ns.Rules.Label(v))) do
          GameTooltip:AddLine(line, 1, 1, 1, true)
        end
        if v.unusable then
          GameTooltip:AddLine("Soulbound; your class can never use this type. Vendor price only, not scored.",
            1, 0.82, 0, true)
        elseif v.future then
          GameTooltip:AddLine(("%sSoulbound; not wearable before level %d (%d levels away). UNSCORED: it may be an "
            .. "upgrade then. Vendor price only."):format(v.future.rare and "RARE. " or "", v.future.unlock,
            v.future.away), 1, 0.3, 0.3, true)
          if v.future.arrow then
            GameTooltip:AddLine(ns.Soulbound.FUTURE_ARROWS[v.future.arrow] .. ".", 1, 0.3, 0.3, true)
          end
        elseif v.manualWeapon then
          GameTooltip:AddLine("Soulbound: vendor price only. Your two-hander was compared with this weapon alone, "
            .. "not with this weapon plus a shield or off hand. You decide.", 1, 0.82, 0, true)
        elseif v.soulbound then
          GameTooltip:AddLine("Soulbound: vendor price only. Forever Leveling BiS: not an upgrade vs equipped. "
            .. "Disenchant, alt, transmog and off-spec value not judged.", 1, 0.82, 0, true)
        end
        if v.effects then
          GameTooltip:AddLine("Has effects the score may not count: " .. table.concat(v.effects, " / "), 1, 0.3, 0.3,
            true)
        end
        if v.enchant then
          GameTooltip:AddLine("Enchant or armor kit ignored, and lost if sold: " .. v.enchant.text, 1, 0.3, 0.3, true)
        end
        if v.soulbound then
          for _, line in ipairs(v.trace or {}) do GameTooltip:AddLine(line, 0.8, 0.8, 0.8, true) end
        end
        GameTooltip:Show()
      end)
    end)
    row:SetScript("OnLeave", hideTooltip)
    t.rows[i] = row
  end

  t.pager = frame("Frame", nil, t.panel)
  t.pager:SetSize(L.INNER, L.PAGER)
  t.pager:SetPoint("TOPLEFT", t.panel, "TOPLEFT", L.PAD, -L.PAGER_TOP)
  t.pager:Hide()
  t.pageText = t.pager:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
  t.pageText:SetPoint("LEFT", t.pager, "LEFT", 0, 0)
  t.pageText:SetSize(L.INNER - 2 * 74, L.LINE)
  t.pageText:SetJustifyH("LEFT")
  local function pageButton(text, right, by)
    local button = frame("Button", nil, t.pager, "UIPanelButtonTemplate")
    button:SetSize(70, 20)
    button:SetPoint("RIGHT", t.pager, "RIGHT", right, 0)
    button:SetText(text)
    button:SetScript("OnClick", function() turnPage(by) end)
    return button
  end
  t.previousButton = pageButton("Previous", -74, -1)
  t.nextButton = pageButton("Next", 0, 1)

  t.sellButton = frame("Button", nil, t.panel, "UIPanelButtonTemplate")
  t.sellButton:SetSize(120, 24)
  t.sellButton:SetPoint("BOTTOMRIGHT", t.panel, "BOTTOMRIGHT", -12, 12)
  t.sellButton:SetText("Sell reviewed...")
  t.sellButton:SetScript("OnClick", onSellClicked)
  t.refreshButton = frame("Button", nil, t.panel, "UIPanelButtonTemplate")
  t.refreshButton:SetSize(95, 24)
  t.refreshButton:SetPoint("RIGHT", t.sellButton, "LEFT", -8, 0)
  t.refreshButton:SetText("Refresh")
  t.refreshButton:SetScript("OnClick", function() Ui.Refresh() end)
  t.settingsButton = frame("Button", nil, t.panel, "UIPanelButtonTemplate")
  t.settingsButton:SetSize(80, 24)
  t.settingsButton:SetPoint("BOTTOMLEFT", t.panel, "BOTTOMLEFT", 12, 12)
  t.settingsButton:SetText("Settings")
  t.settingsButton:SetScript("OnClick", function() if ns.Settings then ns.Settings.Open() end end)
  t.includeButton = frame("Button", nil, t.panel, "UIPanelButtonTemplate")
  t.includeButton:SetSize(90, 24)
  t.includeButton:SetPoint("LEFT", t.settingsButton, "RIGHT", 6, 0)
  t.includeButton:SetText("Include all")
  t.includeButton:SetScript("OnClick", onIncludeAllClicked)
  t.includeButton:Hide()
  return t
end

--- Creates the widgets once. Returns true when they are ready. A failure
--- publishes nothing (and hides any frame it made), so a later call retries
--- from scratch instead of using a half-built window.
function Ui.Create()
  if ui then return true end
  local made = {}
  local ok, built = pcall(build, made)
  if ok and built then
    ui = built
    updateButton()
    -- A retry after a failed build at merchant open still shows the button.
    if ns.Seller.IsMerchantOpen() and ns.db.mode == "preview" then ui.button:Show() end
    return true
  end
  for _, f in ipairs(made) do
    if type(f) == "table" and type(f.Hide) == "function" then pcall(f.Hide, f) end
  end
  return false
end

--- Opens the window (never closes it). Returns whether it is shown.
function Ui.Show()
  if not Ui.Create() then
    ns.print("The merchant preview window is unavailable; use /avb preview and /avb sell.")
    return false
  end
  if not shown(ui.panel) then
    ui.panel:Show()
    Ui.Refresh()
  end
  return true
end

--- Opens the window, or refreshes it when it is already open: always a new
--- list (`/avb next`). Never sells.
function Ui.ShowFresh()
  if ui and shown(ui.panel) then return Ui.Refresh() end
  Ui.Show()
end

function Ui.Toggle()
  if not Ui.Create() then
    ns.print("The merchant preview window is unavailable; use /avb preview and /avb sell.")
    return
  end
  if shown(ui.panel) and ended then
    Ui.Refresh()
  elseif shown(ui.panel) then
    hideTooltip()
    ui.panel:Hide()
    review = nil
  else
    ui.panel:Show()
    Ui.Refresh()
  end
end

--- The built widgets, or nil (for layout tests).
function Ui.Widgets()
  return ui
end

--- Whether the panel is open with a list that is out of date (for tests and status).
function Ui.IsStale()
  return ui ~= nil and shown(ui.panel) and stale
end

--- A run ended: the button offers the next batch, and an open panel asks for
--- Refresh (its list, if any, was made before the run).
function Ui.OnRunEnded()
  if not ui then return end
  updateButton()
  if not shown(ui.panel) then return end
  hideTooltip()
  draw(nil, "The sale ended. Press Refresh to review what is left.")
  ended = true
end

function Ui.OnMerchantShow()
  review, stale, ended = nil, false, false
  if Ui.Create() then
    updateButton()
    if ns.db.mode == "preview" then ui.button:Show() else ui.button:Hide() end
  end
end

function Ui.OnMerchantClosed()
  review, stale, ended = nil, false, false
  if not ui then return end
  hideTooltip()
  ui.panel:Hide()
  ui.button:Hide()
end

--- Marks a shown review out of date: selling waits for an explicit Refresh.
function Ui.MarkStale(message)
  ns.Seller.ClearWeaponReview()
  if not ui or not shown(ui.panel) or not review or stale then return end
  stale = true
  setEnabled(ui.sellButton, false)
  setSelectionEnabled(false)
  includeArmed = false
  ui.includeButton:SetText("Include all")
  ui.warning:SetText(message)
end

--- Exclusions changed outside the window (/avb exclude or include).
function Ui.OnSelectionChanged()
  Ui.MarkStale("Excluded stacks changed. Press Refresh before selling.")
end

--- Bag, lock or merchant activity: the shown list may no longer match the bags.
function Ui.OnBagActivity()
  Ui.MarkStale("Your bags changed. Press Refresh before selling.")
end

--- A setting or protection changed (settings page, slash command or a
--- profession scan): the merchant button follows the mode, and a shown review
--- goes stale.
function Ui.OnSettingsChanged()
  if ns.Seller.IsMerchantOpen() and (ui or (ns.db.mode == "preview" and Ui.Create())) then
    if ns.db.mode == "preview" then ui.button:Show() else ui.button:Hide() end
  end
  Ui.MarkStale("Settings changed. Press Refresh before selling.")
end

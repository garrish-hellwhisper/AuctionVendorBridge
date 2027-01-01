-- Settings page: Settings > AddOns > Auction Vendor Bridge (a canvas category
-- registered with Settings.RegisterCanvasLayoutCategory and
-- Settings.RegisterAddOnCategory), or a standalone window on a client without
-- that API. Open it with /avb config (or settings, options) or the merchant
-- preview's Settings button.
--
-- Every change goes through the same code as the matching /avb command
-- (Commands.Handle), so validation, allowed ranges and messages are exactly
-- the slash commands'; the command's reply is shown in the page's status
-- line (and in chat only with /avb verbose on, or for the prune and scan
-- reports). Commands.Handle then marks any shown merchant review stale and
-- withdraws a waiting sale confirmation when something actually changed.
-- Where a command would clamp instead of refuse (set age|bait|max), the page
-- validates first. Disabling the craft guard, allowing active materials to
-- sell, declaring "crafts nothing", forgetting a scan, pruning and the resets
-- need an in-page confirmation; prune must be previewed first. Nothing can be
-- changed from the page while a sale is running. The Settings panel's
-- Defaults button does nothing here: AVB resets are explicit buttons.
--
-- Layout: the title, the tab buttons, the confirmation bar and the status
-- line are fixed; each tab's controls sit in its own scroll frame
-- (UIPanelScrollFrameTemplate from Blizzard_SharedXML, with a plain scroll
-- frame and the mouse wheel as the fallback). Rows are measured and placed
-- again on every refresh, so wrapped labels and changing texts never overlap
-- and every control can be scrolled into view at any panel size; on a narrow
-- page a field's box moves below its label and button rows wrap. Tab and
-- Shift-Tab move between a tab's boxes.
-- Everyday choices are on General, Gear and Crafting & lists; numbers rarely
-- changed, manual declarations and maintenance are on Advanced. An option that
-- only matters while another is on stands indented under it, greyed out and
-- unchanged while that one is off. Only the chosen limit mode's fields show.
-- Only ordinary frames and standard templates are used: no hooks, no secure
-- templates, no tooltip changes.

local _, ns = ...

local Page = {}
ns.Settings = Page

Page.NAME = "Auction Vendor Bridge"
Page.TABS = { "General", "Gear", "Crafting & lists", "Advanced" }
Page.TAB_WIDTHS = { 80, 64, 124, 88 }
Page.LIST_ROWS = 8

-- Layout constants (pixels).
local L = {
  PAD = 16,             -- left and right margin inside a tab
  DEFAULT_CONTENT = 440, -- content width before the frame has a size
  SCROLL_RIGHT = 30,    -- room for the scroll bar right of the viewport
  STATUS_LINES = 3,
  CONFIRM_LINES = 4,
  WHEEL_STEP = 40,
  STANDALONE_WIDTH = 540,
  INDENT = 20,          -- an option that depends on the one above it
  STACK_BELOW = 500,    -- narrower pages stack Confirm above Cancel
  FIELD_LABEL = 200,    -- a field's label beside its box (narrow: above it)
}
L.LINE = { GameFontHighlightSmall = 13, GameFontNormalSmall = 13, GameFontNormal = 15, GameFontNormalLarge = 19 }
L.STATUS_HEIGHT = L.STATUS_LINES * 13
L.CONFIRM_HEIGHT = L.CONFIRM_LINES * 13 + 2
L.STATUS_Y = 8
L.CONFIRM_Y = L.STATUS_Y + L.STATUS_HEIGHT + 6
L.BOTTOM = L.CONFIRM_Y + L.CONFIRM_HEIGHT + 6
Page.LAYOUT = L

local SMALL, NORMAL = "GameFontHighlightSmall", "GameFontNormal"

local page = nil      -- built widgets, published only when complete
local category = nil  -- the registered Settings category
local standalone = false
local confirmAction = nil
local prunePreviewed = nil -- settings fingerprint when prune was previewed
local listPage = { keep = 1, allow = 1 }
local buildSequence = 0

local function shown(frame)
  return frame ~= nil and type(frame.IsShown) == "function" and frame:IsShown() and true or false
end

--- Enables or disables a Button, CheckButton or EditBox. EditBoxes only have
--- SetEnabled; a disabled edit box also loses keyboard focus.
local function setEnabled(widget, enabled)
  enabled = enabled and true or false
  if type(widget.SetEnabled) == "function" then
    widget:SetEnabled(enabled)
  elseif enabled then
    widget:Enable()
  else
    widget:Disable()
  end
  if not enabled and type(widget.HasFocus) == "function" and widget:HasFocus() then widget:ClearFocus() end
end
Page.SetEnabled = setEnabled

local function setStatus(text)
  if page then page.status:SetText(text or "") end
end

local function trim(value)
  return ((value or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

-- ============================================================================
-- Applying changes
-- ============================================================================

local function busy()
  return ns.Seller.IsBusy()
end

--- Runs an /avb command and shows its reply on the page. The reply also goes
--- to chat with /avb verbose on, or when `toChat` is set (reports the owner
--- needs in full: prune, scans, craft status). Refused while selling.
--- Returns ok, changed (whether saved settings or protection changed).
local function run(command, toChat)
  if busy() then
    setStatus("A sale is running: settings are locked until it finishes.")
    Page.Refresh()
    return false, false
  end
  local lines = {}
  local print_ = ns.print
  local echo = toChat or (ns.db and ns.db.verbose)
  ns.print = function(message)
    lines[#lines + 1] = tostring(message)
    if echo then print_(message) end
  end
  local before = ns.Commands.Fingerprint()
  local ok, err = pcall(ns.Commands.Handle, command)
  ns.print = print_
  local changed = ok and ns.Commands.Fingerprint() ~= before
  if not ok then
    setStatus("That change failed safely and nothing more was done: " .. tostring(err))
  else
    setStatus(table.concat(lines, " "))
  end
  Page.Refresh()
  -- A reply too long for the status line can be read in full in chat.
  if ok and not echo and page and type(page.status.IsTruncated) == "function" then
    local okCut, cutOff = pcall(page.status.IsTruncated, page.status)
    if okCut and cutOff then
      for _, line in ipairs(lines) do print_(line) end
    end
  end
  return ok, changed
end
Page.Run = run

-- Sales opt-ins (gear, soulbound and its sub-options, recipes, Uncommon
-- quality) switch at once (owner's direction, 1.8.1): every sale is still
-- previewed and needs the final Yes/No, and each command's reply explains the
-- option in the status line. Turning a protection off still asks first.
Page.DISENCHANT_SELL_WARNING = "Stop keeping green and rare soulbound gear for disenchanting? It may then be "
  .. "offered even if this character can disenchant (or AVB can't tell), giving up its shards for the vendor price."

--- Shows a refusal and puts the saved values back into the controls.
local function reject(message)
  setStatus(message)
  Page.Refresh()
end

local function askConfirm(text, command, onDone, toChat)
  if busy() then
    setStatus("A sale is running: settings are locked until it finishes.")
    return
  end
  confirmAction = { command = command, onDone = onDone, toChat = toChat, asked = ns.Commands.Fingerprint() }
  page.lockText:Hide()
  page.confirmText:SetText(text)
  page.confirmBar:Show()
end

local function cancelConfirm()
  confirmAction = nil
  if page then page.confirmBar:Hide() end
end

-- A question holds only for the settings it was asked about: any other change
-- withdraws it.
local function withdrawIfChanged()
  if confirmAction and confirmAction.asked ~= ns.Commands.Fingerprint() then
    cancelConfirm()
    setStatus("Nothing was confirmed: something else changed after the question. Ask again if you still want it.")
  end
end

local function doConfirm()
  withdrawIfChanged()
  local action = confirmAction
  cancelConfirm()
  if action then
    run(action.command, action.toChat)
    if action.onDone then action.onDone() end
  end
end

-- Wraps a script handler so an error is reported, never thrown into the UI.
local function safe(fn)
  return function(...)
    local ok, err = pcall(fn, ...)
    if not ok then setStatus("Something went wrong and nothing was changed: " .. tostring(err)) end
  end
end

-- ============================================================================
-- Measuring text
-- ============================================================================

-- Average character width floors, used only as a lower bound if the client
-- measures before its fonts are ready.
local CHAR_FLOOR = { GameFontHighlightSmall = 4.5, GameFontNormalSmall = 4.5, GameFontNormal = 5.5 }

--- Sets a font string's width and returns the height its text needs (at most
--- `maxLines` lines), and fixes its height to that.
local function fit(fs, font, width, maxLines)
  width = math.max(40, math.floor(width))
  fs:SetWidth(width)
  if maxLines and type(fs.SetMaxLines) == "function" then fs:SetMaxLines(maxLines) end
  -- A previous explicit height can clip GetStringHeight on the real client.
  fs:SetHeight(0)
  local line = L.LINE[font] or 15
  local text = tostring(fs:GetText() or "")
  local measured = 0
  local ok, value = pcall(fs.GetStringHeight, fs)
  if ok and type(value) == "number" then measured = value end
  local floorLines = 0
  if text ~= "" then
    for paragraph in (text .. "\n"):gmatch("(.-)\n") do
      floorLines = floorLines + math.max(1, math.ceil(#paragraph * (CHAR_FLOOR[font] or 5.5) / width))
    end
  end
  local height = math.max(measured, floorLines * line, text == "" and 0 or line)
  if maxLines then height = math.min(height, maxLines * line) end
  height = math.ceil(height)
  fs:SetHeight(math.max(height, 1))
  return height
end

local function singleLine(fs)
  if type(fs.SetWordWrap) == "function" then fs:SetWordWrap(false) end
  if type(fs.SetMaxLines) == "function" then fs:SetMaxLines(1) end
end

-- ============================================================================
-- Tabs and rows
-- ============================================================================
-- A tab is { scroll, child, rows, refreshers, mutators, boxes }. A row has
-- place(y, contentWidth) -> height (0: hidden), plus an optional gapBefore.

local function addRow(tab, place, gapBefore)
  tab.rows[#tab.rows + 1] = { place = place, gapBefore = gapBefore }
end

local function scrollTo(scroll, offset)
  local range = scroll:GetVerticalScrollRange() or 0
  if offset > range then offset = range end
  if offset < 0 then offset = 0 end
  if scroll.ScrollBar and type(scroll.ScrollBar.SetValue) == "function" then scroll.ScrollBar:SetValue(offset) end
  if scroll:GetVerticalScroll() ~= offset then scroll:SetVerticalScroll(offset) end
end
Page.ScrollTo = scrollTo

--- Places a tab's rows for its current width and sizes its scroll child.
local function layoutTab(tab)
  local width = tab.scroll:GetWidth()
  if type(width) ~= "number" or width < 1 then width = L.DEFAULT_CONTENT end
  width = math.floor(width)
  local y = -8
  for _, row in ipairs(tab.rows) do
    y = y - (row.gapBefore or 0)
    local height = row.place(y, width)
    if height > 0 then y = y - height - 4 end
  end
  tab.child:SetSize(width, math.ceil(-y + 8))
  if type(tab.scroll.UpdateScrollChildRect) == "function" then tab.scroll:UpdateScrollChildRect() end
  local range = tab.scroll:GetVerticalScrollRange() or 0
  if tab.scroll:GetVerticalScroll() > range then scrollTo(tab.scroll, range) end
end

local function newTab(root, index, top, sequence)
  local tab = { rows = {}, refreshers = {}, mutators = {}, boxes = {} }
  local name = "AuctionVendorBridgeSettingsScroll" .. sequence .. "_" .. index
  local ok, scroll = pcall(CreateFrame, "ScrollFrame", name, root,
    "UIPanelScrollFrameTemplate")
  if not ok or type(scroll) ~= "table" then scroll = CreateFrame("ScrollFrame", nil, root) end
  scroll:SetPoint("TOPLEFT", root, "TOPLEFT", 8, top)
  scroll:SetPoint("BOTTOMRIGHT", root, "BOTTOMRIGHT", -L.SCROLL_RIGHT, L.BOTTOM)
  local child = CreateFrame("Frame", nil, scroll)
  child:SetSize(L.DEFAULT_CONTENT, 100)
  scroll:SetScrollChild(child)
  scroll:EnableMouseWheel(true)
  scroll:SetScript("OnMouseWheel", function(self, delta)
    pcall(scrollTo, self, self:GetVerticalScroll() + (delta > 0 and -L.WHEEL_STEP or L.WHEEL_STEP))
  end)
  scroll:SetScript("OnSizeChanged", function() pcall(layoutTab, tab) end)
  tab.scroll, tab.child = scroll, child
  return tab
end

-- Scrolls a tab just far enough to show `widget` in full.
local function reveal(tab, widget)
  local scroll = tab.scroll
  local top, bottom, viewTop, viewBottom = widget:GetTop(), widget:GetBottom(), scroll:GetTop(), scroll:GetBottom()
  if not (top and bottom and viewTop and viewBottom) then return end
  if top > viewTop then
    scrollTo(scroll, scroll:GetVerticalScroll() - (top - viewTop) - 8)
  elseif bottom < viewBottom then
    scrollTo(scroll, scroll:GetVerticalScroll() + (viewBottom - bottom) + 8)
  end
end

-- Tab and Shift-Tab: the next or previous usable box of the tab, scrolled into
-- view. Leaving a box applies nothing: only Enter or its button does.
local function addBox(tab, box)
  tab.boxes[#tab.boxes + 1] = box
  box:SetScript("OnTabPressed", safe(function(self)
    local back = type(IsShiftKeyDown) == "function" and IsShiftKeyDown() and true or false
    local count, at = #tab.boxes, 1
    for i, other in ipairs(tab.boxes) do if other == self then at = i end end
    for step = 1, count - 1 do
      local other = tab.boxes[(at - 1 + (back and -step or step)) % count + 1]
      if other:IsShown() and other:IsEnabled() then
        self:ClearFocus()
        other:SetFocus()
        if type(other.HighlightText) == "function" then other:HighlightText() end
        reveal(tab, other)
        if self.saved and trim(self:GetText()) ~= self.saved() then
          setStatus("Not applied yet: press Enter in that box, or its Apply button.")
        end
        return
      end
    end
  end))
end

-- Shows or hides a row's widgets for its `shown` option; true when shown.
local function rowShown(opts, ...)
  local visible = not (opts and opts.shown) or opts.shown() and true or false
  for i = 1, select("#", ...) do
    local widget = select(i, ...)
    if visible then
      widget:Show()
    else
      if type(widget.HasFocus) == "function" and widget:HasFocus() then widget:ClearFocus() end
      widget:Hide()
    end
  end
  return visible
end

-- Greys a row out while the option it depends on (`opts.under`) is off. Its
-- saved value stays as it is and stays visible. Page.Refresh enabled it just
-- before; while a sale runs it disables everything afterwards.
local function addDependency(tab, opts, label, ...)
  if not (opts and opts.under) then return end
  local widgets = { ... }
  tab.refreshers[#tab.refreshers + 1] = function()
    local on = opts.under() and true or false
    label:SetAlpha(on and 1 or 0.5)
    if not on then
      for _, widget in ipairs(widgets) do setEnabled(widget, false) end
    end
  end
end

local function text(tab, opts)
  local font = opts.font or SMALL
  local fs = tab.child:CreateFontString(nil, "OVERLAY", font)
  fs:SetJustifyH("LEFT")
  if fs.SetJustifyV then fs:SetJustifyV("TOP") end
  fs:SetText(opts.text or "")
  if opts.compute then
    tab.refreshers[#tab.refreshers + 1] = function() fs:SetText(opts.compute()) end
  end
  addRow(tab, function(y, width)
    local x = opts.x or L.PAD
    if not rowShown(opts, fs) then return 0 end
    fs:ClearAllPoints()
    fs:SetPoint("TOPLEFT", tab.child, "TOPLEFT", x, y)
    return fit(fs, font, width - x - L.PAD, opts.maxLines)
  end, opts.gapBefore)
  return fs
end

local function header(tab, value)
  return text(tab, { text = value, font = NORMAL, gapBefore = 8, maxLines = 2 })
end

local function dynamic(tab, compute, maxLines)
  return text(tab, { compute = compute, maxLines = maxLines or 3 })
end

-- `opts.under()`: the option it depends on (then it is indented under it).
local function check(tab, label, get, onClick, opts)
  local x = L.PAD + (opts and opts.under and L.INDENT or 0)
  local box = CreateFrame("CheckButton", nil, tab.child, "UICheckButtonTemplate")
  box:SetSize(24, 24)
  local fs = tab.child:CreateFontString(nil, "OVERLAY", SMALL)
  fs:SetJustifyH("LEFT")
  if fs.SetJustifyV then fs:SetJustifyV("TOP") end
  fs:SetText(label)
  box.label = fs
  box:SetScript("OnClick", safe(function(self) onClick(self:GetChecked() and true or false) end))
  tab.refreshers[#tab.refreshers + 1] = function() box:SetChecked(get() and true or false) end
  tab.mutators[#tab.mutators + 1] = box
  addDependency(tab, opts, fs, box)
  addRow(tab, function(y, width)
    box:ClearAllPoints()
    box:SetPoint("TOPLEFT", tab.child, "TOPLEFT", x - 4, y)
    fs:ClearAllPoints()
    fs:SetPoint("TOPLEFT", tab.child, "TOPLEFT", x + 24, y - 6)
    local h = fit(fs, SMALL, width - x - 24 - L.PAD, 6)
    return math.max(24, h + 10)
  end)
  return box
end

local function newButton(parent, label, width, height, onClick)
  local b = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
  b:SetSize(width, height or 22)
  b:SetText(label)
  if onClick then b:SetScript("OnClick", safe(onClick)) end
  return b
end

--- A row of buttons: specs are { label, onClick, width }. Returns the buttons.
local function buttons(tab, specs)
  local made = {}
  for i, spec in ipairs(specs) do
    made[i] = newButton(tab.child, spec[1], spec[3] or 130, 22, spec[2])
    tab.mutators[#tab.mutators + 1] = made[i]
  end
  addRow(tab, function(y, width)
    local x, top = L.PAD, y
    for i, b in ipairs(made) do
      if i > 1 and x + b:GetWidth() > width - L.PAD then x, top = L.PAD, top - 26 end
      b:ClearAllPoints()
      b:SetPoint("TOPLEFT", tab.child, "TOPLEFT", x, top)
      x = x + b:GetWidth() + 6
    end
    return y - top + 24
  end, 2)
  return unpack(made)
end

-- A labelled edit box with an Apply button; `apply(text)` runs on Apply or
-- Enter. With `get`, the box shows the saved value and every refresh puts it
-- back (so a refused value reverts); Escape restores it too. Without `get`
-- (free entry), the text stays until the change succeeds; Escape clears it.
-- `opts`: `under` as for check, `shown()` hides the whole row.
local function field(tab, label, get, apply, boxWidth, opts)
  local x = L.PAD + (opts and opts.under and L.INDENT or 0)
  local fs = tab.child:CreateFontString(nil, "OVERLAY", SMALL)
  fs:SetJustifyH("LEFT")
  if fs.SetJustifyV then fs:SetJustifyV("TOP") end
  fs:SetText(label)
  local box = CreateFrame("EditBox", nil, tab.child, "InputBoxTemplate")
  boxWidth = boxWidth or 120
  box:SetSize(boxWidth, 20)
  box:SetAutoFocus(false)
  box:SetMaxLetters(60)
  local applyButton = newButton(tab.child, "Apply", 64, 22)
  local function go()
    local value = trim(box:GetText())
    box:ClearFocus()
    apply(value, box)
  end
  applyButton:SetScript("OnClick", safe(go))
  box:SetScript("OnEnterPressed", safe(go))
  box:SetScript("OnEscapePressed", function(self)
    self:SetText(get and (get() or "") or "")
    self:ClearFocus()
  end)
  if get then
    tab.refreshers[#tab.refreshers + 1] = function()
      if not box:HasFocus() then box:SetText(get() or "") end
    end
  end
  tab.mutators[#tab.mutators + 1] = box
  tab.mutators[#tab.mutators + 1] = applyButton
  box.label, box.apply = fs, applyButton
  box.saved = get and function() return get() or "" end or nil
  addBox(tab, box)
  addDependency(tab, opts, fs, box, applyButton)
  addRow(tab, function(y, width)
    if not rowShown(opts, fs, box, applyButton) then return 0 end
    local boxX, boxY = L.PAD + L.FIELD_LABEL + 14, y
    local beside = boxX + boxWidth + 6 + applyButton:GetWidth() + L.PAD <= width
    fs:ClearAllPoints()
    fs:SetPoint("TOPLEFT", tab.child, "TOPLEFT", x, y - 4)
    local h = fit(fs, SMALL, beside and L.PAD + L.FIELD_LABEL - x or width - x - L.PAD, 3)
    if not beside then boxX, boxY = x + 6, y - h - 6 end
    box:ClearAllPoints()
    box:SetPoint("TOPLEFT", tab.child, "TOPLEFT", boxX, boxY)
    applyButton:ClearAllPoints()
    applyButton:SetPoint("TOPLEFT", tab.child, "TOPLEFT", boxX + boxWidth + 6, boxY + 1)
    if not beside then return h + 6 + 24 end
    return math.max(24, h + 6)
  end)
  return box
end

local money = function(copper) return ns.formatMoney(copper) end

-- Whole numbers only, inside [low, high]; the matching /avb set command would
-- otherwise clamp silently.
local function wholeIn(value, low, high)
  local n = tonumber(value)
  if not n or math.floor(n) ~= n or n < low or n > high then return nil end
  return n
end

-- A whole-number setting with its allowed range in the label.
local function numberField(tab, label, key, command, opts)
  local low, high = ns.LIMITS[key][1], ns.LIMITS[key][2]
  return field(tab, ("%s (%d-%d)"):format(label, low, high), function() return tostring(ns.db[key]) end,
    function(value)
      local n = wholeIn(value, low, high)
      if not n then return reject(("%s must be a whole number from %d to %d."):format(label, low, high)) end
      run(command .. " " .. n)
    end, 60, opts)
end

-- ============================================================================
-- Tab contents
-- ============================================================================

-- With Uncommon off, options that are on still skip green items.
local function uncommonNote()
  local db = ns.db
  if db.qualities[2] or not (db.sellGear or db.sellSoulbound or db.sellRecipes) then return "" end
  return "Uncommon quality is off, so green gear and recipes are skipped."
    .. (db.sellSoulbound and db.soulboundRare and " Rare soulbound gear can still be offered." or "")
end

local function buildGeneral(tab)
  local db = function() return ns.db end
  header(tab, "Right now")
  dynamic(tab, function()
    if not db().craftGuard then return "This character: craft guard is OFF, crafting materials are not protected." end
    local covered, why = ns.Craft.Coverage()
    if covered then return "This character: ready, its learned recipes are recorded." end
    return ("This character: everything is held except the craft allow list, until its recipes are recorded (%s). "
      .. "See Crafting & lists."):format(tostring(why))
  end, 5)
  dynamic(tab, function()
    local api, problem = ns.Pricing.GetApi()
    if not api then return "Prices: " .. tostring(problem) .. ", so nothing that needs an AH price can sell." end
    local days, gearDays = db().maxAgeDays, db().sellGear and db().gearAgeDays or nil
    local history = gearDays and not ns.Rules.NoGearHistory()
    if days == 0 and (gearDays or 0) == 0 then return "Prices: only from today's scan day." end
    local function age(n) return n == 0 and "today's scan day" or ("up to %s old"):format(ns.count(n, "scan day")) end
    return ("Prices: ordinary goods %s%s. Recipes, random-suffix gear and recorded materials need today's "
      .. "scan day.%s"):format(age(days), gearDays and ("; plain gear " .. age(gearDays)) or "",
      history and " Gear last seen earlier may use its price history." or "")
  end, 5)
  dynamic(tab, function()
    return ("One Yes sells at most %s (soulbound: %d). Buyback holds only %d items, shared with every other sale.")
      :format(ns.count(db().maxSalesPerVisit, "stack"), math.min(db().soulboundPerVisit, db().maxSalesPerVisit),
      ns.BUYBACK_SLOTS)
  end, 3)

  header(tab, "Merchant visits")
  check(tab, "Show the AVB button and a one-line chat hint at merchants (off: /avb window and /avb sell still work)",
    function() return db().mode == "preview" end,
    function(on) run(on and "mode preview" or "mode off") end)
  text(tab, { text = "Nothing sells without your review and a final Yes. Untick what you want to keep, or answer No." })
  tab.openPreview = buttons(tab, { { "Merchant preview", function()
    if not ns.Seller.IsMerchantOpen() then return reject("Open a merchant first.") end
    if not ns.Ui.Show() then return end
    if standalone then
      page.root:Hide()
    else
      setStatus("The merchant preview is open beside the merchant window. Close Settings (Esc) to use it.")
    end
  end, 160 } })
  tab.refreshers[#tab.refreshers + 1] = function() setEnabled(tab.openPreview, ns.Seller.IsMerchantOpen()) end

  header(tab, "Per-stack limit")
  text(tab, { text = "A stack may sell only if the AH would pay at most this much more than the merchant, after the "
    .. "5% cut." })
  dynamic(tab, function()
    local limit, problem = ns.Threshold.Compute()
    return "Now: " .. (limit and ns.Threshold.Describe(limit) or ("unavailable (" .. tostring(problem)
      .. "), so nothing can sell"))
  end, 4)
  -- One mode at a time: ticking one keeps its saved value (/avb limit <mode>),
  -- and only its own fields show. Fixed mode uses no minimum or maximum.
  local function mode(name, label)
    check(tab, label, function() return db().thresholdMode == name end, function() run("limit " .. name) end)
  end
  local function inMode(...)
    local names = { ... }
    return { shown = function()
      for _, name in ipairs(names) do if db().thresholdMode == name then return true end end
      return false
    end }
  end
  mode("cash", "A share of the gold you carry")
  field(tab, "Cash: % of carried gold (0.01%-10%)", function()
    return ns.Threshold.FormatBasisPoints(db().cashBasisPoints)
  end, function(value) run("limit cash " .. value) end, nil, inMode("cash"))
  mode("level", "An amount for each character level")
  field(tab, "Level: amount per level (1c-10s)", function() return money(db().levelCopper) end,
    function(value) run("limit level " .. value) end, nil, inMode("level"))
  mode("fixed", "The same amount for every stack")
  field(tab, "Fixed: amount per stack (0-10g)", function() return money(db().fixedCopper) end,
    function(value) run("limit fixed " .. value) end, nil, inMode("fixed"))
  field(tab, "Minimum: the limit is never lower (0-10g)", function() return money(db().thresholdMin) end,
    function(value) run("limit min " .. value) end, nil, inMode("cash", "level"))
  field(tab, "Maximum: the limit is never higher (0-10g)", function() return money(db().thresholdMax) end,
    function(value) run("limit max " .. value) end, nil, inMode("cash", "level"))
  text(tab, { text = "Amounts need a unit: 1g 2s 3c, 50s or 25c (0 alone is fine). A refused value is explained below "
    .. "and the box goes back to the saved value." })

  header(tab, "What may sell")
  local qualityBoxes = {}
  local function setQualities()
    local chosen = {}
    for _, q in ipairs({ "common", "uncommon" }) do
      if qualityBoxes[q]:GetChecked() then chosen[#chosen + 1] = q end
    end
    if #chosen == 0 then
      return reject("Keep at least one quality. To skip a sale, answer No; to never sell an item, use the keep "
        .. "list.")
    end
    run("quality " .. table.concat(chosen, ","))
  end
  qualityBoxes.common = check(tab, "Common quality", function() return db().qualities[1] end, setQualities)
  qualityBoxes.uncommon = check(tab, "Uncommon quality (rare: soulbound gear only; epic and better: never)",
    function() return db().qualities[2] end, setQualities)
  dynamic(tab, uncommonNote, 3)
  local typeBoxes = {}
  local function setTypes()
    local chosen = {}
    for _, key in ipairs({ "tradegoods", "reagent", "misc" }) do
      if typeBoxes[key]:GetChecked() then chosen[#chosen + 1] = key end
    end
    if #chosen == 0 then
      return reject("Keep at least one item type. To skip a sale, answer No; to never sell an item, use the keep "
        .. "list.")
    end
    run("category " .. table.concat(chosen, ","))
  end
  typeBoxes.tradegoods = check(tab, "Trade goods", function() return db().categories.tradegoods end, setTypes)
  typeBoxes.reagent = check(tab, "Reagents (for class spells; crafting materials are trade goods)",
    function() return db().categories.reagent end, setTypes)
  typeBoxes.misc = check(tab, "Miscellaneous", function() return db().categories.misc end, setTypes)

  header(tab, "Food, potions and recipes")
  check(tab, "Plain food and drink (XP, Well Fed and unknown effects held; untested live)",
    function() return db().sellFood end, function(on) run(on and "food on" or "food off") end)
  check(tab, "Mana potions, for this character only (potions that restore mana and nothing else; all other potions "
    .. "held; untested live)",
    function() return (ns.Mana.Enabled()) end, function(on) run(on and "mana on" or "mana off") end)

  check(tab, "Profession recipes, unlearned too (today's price; AH net and rebuy loss within the limit; books "
    .. "and bound recipes held; untested live)",
    function() return db().sellRecipes end, function(on) run(on and "recipes on" or "recipes off") end)

  header(tab, "Quests")
  check(tab, "Ask Polestar (if installed) whether a quest still needs an item",
    function() return db().polestar end, function(on) run(on and "polestar on" or "polestar off") end)
  dynamic(tab, function()
    local _, description = ns.Polestar.State()
    return "Polestar: " .. tostring(description) .. ". Game quest items are always protected."
  end, 3)
end

local function buildGear(tab)
  local db = function() return ns.db end
  local gearOn = { under = function() return db().sellGear end }
  local soulboundOn = { under = function() return db().sellSoulbound end }
  dynamic(tab, uncommonNote, 3)

  header(tab, "Gear you could auction")
  check(tab, "Plain armor and weapons (price age below; enchanted and other variants, sets, bound and unknown "
    .. "held; untested live)",
    function() return db().sellGear end, function(on) run(on and "gear on" or "gear off") end)
  numberField(tab, "Plain gear price age, scan days", "gearAgeDays", "gear age", gearOn)
  text(tab, { text = "0 is today's scan day. The review marks older prices, e.g. [1d]. The general price age "
    .. "(Advanced tab) does not apply. Gear that is also a recorded material always needs today's." })
  check(tab, "Older gear prices: use Auctionator's price history (marked [HIST])",
    function() return db().gearHistory end, function(on) run(on and "gear history on" or "gear history off") end,
    { under = function() return db().sellGear and db().gearAgeDays > 0 end })
  text(tab, { text = "For gear last seen before its limit: the higher of its last price and an average that favors "
    .. "recent scan days. Needs 3 or more scan days of that same item or suffix, recent enough. Price age 0 turns "
    .. "this off: only today's prices count." })
  check(tab, "Random-suffix armor and weapons too (today's price or price history, only by that suffix's own "
    .. "Auctionator key; unclear: held)",
    function() return db().gearSuffix end, function(on) run(on and "gear suffix on" or "gear suffix off") end, gearOn)

  header(tab, "Soulbound gear (vendor price only)")
  check(tab, "Soulbound armor and weapons that are not upgrades (Forever Leveling BiS: worse than equipped on "
    .. "every spec line; vendor price; untested live)",
    function() return db().sellSoulbound end, function(on) run(on and "soulbound on" or "soulbound off") end)
  dynamic(tab, function()
    local api, version = ns.Soulbound.Provider()
    local signals = ""
    if api and db().sellSoulbound then
      local listening = ns.Soulbound.Listening(api)
      signals = listening and "; change signals registered"
        or ("; change signals not registered: " .. table.concat(ns.Soulbound.SignalProblems(api), ", "))
    end
    return "Gear comparison: " .. (api and ("Forever Leveling BiS API version " .. tostring(version))
      or tostring(version)) .. signals .. ". Check one item: /avb upgrade <item> (read-only)."
  end, 4)
  check(tab, "Rare soulbound gear too (epic and better: never)",
    function() return db().soulboundRare end, function(on) run(on and "soulbound rare on" or "soulbound rare off") end,
    soulboundOn)
  check(tab, "Soulbound gear with effects (procs, on-use) too, when it scores lower (the review lists each "
    .. "effect)",
    function() return db().soulboundEffects end, function(on)
      run(on and "soulbound effects on" or "soulbound effects off")
    end, soulboundOn)
  check(tab, "Soulbound armor and weapons your class can never use (vendor price; not scored)",
    function() return db().soulboundUnusable end, function(on)
      run(on and "soulbound unusable on" or "soulbound unusable off")
    end, soulboundOn)
  check(tab, "Soulbound gear you cannot wear for 5 or more levels (vendor price; NOT scored: may be an upgrade "
    .. "then; the review marks rare gear and upgrade arrows)",
    function() return db().soulboundFuture end, function(on)
      run(on and "soulbound future on" or "soulbound future off")
    end, soulboundOn)
  check(tab, "Ignore enchants and armor kits on soulbound gear (compared without them; lost if sold; unbound "
    .. "enchanted gear stays held)",
    function() return db().soulboundIgnoreEnchants end, function(on)
      run(on and "soulbound enchants on" or "soulbound enchants off")
    end, soulboundOn)
  check(tab, "Manual weapon review: list one-handers that score below your two-hander, unticked (not proven "
    .. "downgrades)", function() return db().soulboundWeaponReview end, function(on)
      run(on and "soulbound weapons on" or "soulbound weapons off")
    end, soulboundOn)
  check(tab, "Keep green and rare soulbound gear for disenchanting if this character can, or if unknown (off "
    .. "asks first)",
    function() return db().soulboundKeepDisenchant end, function(on)
      if on then return run("soulbound disenchant keep") end
      Page.Refresh()
      askConfirm(Page.DISENCHANT_SELL_WARNING, "soulbound disenchant sell confirm")
    end, soulboundOn)
  numberField(tab, "Soulbound items per confirmed batch", "soulboundPerVisit", "soulbound max", soulboundOn)
end

-- This character's professions as the game reports them, its declaration and
-- its saved scans (the short form of /avb craft status).
local function professionSummary()
  local out = {}
  local identity, problem = ns.Craft.Identity()
  if not identity then
    out[#out + 1] = "Game professions: unreadable (" .. tostring(problem) .. ")"
  elseif identity.list then
    local names = {}
    for _, p in ipairs(identity.list) do
      names[#names + 1] = p.name .. (p.crafting == true and " (crafts)" or (p.crafting == false
        and " (no recipes)" or " (crafting unknown)"))
    end
    out[#out + 1] = "Game professions: " .. (#names > 0 and table.concat(names, ", ") or "none")
  else
    out[#out + 1] = "Game professions: only skill-line changes can be detected on this client"
  end
  local record = ns.Craft.CharacterRecord(false)
  if record and record.none then
    out[#out + 1] = "Declared: crafts nothing"
  else
    local names = {}
    for _, name in pairs(record and record.declared or {}) do names[#names + 1] = name end
    table.sort(names)
    out[#out + 1] = "Declared: " .. (#names > 0 and table.concat(names, ", ") or "nothing, so detected automatically")
  end
  local scans = {}
  for _, scan in pairs(record and record.scans or {}) do
    local state = "incomplete"
    if scan.complete then state = scan.stale and "out of date" or "complete" end
    scans[#scans + 1] = scan.name .. " " .. state
  end
  table.sort(scans)
  out[#out + 1] = "Saved scans: " .. (#scans > 0 and table.concat(scans, "; ") or "none")
  return table.concat(out, "\n")
end

local function buildCrafting(tab)
  local db = function() return ns.db end
  text(tab, { text = "Not protected: materials for recipes you have not learned yet. Put those on the keep list "
    .. "below." })
  header(tab, "Craft guard")
  check(tab, "Protect crafting materials (craft guard; strongly recommended)",
    function() return db().craftGuard end, function(on)
      if on then return run("craft on") end
      Page.Refresh()
      askConfirm("Turn the craft guard off? Crafting materials will no longer be protected for any character.",
        "craft off")
    end)
  dynamic(tab, function()
    if not db().craftGuard then return "Craft guard is off: crafting materials are not protected." end
    local covered, why = ns.Craft.Coverage()
    return "This character: " .. (covered and "learned recipes recorded"
      or ("not all recorded (" .. tostring(why) .. ")"))
  end, 4)
  dynamic(tab, function()
    local counts = ns.Craft.TierCounts()
    return ("Recorded materials: %d active, %d outgrown, %d unconfirmed."):format(counts.active, counts.outgrown,
      counts.unconfirmed)
  end, 2)
  check(tab, "Include other characters' recipes (for this character only)",
    function() return ns.Craft.AltsIncluded() end, function(on)
      if on then return run("craft alts on") end
      Page.Refresh()
      askConfirm("Count only this character's recipes? Materials that only your other characters use can then be "
        .. "listed, within the material limit. Their scans are kept.", "craft alts off")
    end, { under = function() return db().craftGuard end })
  dynamic(tab, function() return "Recipes counted: " .. ns.Craft.ScopeText() .. "." end, 4)
  check(tab, "Let outgrown materials sell within the material limit (Advanced tab)",
    function() return db().materialSell end, function(on) run(on and "material on" or "material off") end,
    { under = function() return db().craftGuard end })

  header(tab, "This character's professions")
  text(tab, { text = "Open each profession window once and AVB records it. Leave an empty Herbalism window open for "
    .. "about 5 seconds." })
  dynamic(tab, professionSummary, 9)
  buttons(tab, {
    { "Scan open windows", function() run("craft scan", true) end, 150 },
    { "Full craft status (chat)", function() run("craft status", true) end, 190 },
  })
end

-- One list (keep or allow): an entry box with Add and Remove (Enter adds), and
-- a page of entries with a Remove button each. The box keeps its text when
-- the command changes nothing (an unknown item, or one not on the list).
local function buildList(tab, key, title, add, remove)
  header(tab, title)
  local box = CreateFrame("EditBox", nil, tab.child, "InputBoxTemplate")
  box:SetSize(120, 20)
  box:SetAutoFocus(false)
  box:SetMaxLetters(200)
  local function submit(command)
    local value = trim(box:GetText())
    box:ClearFocus()
    if value == "" then return reject("Type an item ID first.") end
    local _, changed = run(command .. " " .. value)
    if changed then box:SetText("") end
  end
  local addButton = newButton(tab.child, "Add", 56, 22, function() submit(add) end)
  local removeButton = newButton(tab.child, "Remove", 72, 22, function() submit(remove) end)
  box:SetScript("OnEnterPressed", safe(function() submit(add) end))
  box:SetScript("OnEscapePressed", function(self) self:SetText(""); self:ClearFocus() end)
  tab.mutators[#tab.mutators + 1] = box
  tab.mutators[#tab.mutators + 1] = addButton
  tab.mutators[#tab.mutators + 1] = removeButton
  box.add, box.remove = addButton, removeButton
  tab.listBoxes = tab.listBoxes or {}
  tab.listBoxes[key] = box
  addBox(tab, box)
  addRow(tab, function(y)
    box:ClearAllPoints()
    box:SetPoint("TOPLEFT", tab.child, "TOPLEFT", L.PAD + 6, y)
    addButton:ClearAllPoints()
    addButton:SetPoint("TOPLEFT", tab.child, "TOPLEFT", L.PAD + 6 + 120 + 6, y + 1)
    removeButton:ClearAllPoints()
    removeButton:SetPoint("TOPLEFT", tab.child, "TOPLEFT", L.PAD + 6 + 120 + 6 + 56 + 4, y + 1)
    return 24
  end)
  text(tab, { text = "Item ID and Enter or Add. For a shift-clicked link, use /avb " .. add .. " <link> in chat; "
    .. "this page updates." })
  local count = dynamic(tab, function() return "" end, 1)
  local rows = {}
  for i = 1, Page.LIST_ROWS do
    local fs = tab.child:CreateFontString(nil, "OVERLAY", SMALL)
    fs:SetJustifyH("LEFT")
    singleLine(fs)
    local b = newButton(tab.child, "Remove", 72, 20, function(self)
      if self.itemID then run(remove .. " " .. self.itemID) end
    end)
    tab.mutators[#tab.mutators + 1] = b
    rows[i] = { text = fs, button = b }
    addRow(tab, function(y, width)
      if not b:IsShown() then return 0 end
      local nameWidth = width - L.PAD - 6 - 78 - L.PAD
      fs:ClearAllPoints()
      fs:SetPoint("TOPLEFT", tab.child, "TOPLEFT", L.PAD + 6, y - 4)
      fs:SetWidth(nameWidth)
      fs:SetHeight(L.LINE[SMALL])
      b:ClearAllPoints()
      b:SetPoint("TOPLEFT", tab.child, "TOPLEFT", L.PAD + 6 + nameWidth + 6, y)
      return 20
    end)
  end
  local prev, nextButton = buttons(tab, { { "Prev", function()
    listPage[key] = math.max(1, listPage[key] - 1)
    Page.Refresh()
  end, 64 }, { "Next", function()
    listPage[key] = listPage[key] + 1
    Page.Refresh()
  end, 64 } })
  tab.refreshers[#tab.refreshers + 1] = function()
    local ids = {}
    for id in pairs(ns.db[key]) do ids[#ids + 1] = id end
    table.sort(ids)
    local pages = math.max(1, math.ceil(#ids / Page.LIST_ROWS))
    listPage[key] = math.min(math.max(1, listPage[key]), pages)
    count:SetText(("%d item(s), page %d of %d"):format(#ids, listPage[key], pages))
    for i, row in ipairs(rows) do
      local id = ids[(listPage[key] - 1) * Page.LIST_ROWS + i]
      row.button.itemID = id
      if id then
        local name = ns.Api.ItemName(id)
        row.text:SetText(name and (name .. " (" .. id .. ")") or tostring(id))
        row.text:Show()
        row.button:Show()
      else
        row.text:SetText("")
        row.text:Hide()
        row.button:Hide()
      end
    end
    setEnabled(prev, listPage[key] > 1)
    setEnabled(nextButton, listPage[key] < pages)
  end
end

local function buildLists(tab)
  buildList(tab, "keep", "Keep list: never sell", "keep", "unkeep")
  buildList(tab, "allow", "Craft allow list: lift the craft guard for one item", "allow", "unallow")
end

local function buildAdvanced(tab)
  local db = function() return ns.db end
  header(tab, "Prices and batches")
  numberField(tab, "Price age, ordinary goods, scan days", "maxAgeDays", "set age")
  text(tab, { text = "0 is today's scan day. The review marks older prices, e.g. [3d]. Plain gear has its own price "
    .. "age and price history (Gear tab). Recipes and recorded materials always need today's." })
  numberField(tab, "Bait floor, % of vendor price", "baitFloorPercent", "set bait")
  numberField(tab, "Stacks per confirmed batch", "maxSalesPerVisit", "set max")
  text(tab, { text = ("Each batch needs its own review and Yes. Buyback keeps only the last %d items sold, by "
    .. "anything: a second batch can push the first out for good."):format(ns.BUYBACK_SLOTS) })

  header(tab, "Per-stack limit extras")
  field(tab, "Relative cap: % of a unit's AH net, or off", function()
    return db().relativePercent > 0 and (db().relativePercent .. "%") or "off"
  end, function(value) run("limit relative " .. value) end)
  buttons(tab, { { "Reset limit settings...", function()
    askConfirm("Reset the per-stack limit settings to their defaults (cash 0.20% of carried gold, 1s-50s)?",
      "limit reset")
  end, 180 } })

  header(tab, "Crafting material limits")
  dynamic(tab, function()
    local limit = ns.Threshold.Compute()
    return "Outgrown material limit now: " .. (limit and ns.Threshold.DescribeMaterial(limit) or "unavailable")
  end, 3)
  field(tab, "Outgrown: % of the main limit (1-100)", function() return db().materialPercent .. "%" end,
    function(value) run("material limit " .. value) end)
  field(tab, "Outgrown: floor (0 up to the ceiling)", function() return money(db().materialFloor) end,
    function(value) run("material floor " .. value) end)
  field(tab, "Outgrown: ceiling (the floor up to 1g)", function() return money(db().materialCeiling) end,
    function(value) run("material ceiling " .. value) end)
  check(tab, "Hold active materials (a known recipe can still give skill-ups; recommended)",
    function() return db().materialActiveHold end, function(on)
      if on then return run("material active hold") end
      Page.Refresh()
      local amount = money(db().materialActiveCopper)
      askConfirm(("Let active materials sell when a stack gives up at most %s of replacement loss per stack? "
        .. "Recipes you can still skill up with use them."):format(amount), "material active " .. amount)
    end)
  field(tab, "Active allowance per stack when not held (0-1g)", function() return money(db().materialActiveCopper) end,
    function(value)
      local copper = ns.parseMoney(value)
      local limits = ns.LIMITS.materialActiveCopper
      if not copper or copper < limits[1] or copper > limits[2] then
        return reject("The active allowance must be 0 to 1g per stack with a unit (g, s or c), e.g. 10c.")
      end
      if db().materialActiveHold then
        askConfirm(("Stop holding active materials and let them sell when a stack gives up at most %s of "
          .. "replacement loss per stack?"):format(money(copper)), "material active " .. money(copper))
      else
        run("material active " .. money(copper))
      end
    end)
  buttons(tab, { { "Reset material settings...", function()
    askConfirm("Reset the material settings to their defaults (outgrown sell on, 10%, 50c-2s, active held)?",
      "material reset")
  end, 190 } })

  header(tab, "Professions by hand")
  text(tab, { text = "Rarely needed: AVB detects this character's professions. A declaration replaces that until "
    .. "/avb craft auto." })
  field(tab, "Declare professions instead (comma-separated)", nil, function(value, box)
    if value == "" then
      return reject("Type profession names as shown in their windows, e.g. Tailoring, Cooking.")
    end
    local _, changed = run("craft professions " .. value)
    if changed then box:SetText("") end
  end, 140)
  buttons(tab, {
    { "Crafts nothing...", function()
      askConfirm("Declare that this character crafts nothing? Its trade goods may then sell under the limits.",
        "craft none")
    end, 140 },
  })
  tab.forget = field(tab, "Forget a profession scan", nil, function(value)
    if value == "" then return reject("Type the profession name to forget.") end
    askConfirm(("Forget this character's %s scan? Its materials stay protected only while another current "
      .. "source has them."):format(value), "craft forget " .. value, function()
      if tab.forget then tab.forget:SetText("") end
    end)
  end, 140)

  header(tab, "Clean-up (account-wide)")
  tab.prunePreview, tab.pruneApply, tab.reset = buttons(tab, {
    { "Preview prune", function()
      run("craft prune", true)
      prunePreviewed = ns.Commands.Fingerprint()
      Page.Refresh()
    end, 130 },
    { "Apply prune...", function()
      if prunePreviewed ~= ns.Commands.Fingerprint() then
        return reject("Preview the prune again first: something changed since the preview.")
      end
      askConfirm("Apply the prune you previewed (details in chat)? Legacy, foreign and unknown sources are "
        .. "dropped for every character.", "craft prune confirm", function() prunePreviewed = nil end, true)
    end, 130 },
    { "Reset craft data...", function()
      askConfirm("Reset ALL craft data for EVERY character on this account? Reagents, declarations and scans "
        .. "are erased; materials lose protection until you rescan.", "craft reset",
        function() prunePreviewed = nil end, true)
    end, 140 },
  })
  tab.refreshers[#tab.refreshers + 1] = function()
    setEnabled(tab.pruneApply, not busy() and prunePreviewed ~= nil and prunePreviewed == ns.Commands.Fingerprint())
  end

  header(tab, "Chat")
  check(tab, "Verbose chat: each sold stack, skips, page replies and extra details (all sales are in /avb log)",
    function() return db().verbose end, function(on) run(on and "verbose on" or "verbose off") end)
end

-- ============================================================================
-- Page
-- ============================================================================

local function layoutAll()
  local width = page.root:GetWidth()
  if type(width) ~= "number" or width < 1 then width = L.DEFAULT_CONTENT + 40 end
  fit(page.status, SMALL, width - 2 * L.PAD, L.STATUS_LINES)
  page.status:SetHeight(L.STATUS_HEIGHT)
  -- On a narrow page Confirm stands above Cancel, which leaves the text room.
  local stacked = width < L.STACK_BELOW
  page.confirmYes:ClearAllPoints()
  page.confirmYes:SetPoint("RIGHT", page.confirmBar, "RIGHT", stacked and 0 or -88, stacked and 13 or 0)
  page.confirmNo:ClearAllPoints()
  page.confirmNo:SetPoint("RIGHT", page.confirmBar, "RIGHT", 0, stacked and -13 or 0)
  fit(page.confirmText, "GameFontNormalSmall", width - 2 * L.PAD - (stacked and 88 or 176), L.CONFIRM_LINES)
  page.confirmText:SetHeight(L.CONFIRM_HEIGHT - 2)
  if page.titleText then fit(page.titleText, page.titleFont, width - 2 * L.PAD - (standalone and 40 or 0), 1) end
  for _, tab in ipairs(page.tabData) do layoutTab(tab) end
end

local function selectTab(index)
  cancelConfirm()
  page.current = index
  for i, tab in ipairs(page.tabData) do
    if i == index then tab.scroll:Show() else tab.scroll:Hide() end
    setEnabled(page.tabButtons[i], i ~= index)
  end
  Page.Refresh()
end

local function build(root, made, isStandalone, sequence)
  local function track(f) made[#made + 1] = f; return f end
  local t = { root = root, tabs = {}, tabData = {}, scrolls = {}, tabButtons = {} }
  -- Title: the template's title bar in the standalone window, else our own line.
  local tabsY
  if isStandalone then
    if root.TitleText then
      t.title = root.TitleText
      t.title:SetText(("%s %s"):format(Page.NAME, ns.VERSION))
    else
      t.title = root:CreateFontString(nil, "OVERLAY", NORMAL)
      t.title:SetPoint("TOP", root, "TOP", 0, -5)
      t.title:SetText(("%s %s"):format(Page.NAME, ns.VERSION))
      singleLine(t.title)
      t.titleText, t.titleFont = t.title, NORMAL
    end
    tabsY = -30
  else
    t.title = root:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    t.title:SetPoint("TOPLEFT", root, "TOPLEFT", L.PAD, -12)
    t.title:SetJustifyH("LEFT")
    t.title:SetText(("%s %s"):format(Page.NAME, ns.VERSION))
    singleLine(t.title)
    t.titleText, t.titleFont = t.title, "GameFontNormalLarge"
    tabsY = -38
  end
  local tabX = L.PAD
  for i, name in ipairs(Page.TABS) do
    local b = track(newButton(root, name, Page.TAB_WIDTHS[i], 22, function() selectTab(i) end))
    b:SetPoint("TOPLEFT", root, "TOPLEFT", tabX, tabsY)
    tabX = tabX + Page.TAB_WIDTHS[i] + 4
    t.tabButtons[i] = b
    local tab = newTab(root, i, tabsY - 28, sequence)
    track(tab.scroll)
    t.tabData[i], t.tabs[i], t.scrolls[i] = tab, tab.child, tab.scroll
  end
  page = t -- builders below reach `page` for status and confirmations
  buildGeneral(t.tabData[1])
  buildGear(t.tabData[2])
  buildCrafting(t.tabData[3])
  buildLists(t.tabData[3])
  buildAdvanced(t.tabData[4])

  -- Fixed bottom area: the confirmation bar (or, while selling, the lock
  -- notice) above the status line.
  t.confirmBar = track(CreateFrame("Frame", nil, root))
  t.confirmBar:SetPoint("BOTTOMLEFT", root, "BOTTOMLEFT", L.PAD, L.CONFIRM_Y)
  t.confirmBar:SetPoint("BOTTOMRIGHT", root, "BOTTOMRIGHT", -L.PAD, L.CONFIRM_Y)
  t.confirmBar:SetHeight(L.CONFIRM_HEIGHT)
  t.confirmText = t.confirmBar:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
  t.confirmText:SetPoint("TOPLEFT", t.confirmBar, "TOPLEFT", 0, 0)
  t.confirmText:SetJustifyH("LEFT")
  if t.confirmText.SetJustifyV then t.confirmText:SetJustifyV("TOP") end
  local yes = track(newButton(t.confirmBar, "Confirm", 82, 22, doConfirm))
  local no = track(newButton(t.confirmBar, "Cancel", 82, 22, function()
    cancelConfirm()
    setStatus("Cancelled; nothing was changed.")
  end))
  t.confirmYes, t.confirmNo = yes, no
  t.confirmBar:Hide()

  t.lockText = root:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
  t.lockText:SetPoint("BOTTOMLEFT", root, "BOTTOMLEFT", L.PAD, L.CONFIRM_Y)
  t.lockText:SetPoint("BOTTOMRIGHT", root, "BOTTOMRIGHT", -L.PAD, L.CONFIRM_Y)
  t.lockText:SetHeight(L.LINE[SMALL])
  t.lockText:SetJustifyH("LEFT")
  singleLine(t.lockText)
  t.lockText:SetText("")

  t.status = root:CreateFontString(nil, "OVERLAY", SMALL)
  t.status:SetPoint("BOTTOMLEFT", root, "BOTTOMLEFT", L.PAD, L.STATUS_Y)
  t.status:SetJustifyH("LEFT")
  if t.status.SetJustifyV then t.status:SetJustifyV("TOP") end
  t.status:SetText("")
  return t
end

--- Builds the page into `root` once; a failure publishes nothing and hides
--- whatever it made. Returns true when the page is ready.
local function create(root, isStandalone)
  local made = {}
  buildSequence = buildSequence + 1
  local ok, built = pcall(build, root, made, isStandalone, buildSequence)
  if ok and built then
    page = built
    selectTab(1)
    return true
  end
  page = nil
  for _, f in ipairs(made) do
    if type(f) == "table" and type(f.Hide) == "function" then pcall(f.Hide, f) end
  end
  return false
end

--- Redraws every control from the saved settings (after any change, on show,
--- and when a merchant opens or closes or a sale starts or stops), then lays
--- the rows out again.
function Page.Refresh()
  if not page or not shown(page.root) then return end
  local ok, err = pcall(function()
    local locked = busy()
    -- Unlock first: a few refreshers then disable controls that cannot apply
    -- (prune without a current preview, merchant preview with no merchant).
    for _, tab in ipairs(page.tabData) do
      if not locked then
        for _, widget in ipairs(tab.mutators) do setEnabled(widget, true) end
      end
      for _, refresh in ipairs(tab.refreshers) do refresh() end
      if locked then
        for _, widget in ipairs(tab.mutators) do setEnabled(widget, false) end
      end
    end
    if locked then cancelConfirm() end
    withdrawIfChanged()
    page.lockText:SetText(locked and "A sale is running: settings are locked until it finishes." or "")
    if locked then page.lockText:Show() else page.lockText:Hide() end
    layoutAll()
  end)
  if not ok then setStatus("The page could not be fully redrawn: " .. tostring(err)) end
end

local function hooksFor(root)
  root.OnRefresh = function() Page.Refresh() end
  root.OnCommit = function() end
  -- The Settings panel's Defaults button: AVB keeps its settings; resets are
  -- explicit buttons with a confirmation.
  root.OnDefault = function()
    setStatus("AVB settings were not changed. Use the reset buttons on the Advanced tab.")
  end
  root:SetScript("OnShow", safe(function() Page.Refresh() end))
  root:SetScript("OnHide", function() cancelConfirm() end)
end

--- Registers the page with Settings > AddOns when the client has that API.
function Page.Register()
  if category or standalone then return category ~= nil end
  if type(Settings) ~= "table" or type(Settings.RegisterCanvasLayoutCategory) ~= "function"
    or type(Settings.RegisterAddOnCategory) ~= "function" or type(CreateFrame) ~= "function" then
    return false
  end
  local root
  local ok = pcall(function()
    root = CreateFrame("Frame")
    root:Hide()
    root.name = Page.NAME
    if not create(root, false) then error("page build failed") end
    hooksFor(root)
    local registered = Settings.RegisterCanvasLayoutCategory(root, Page.NAME)
    Settings.RegisterAddOnCategory(registered)
    category = registered
  end)
  if not ok then
    category = nil
    page = nil
    if root then pcall(root.Hide, root) end
  end
  return ok
end

local function categoryID()
  if type(category) ~= "table" then return nil end
  if type(category.GetID) == "function" then
    local ok, id = pcall(category.GetID, category)
    if ok and id ~= nil then return id end
  end
  return category.ID
end

--- The standalone window's height: as tall as the default layout wants, but
--- never taller than the screen allows (the tabs scroll instead).
local function standaloneHeight()
  local screen = 768
  if type(UIParent.GetHeight) == "function" then
    local ok, h = pcall(UIParent.GetHeight, UIParent)
    if ok and type(h) == "number" and h > 0 then screen = h end
  end
  return math.max(300, math.min(640, math.floor(screen - 60)))
end
Page.StandaloneHeight = standaloneHeight

local function openStandalone()
  if type(CreateFrame) ~= "function" or type(UIParent) ~= "table" then return false end
  if not page then
    local root
    local ok = pcall(function()
      root = CreateFrame("Frame", nil, UIParent, "BasicFrameTemplateWithInset")
      root:SetSize(L.STANDALONE_WIDTH, standaloneHeight())
      root:SetPoint("CENTER", UIParent, "CENTER", 0, 0)
      root:SetFrameStrata("DIALOG")
      root:SetClampedToScreen(true)
      root:Hide()
      if not create(root, true) then error("page build failed") end
      hooksFor(root)
      standalone = true
    end)
    if not ok then
      page = nil
      if root then pcall(root.Hide, root) end
      return false
    end
  end
  if shown(page.root) then
    page.root:Hide()
  else
    page.root:SetHeight(standaloneHeight())
    page.root:Show()
    Page.Refresh()
  end
  return true
end

--- Opens the page: the Settings category when registered, else a standalone
--- window. Not in combat, where the Settings panel is restricted.
function Page.Open()
  if type(InCombatLockdown) == "function" then
    local ok, inCombat = pcall(InCombatLockdown)
    if not ok or inCombat then
      ns.print("The settings page cannot open during combat. Try again after combat, or use the /avb commands.")
      return false
    end
  end
  if not category and not standalone then Page.Register() end
  local id = categoryID()
  if id ~= nil and type(Settings) == "table" and type(Settings.OpenToCategory) == "function" then
    local ok = pcall(Settings.OpenToCategory, id)
    if ok then
      Page.Refresh()
      return true
    end
  end
  if category then
    ns.print("The Settings panel could not be opened; use Settings > AddOns > " .. Page.NAME .. ", or /avb help.")
    return false
  end
  if openStandalone() then return true end
  ns.print("The settings page is unavailable on this client; /avb help lists every setting as a command.")
  return false
end

--- For tests and diagnostics: the built page, its category and whether it is standalone.
function Page.State()
  return page, category, standalone
end

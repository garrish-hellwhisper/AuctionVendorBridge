-- Per-stack sacrifice limit: how much estimated auction proceeds one stack may
-- give up by being sold to a merchant instead.
--
--   unitNet   = auction price - floor(auction price * 5 / 100)   (Pricing.Net)
--   delta     = max(0, (unitNet - unitVendor) * stackCount)
--   sell when delta <= limit
--
-- Limit modes (all values in copper):
--   cash  (default): clamp(floor(money * cashBasisPoints / 10000), min, max)
--                    with money = copper carried now (GetMoney, not the bank)
--   level:           clamp(level * levelCopper, min, max)
--   fixed:           fixedCopper
-- Defaults: cash 20 basis points (0.20%, money / 500), level 25c per level,
-- min 1s, max 50s, fixed 10s. Money and level are read on every evaluation;
-- if they cannot be read, there is no limit and nothing sells.
--
-- Optional relative cap (off by default): with relativePercent > 0, a stack
-- also needs (unitNet - unitVendor) * 100 <= unitNet * relativePercent.

local _, ns = ...

local Threshold = {}
ns.Threshold = Threshold

local SETTING_KEYS = { "cashBasisPoints", "levelCopper", "fixedCopper", "thresholdMin", "thresholdMax",
  "relativePercent", "materialPercent", "materialFloor", "materialCeiling", "materialActiveCopper" }

local function settingsValid(db)
  if not ns.THRESHOLD_MODES[db.thresholdMode] then return false end
  for _, key in ipairs(SETTING_KEYS) do
    local n, limits = ns.toInteger(db[key]), ns.LIMITS[key]
    if not n or n < limits[1] or n > limits[2] then return false end
  end
  if type(db.materialSell) ~= "boolean" or type(db.materialActiveHold) ~= "boolean" then return false end
  return db.thresholdMin <= db.thresholdMax and db.materialFloor <= db.materialCeiling
end

--- Returns the current limit as a table { copper, mode, raw, money | level,
--- min, max }, or nil and a reason.
function Threshold.Compute()
  local db = ns.db
  if not settingsValid(db) then return nil, "limit settings are invalid" end
  local mode = db.thresholdMode
  local r = { mode = mode }
  if mode == "fixed" then
    r.raw, r.copper = db.fixedCopper, db.fixedCopper
    return r
  end
  local raw
  if mode == "cash" then
    local money, why = ns.Api.Money()
    if not money then return nil, why end
    r.money = money
    raw = math.floor(money * db.cashBasisPoints / 10000)
  else
    local level, why = ns.Api.PlayerLevel()
    if not level then return nil, why end
    r.level = level
    raw = level * db.levelCopper
  end
  r.raw, r.min, r.max = raw, db.thresholdMin, db.thresholdMax
  r.copper = ns.clamp(raw, r.min, r.max)
  return r
end

--- Formats basis points as a percentage, e.g. 20 -> "0.20%".
function Threshold.FormatBasisPoints(bp)
  return ("%d.%02d%%"):format(math.floor(bp / 100), bp % 100)
end

--- One-line description of a computed limit.
function Threshold.Describe(r)
  local db = ns.db
  local money = ns.formatMoney
  local text
  if r.mode == "fixed" then
    text = ("%s per stack (fixed)"):format(money(r.copper))
  elseif r.mode == "cash" then
    text = ("%s per stack (cash: %s of %s carried = %s, kept within %s-%s)"):format(money(r.copper),
      Threshold.FormatBasisPoints(db.cashBasisPoints), money(r.money), money(r.raw), money(r.min), money(r.max))
  else
    text = ("%s per stack (level: %s x level %d = %s, kept within %s-%s)"):format(money(r.copper),
      money(db.levelCopper), r.level, money(r.raw), money(r.min), money(r.max))
  end
  if r.cap and r.cap < r.computed then
    text = ("%s per stack (capped at the run's starting limit; now %s)"):format(money(r.copper), text)
  end
  if db.relativePercent > 0 then
    text = text .. (", and at most %d%% of each unit's AH net"):format(db.relativePercent)
  end
  return text
end

--- The limit for a decision, never above `cap` (copper) when one is given:
--- a run cannot sell more because money was earned after it started.
function Threshold.Effective(cap)
  local r, why = Threshold.Compute()
  if not r then return nil, why end
  r.computed = r.copper
  if cap then
    r.cap = cap
    if cap < r.copper then r.copper = cap end
  end
  return r
end

--- The replacement-loss limit for a crafting material, never above the main
--- (already capped) limit: outgrown materials get
--- clamp(floor(main * materialPercent / 100), materialFloor, materialCeiling);
--- active materials (only when not held) get materialActiveCopper.
function Threshold.MaterialLimit(limit, tier)
  local db = ns.db
  local value
  if tier == "active" then
    value = db.materialActiveCopper
  else
    value = ns.clamp(math.floor(limit.copper * db.materialPercent / 100), db.materialFloor, db.materialCeiling)
  end
  if value > limit.copper then value = limit.copper end
  return value
end

--- Describes the material limit for a given main limit.
function Threshold.DescribeMaterial(limit)
  local db, money = ns.db, ns.formatMoney
  return ("%s per stack (%d%% of the %s limit, kept within %s-%s, never above it)"):format(
    money(Threshold.MaterialLimit(limit, "outgrown")), db.materialPercent, money(limit.copper),
    money(db.materialFloor), money(db.materialCeiling))
end

--- Applies the rule to one stack. Returns sells, delta (copper).
function Threshold.Judge(limit, unitNet, unitVendor, count)
  local perUnit = unitNet - unitVendor
  if perUnit < 0 then perUnit = 0 end
  local delta = perUnit * count
  if delta ~= delta or delta == math.huge then return false, delta end
  if delta > limit.copper then return false, delta end
  local pct = ns.db.relativePercent
  if pct > 0 and perUnit * 100 > unitNet * pct then return false, delta, "relative" end
  return true, delta
end

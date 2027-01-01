-- Auctionator price lookups.
--
-- Auctionator.API.v1 (Auctionator 357, Source/API/v1) offers:
--   GetAuctionPriceByItemLink(callerID, link) -> GetFirstPrice(dbKeys): the
--     first key in DBKeyFromLink(link) that has a price, or the basic key.
--   GetAuctionAgeByItemLink(callerID, link) -> GetPriceAge(dbKeys[1]), or
--     dbKeys[1] then dbKeys[2] when there are more than two keys.
--   GetAuctionPriceByItemID / GetAuctionAgeByItemID(callerID, itemID) -> the
--     exact key tostring(itemID).
-- So the link price and the link age can come from different database keys.
-- The item ID methods always read the same key. A price is used only when:
--   * all four lookups succeed and return valid numbers,
--   * the link and item ID lookups agree on both price and age, which pins
--     the price to the exact item-ID key whose age was read,
--   * that age is within the configured number of scan days.
-- Ages are whole scan-day buckets (days since Auctionator's SCAN_DAY_0), not
-- hours: age 0 means "seen in the current bucket" and can be almost a day old.
-- Anything else is "unknown" and the item is held.
--
-- Gear whose quote passes all that but is too old may be judged on a
-- conservative estimate from the same key's earlier scan days instead
-- (Pricing.History, 1.22.0; Rules.lua decides when).

local _, ns = ...

local Pricing = {}
ns.Pricing = Pricing

Pricing.REQUIRED = {
  "GetAuctionPriceByItemLink",
  "GetAuctionAgeByItemLink",
  "GetAuctionPriceByItemID",
  "GetAuctionAgeByItemID",
}

--- Returns the Auctionator v1 API table, or `nil` and a reason.
function Pricing.GetApi()
  if type(Auctionator) ~= "table" then return nil, "Auctionator is not loaded" end
  local api = type(Auctionator.API) == "table" and Auctionator.API.v1
  if type(api) ~= "table" then return nil, "Auctionator.API.v1 is missing" end
  for _, name in ipairs(Pricing.REQUIRED) do
    if type(api[name]) ~= "function" then return nil, "Auctionator.API.v1." .. name .. " is missing" end
  end
  return api
end

local function call(api, name, arg)
  local ok, value = pcall(api[name], ns.CALLER_ID, arg)
  if not ok then return false, tostring(value) end
  return true, value
end

local function validPrice(value)
  local n = ns.toInteger(value)
  return n ~= nil and n > 0 and n or nil
end

local function validAge(value)
  local n = ns.toInteger(value)
  return n ~= nil and n >= 0 and n or nil
end

--- The seller's share of an auction at `price` copper. The cut is rounded
--- down so the net is never understated: rounding errors favor keeping.
function Pricing.Net(price)
  return price - math.floor(price * ns.AH_CUT_PERCENT / 100)
end

--- Looks up the fresh per-unit auction price for an item.
--- Returns a result table: `ok` with `price` and `age` when the price can be
--- used, otherwise `ok = false` with a `code` and `detail`. Raw lookup values
--- are always included for diagnostics.
--- @param itemID integer
--- @param link string
--- @param maxAgeDays integer
function Pricing.Lookup(itemID, link, maxAgeDays)
  local result = { ok = false }

  local api, missing = Pricing.GetApi()
  if not api then
    result.code, result.detail = "auctionator-missing", missing
    return result
  end

  local calls = {
    { "linkPrice", "GetAuctionPriceByItemLink", link },
    { "linkAge", "GetAuctionAgeByItemLink", link },
    { "idPrice", "GetAuctionPriceByItemID", itemID },
    { "idAge", "GetAuctionAgeByItemID", itemID },
  }
  for _, c in ipairs(calls) do
    local ok, value = call(api, c[2], c[3])
    if not ok then
      result.code, result.detail = "auctionator-error", c[2] .. " failed: " .. value
      return result
    end
    result[c[1]] = value
  end

  local linkPrice, idPrice = result.linkPrice, result.idPrice
  local linkAge, idAge = result.linkAge, result.idAge

  if linkPrice == nil and idPrice == nil then
    result.code, result.detail = "no-price", "Auctionator has no price for this item"
    return result
  end
  if not validPrice(linkPrice) or not validPrice(idPrice) then
    result.code, result.detail = "bad-price", "price missing or not a positive whole number of copper"
    return result
  end
  if linkAge == nil or idAge == nil then
    result.code, result.detail = "no-age", "Auctionator has no scan age for this price"
    return result
  end
  if not validAge(linkAge) or not validAge(idAge) then
    result.code, result.detail = "bad-age", "scan age is not a non-negative whole number of days"
    return result
  end
  if linkPrice ~= idPrice then
    result.code = "key-mismatch"
    result.detail = "link price differs from the item ID price, so its age cannot be matched to it"
    return result
  end
  if linkAge ~= idAge then
    result.code = "key-mismatch"
    result.detail = "link age differs from the item ID age, so they may come from different keys"
    return result
  end
  if idAge > maxAgeDays then
    result.code = "stale"
    result.detail = ("last seen %d scan day(s) ago, limit is %d"):format(idAge, maxAgeDays)
    return result
  end

  result.ok = true
  result.price = idPrice
  result.age = idAge
  result.net = Pricing.Net(idPrice)
  return result
end

--- Looks up a random-suffix item's price from Auctionator's own key for that
--- suffix, never from the item ID. Auctionator 357 on WoW Forever
--- (Source/Utilities/DBKeyFromLink.lua) keys such a link as
--- { "gr:<itemID>:<suffix index>", "<itemID>" }; its v1 link price is the
--- first key with a price (the item ID's when the suffix has none), and its
--- link age reads the first key only. So:
---   * Auctionator.Utilities.DBKeyFromLink must answer at once with exactly
---     those two keys (Auctionator internals, guarded; anything else holds);
---   * Auctionator.Database:GetPrice and :GetPriceAge on the suffix key must
---     give a valid price and age (no suffix price: held, the item-ID price
---     is never used);
---   * the public v1 link price and age must equal them, which proves v1
---     reads the suffix key for this link;
---   * the age must be within `maxAgeDays`.
--- Returns a result table as Pricing.Lookup does, plus `key`.
function Pricing.SuffixLookup(itemID, link, maxAgeDays)
  local result = { ok = false, suffix = true }
  local api, missing = Pricing.GetApi()
  if not api then
    result.code, result.detail = "auctionator-missing", missing
    return result
  end
  local utilities = type(Auctionator.Utilities) == "table" and Auctionator.Utilities
  local database = Auctionator.Database
  if not utilities or type(utilities.DBKeyFromLink) ~= "function" or type(database) ~= "table"
    or type(database.GetPrice) ~= "function" or type(database.GetPriceAge) ~= "function" then
    result.code, result.detail = "suffix-unverified", "Auctionator's suffix keys cannot be read in this version"
    return result
  end
  local keys
  local okKeys = pcall(utilities.DBKeyFromLink, link, function(found) keys = found end)
  local base = tostring(itemID)
  if not okKeys or type(keys) ~= "table" then
    result.code, result.detail = "suffix-unverified", "Auctionator has not keyed this item yet (try again)"
    return result
  end
  local suffixKey = keys[1]
  if #keys ~= 2 or keys[2] ~= base or type(suffixKey) ~= "string"
    or suffixKey:sub(1, #base + 4) ~= "gr:" .. base .. ":" or #suffixKey <= #base + 4 then
    result.code, result.detail = "suffix-unverified", "Auctionator does not key this suffix on its own"
    return result
  end
  result.key = suffixKey
  local okPrice, price = pcall(database.GetPrice, database, suffixKey)
  local okAge, age = pcall(database.GetPriceAge, database, suffixKey)
  if not okPrice or not okAge then
    result.code, result.detail = "auctionator-error", "Auctionator's suffix price could not be read"
    return result
  end
  result.suffixPrice, result.suffixAge = price, age
  if price == nil then
    result.code, result.detail = "suffix-unpriced",
      "Auctionator has no price for this suffix (" .. suffixKey .. "); the item-ID price is not used"
    return result
  end
  if not validPrice(price) or not validAge(age) then
    result.code, result.detail = "bad-price", "suffix price or age missing or invalid"
    return result
  end
  for _, c in ipairs({ { "linkPrice", "GetAuctionPriceByItemLink" }, { "linkAge", "GetAuctionAgeByItemLink" } }) do
    local ok, value = call(api, c[2], link)
    if not ok then
      result.code, result.detail = "auctionator-error", c[2] .. " failed: " .. value
      return result
    end
    result[c[1]] = value
  end
  if result.linkPrice ~= price or result.linkAge ~= age then
    result.code, result.detail = "key-mismatch", "Auctionator's link price is not its suffix price"
    return result
  end
  if age > maxAgeDays then
    result.code = "stale"
    result.detail = ("last seen %d scan day(s) ago, limit is %d"):format(age, maxAgeDays)
    return result
  end
  result.ok = true
  result.price = validPrice(price)
  result.age = age
  result.net = Pricing.Net(result.price)
  return result
end

-- ============================================================================
-- Price history (1.22.0)
-- ============================================================================

-- Each scan day counts 2^(-age / HALF_LIFE), so a price 7 scan days old counts
-- half as much as today's. Dividing by the total weight hides how old the days
-- are, so the total must reach MIN_WEIGHT as well, over at least MIN_DAYS days.
Pricing.HISTORY = {
  HALF_LIFE = 7,
  WINDOW = 30,      -- scan days looked at, today's included
  MIN_DAYS = 3,
  MIN_WEIGHT = 1.5,
  MAX_ROWS = 400,   -- more than this is refused, not cut short
}

-- Today's scan day by Auctionator's own rule (Source/Database/Mixin.lua,
-- GetScanDay), or nil.
local function scanDay()
  local constants = Auctionator.Constants
  local zero = type(constants) == "table" and ns.toInteger(constants.SCAN_DAY_0)
  local now = type(time) == "function" and ns.toInteger(time())
  return zero and now and math.floor((now - zero) / 86400) or nil
end

--- The recency-weighted mean of `samples` ({ age, price } each), rounded up to
--- whole copper, and the total weight.
function Pricing.Weigh(samples)
  local sum, weight, highest = 0, 0, 0
  for _, s in ipairs(samples) do
    local w = 2 ^ (-s.age / Pricing.HISTORY.HALF_LIFE)
    sum, weight, highest = sum + w * s.price, weight + w, math.max(highest, s.price)
  end
  -- A mean never exceeds its highest price; floating-point dust could.
  return math.min(math.ceil(sum / weight), highest), weight
end

-- Fills `result` from the key's history. Returns nil, or a code and a reason.
-- Every row must be valid, in the window or not: one that cannot be read or
-- dated leaves the whole history in doubt.
local function readHistory(result)
  local key, price, age, H = result.key, result.last, result.age, Pricing.HISTORY
  local database = Auctionator.Database
  if type(database) ~= "table" or type(database.GetPriceHistory) ~= "function"
    or type(database.GetPrice) ~= "function" or type(database.GetPriceAge) ~= "function" then
    return "history-missing", "Auctionator's price history cannot be read in this version"
  end
  local today = scanDay()
  if not today then return "history-missing", "Auctionator's scan-day clock cannot be read in this version" end
  if database:GetPrice(key) ~= price or database:GetPriceAge(key) ~= age then
    return "history-mismatch", "the latest price or age is not this key's"
  end
  local rows = database:GetPriceHistory(key)
  if type(rows) ~= "table" then return "history-unreadable", "the price history is not a list" end
  local total = 0
  for _ in pairs(rows) do
    total = total + 1
    if total > H.MAX_ROWS then return "history-unreadable", ("more than %d scan days saved"):format(H.MAX_ROWS) end
  end
  local days, seen, newest = {}, {}, nil
  -- Auctionator sorts days as text, so the order is not relied on.
  for i = 1, total do
    local row = rows[i]
    local day = type(row) == "table" and type(row.rawDay) == "string" and row.rawDay:match("^[1-9]%d*$")
    day = day and tonumber(day)
    local low, high = validPrice(day and row.minSeen), validPrice(day and row.maxSeen)
    if not low or not high or low > high then
      return "history-unreadable", "a saved scan day has no valid date or price"
    end
    if day > today then return "history-unreadable", "a saved scan day is in the future" end
    if seen[day] then return "history-unreadable", "a scan day is saved twice" end
    seen[day] = true
    local entry = { day = day, age = today - day, price = low, high = high }
    if not newest or day > newest.day then newest = entry end
    if entry.age < H.WINDOW then days[#days + 1] = entry end
  end
  if newest and (newest.age ~= age or price < newest.price or price > newest.high) then
    return "history-mismatch", "its newest scan day does not match the latest price and age"
  end
  result.days = #days
  if #days < H.MIN_DAYS then
    return "history-sparse", ("only %s with a price in the last %d, needs %d"):format(
      ns.count(#days, "scan day"), H.WINDOW, H.MIN_DAYS)
  end
  table.sort(days, function(a, b) return a.day > b.day end)
  result.estimate, result.weight = Pricing.Weigh(days)
  if result.weight < H.MIN_WEIGHT then
    return "history-old", ("its %d scan days are too old: recency weight %s, needs %s"):format(#days,
      Pricing.WeightText(result.weight), Pricing.WeightText(H.MIN_WEIGHT))
  end
  local parts = { key, price, age, today }
  for _, d in ipairs(days) do parts[#parts + 1] = d.day .. ":" .. d.price .. ":" .. d.high end
  result.id = table.concat(parts, "|")
end

--- A recency weight as text, never rounded up to a limit it misses.
function Pricing.WeightText(weight)
  return ("%.2f"):format(math.floor(weight * 100) / 100)
end

--- An estimate for a key whose accepted latest quote (`price`, `age`) is too
--- old, from Auctionator's saved lowest price of each scan day for that same
--- key. Those are listings seen in scans, not sales; how many were listed is
--- not used. Auctionator.Database:GetPriceHistory is internal to Auctionator,
--- so it is guarded and only read.
--- Returns a table: `ok`, `price` (the higher of the latest price and the
--- weighted mean) and `net`, or `code` and `detail`; with them `key`, `last`,
--- `age`, and when known `days`, `weight`, `estimate`. `id` names every input,
--- so an equal `id` means nothing at all changed.
function Pricing.History(key, price, age)
  local result = { ok = false, key = key, last = price, age = age }
  local read, code, detail = pcall(readHistory, result)
  if not read then code, detail = "history-unreadable", "Auctionator's price history could not be read" end
  if code then
    result.code, result.detail = code, detail
    return result
  end
  result.ok = true
  result.price = math.max(price, result.estimate)
  result.net = Pricing.Net(result.price)
  return result
end

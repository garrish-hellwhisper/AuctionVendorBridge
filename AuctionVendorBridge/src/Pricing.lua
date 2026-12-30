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

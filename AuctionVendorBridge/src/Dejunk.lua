-- Read-only Dejunk interop.
--
-- Dejunk's public API is `DejunkApi:IsJunk(bag, slot)` and
-- `DejunkApi:AddListener(fn)`. Nothing else is touched: this addon never
-- calls Dejunk's internals, never reads or writes its saved variables, and
-- never changes its lists.
--
-- What the API can and cannot tell us:
--   * IsJunk == true: Dejunk would sell or destroy the item, so this addon
--     leaves it to Dejunk.
--   * IsJunk == false proves nothing about Dejunk's exclusion lists, so the
--     owner protects items with this addon's own keep list.
--   * There is no public "Dejunk is selling" signal, so a safe handoff on the
--     same merchant visit cannot be verified. See Seller for the policy.

local _, ns = ...

local Dejunk = {}
ns.Dejunk = Dejunk

local listenerRemover = nil

--- Returns true when Dejunk is loaded, whether or not its API is usable.
function Dejunk.IsLoaded()
  if type(DejunkApi) == "table" then return true end
  return ns.Api.IsAddOnLoaded("Dejunk")
end

function Dejunk.HasApi()
  return type(DejunkApi) == "table" and type(DejunkApi.IsJunk) == "function"
end

--- Returns true or false, or `nil` and a reason when Dejunk is loaded but
--- cannot answer. Returns false when Dejunk is not loaded.
function Dejunk.IsJunk(bag, slot)
  if not Dejunk.IsLoaded() then return false end
  if not Dejunk.HasApi() then return nil, "Dejunk is loaded but DejunkApi:IsJunk is unavailable" end
  local ok, result = pcall(DejunkApi.IsJunk, DejunkApi, bag, slot)
  if not ok then return nil, "DejunkApi:IsJunk failed: " .. tostring(result) end
  return result == true
end

--- Subscribes to Dejunk's bag and state events so the seller can tell when
--- the bags have gone quiet. Safe to call more than once.
function Dejunk.Listen(onActivity)
  if listenerRemover or not (type(DejunkApi) == "table" and type(DejunkApi.AddListener) == "function") then
    return false
  end
  local ok, remover = pcall(DejunkApi.AddListener, DejunkApi, function() onActivity() end)
  if ok and type(remover) == "function" then
    listenerRemover = remover
    return true
  end
  return false
end

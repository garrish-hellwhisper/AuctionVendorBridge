-- Optional quest protection from Polestar's public API.
--
-- Polestar documents `Polestar.API` (docs/API.md) as the only part of its
-- global table other addons may rely on; `Polestar.API.version` is 1 and new
-- calls are added without raising it. `Polestar.API.IsItemNeeded(itemID)`
-- (added in Polestar 0.4.5) returns true when a quest in the log, or one ahead
-- in the guide being run, still needs the item. Per its docs, false means "not
-- known to be needed", not "safe to part with": it is also false while
-- Polestar's quest database is not loaded. So:
--   true                          -> hold the item;
--   an error or a non-boolean     -> hold the item (Polestar is there but cannot answer);
--   false                         -> no extra hold (every other check still applies);
--   Polestar absent, no API, another API version, or no IsItemNeeded
--                                 -> unavailable: no extra hold, reported in /avb status.
-- Polestar's private Engine functions (kept guide items, material rows) are
-- not used.

local _, ns = ...

local PolestarBridge = {}
ns.Polestar = PolestarBridge

PolestarBridge.SUPPORTED_VERSION = 1

local function api()
  local addon = rawget(_G, "Polestar")
  if type(addon) ~= "table" then return nil, "absent", "Polestar is not loaded" end
  local public = addon.API
  if type(public) ~= "table" then
    return nil, "unavailable", "Polestar is loaded but has no Polestar.API (an older Polestar?)"
  end
  if public.version ~= PolestarBridge.SUPPORTED_VERSION then
    return nil, "unavailable", ("Polestar.API version %s is not the supported version 1"):format(
      tostring(public.version))
  end
  if type(public.IsItemNeeded) ~= "function" then
    return nil, "unavailable", "Polestar.API.IsItemNeeded is missing (it arrived in Polestar 0.4.5)"
  end
  return public, "ready", "Polestar.API v1 IsItemNeeded available"
end

--- Returns "ready" | "absent" | "unavailable" | "off", and a description.
function PolestarBridge.State()
  if not ns.db.polestar then return "off", "Polestar quest check turned off (/avb polestar on)" end
  local _, state, text = api()
  return state, text
end

--- Asks Polestar about an item. Returns true / false, or nil and a reason with
--- state "error" (Polestar there but failing) or the unavailable state.
function PolestarBridge.IsItemNeeded(itemID)
  if not ns.db.polestar then return nil, "turned off", "off" end
  local public, state, text = api()
  if not public then return nil, text, state end
  local ok, value = pcall(public.IsItemNeeded, itemID)
  if not ok then return nil, "Polestar.API.IsItemNeeded failed: " .. tostring(value), "error" end
  if type(value) ~= "boolean" then return nil, "Polestar.API.IsItemNeeded gave no true/false answer", "error" end
  return value
end

--- Whether Polestar is loaded at all (its own grey selling and repairs run
--- separately from this addon; no public "busy" signal exists).
function PolestarBridge.IsLoaded()
  return type(rawget(_G, "Polestar")) == "table"
end

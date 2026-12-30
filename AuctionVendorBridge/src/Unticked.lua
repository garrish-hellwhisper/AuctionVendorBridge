-- Items the owner unticked in a review, remembered between visits (1.18.0).
--
-- Saved per character by item ID: ns.db.unticked[character][itemID] = name.
-- The item ID covers every stack and every version of an item (counts, random
-- suffixes, enchants, link levels), because none of those identify it safely
-- after a relog, a split, a merge or a level. That holds more than one stack
-- on purpose; the owner ticks what may sell. An entry goes away only when the
-- owner ticks or includes the item again: never by age, sale or an empty bag.
--
-- It can only leave stacks unticked. It never offers, ticks or sells anything,
-- and it is separate from the keep list, which removes an item from reviews.
--
-- Whatever cannot be read counts as unticked:
--   * ns.db.untickedLost marks saved data that was damaged (ns.normalizeDb):
--     every stack starts unticked until the owner includes all, confirmed;
--   * a character that cannot be named gets everything any character unticked,
--     and can neither save nor clear an entry.
-- Clearing is all or nothing: when it cannot be done for certain, nothing is
-- changed and the caller is told.

local _, ns = ...

local Unticked = {}
ns.Unticked = Unticked

-- Every damaged entry whose character is unknown.
Unticked.ANYONE = "*"

-- Calls `fn(key, mine)` for each saved character key that is, or may be, this
-- character. `mine`: certain enough to clear entries. The realm is not always
-- available, so "Name" and "Name-Realm" are matched with each other.
local function eachKey(set, fn)
  local own = ns.Api.CharacterKey()
  local bare = own and own:match("^[^-]+")
  for key in pairs(set) do
    if not own then
      fn(key, false)
    elseif key == own or key == bare then
      fn(key, true)
    elseif own == bare and key:sub(1, #own + 1) == own .. "-" then
      fn(key, false)
    end
  end
  return own
end

--- Whether damaged saved data leaves every stack of this character unticked.
function Unticked.Lost()
  local lost, result = ns.db.untickedLost, false
  local own = eachKey(lost, function(key) if lost[key] then result = true end end)
  if lost[Unticked.ANYONE] and not (own and lost[own] == false) then result = true end
  return result
end

--- Whether the item is remembered as unticked, or may be.
function Unticked.Holds(itemID)
  if Unticked.Lost() then return true end
  local set, held = ns.db.unticked, false
  eachKey(set, function(key) if set[key][itemID] ~= nil then held = true end end)
  return held
end

--- Remembers the item. Returns false when the character cannot be named.
function Unticked.Add(item)
  local own = ns.Api.CharacterKey()
  if not own then return false end
  local set = ns.db.unticked
  set[own] = set[own] or {}
  set[own][item.itemID] = ns.cleanName(item.link:match("|h%[(.-)%]|h")) or true
  return true
end

--- Whether every entry that holds the item is certainly this character's.
function Unticked.CanClear(itemID)
  local set, sure = ns.db.unticked, true
  eachKey(set, function(key, mine) if set[key][itemID] ~= nil and not mine then sure = false end end)
  return sure
end

--- Forgets the item. Returns whether nothing holds it now. When that cannot be
--- done for certain (or saved data is damaged), nothing changes.
function Unticked.Clear(itemID)
  if not Unticked.Holds(itemID) then return true end
  if Unticked.Lost() or not Unticked.CanClear(itemID) then return false end
  local set = ns.db.unticked
  eachKey(set, function(key, mine)
    if not mine then return end
    set[key][itemID] = nil
    if next(set[key]) == nil then set[key] = nil end
  end)
  return not Unticked.Holds(itemID)
end

--- Whether every damage mark that counts here is certainly this character's.
function Unticked.CanClearLost()
  local lost, sure = ns.db.untickedLost, true
  eachKey(lost, function(key, mine) if lost[key] and not mine then sure = false end end)
  return sure
end

--- The owner accepted that entries were lost: end the damaged state for this
--- character. Entries that could be read stay. Returns whether it ended; when
--- that cannot be done for certain, nothing changes.
function Unticked.ClearLost()
  if not Unticked.CanClearLost() then return false end
  local lost = ns.db.untickedLost
  local own = eachKey(lost, function(key, mine) if mine then lost[key] = nil end end)
  if own and lost[Unticked.ANYONE] then lost[own] = false end
  return not Unticked.Lost()
end

--- What this character has remembered: { id, name? } each, by item ID.
function Unticked.List()
  local set, names, out = ns.db.unticked, {}, {}
  eachKey(set, function(key)
    for id, name in pairs(set[key]) do names[id] = type(name) == "string" and name or names[id] or false end
  end)
  for id, name in pairs(names) do out[#out + 1] = { id = id, name = name or nil } end
  table.sort(out, function(a, b) return a.id < b.id end)
  return out
end

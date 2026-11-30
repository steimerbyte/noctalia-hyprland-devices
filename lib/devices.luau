--!nonstrict
-- Device names, the touchpad heuristic, and the online/offline row list.
-- Plain Lua 5.1 syntax so `luac -p` and the test harness can read it.

local M = {}

local TOUCHPAD_HINTS = {
  "touchpad",
  "touch pad",
  "touch-pad",
  "trackpad",
  "synaptics",
  "elantech",
}

local SIBLING = {
  ["-mouse"] = "-touchpad",
  ["-touchpad"] = "-mouse",
}

-- Hyprland turns spaces in device names into dashes. Do the same, so a name
-- typed into the state file still matches the live device.
function M.normalizeName(raw)
  if type(raw) ~= "string" then return nil, "device name must be a string" end
  local name = raw:gsub("^%s+", ""):gsub("%s+$", "")
  if name == "" then return nil, "device name is empty" end
  name = name:gsub("%s+", "-")
  if #name > 256 then return nil, "device name is too long" end
  if name:find("%c") then return nil, "device name contains control characters" end
  return name
end

-- A hint only. The user can override it per device in the state.
function M.classify(name)
  local lower = tostring(name):lower()
  for _, hint in ipairs(TOUCHPAD_HINTS) do
    if lower:find(hint, 1, true) then return "touchpad" end
  end
  return "mouse"
end

function M.effectiveKind(name, manual)
  if manual == "touchpad" or manual == "mouse" then return manual end
  return M.classify(name)
end

-- One row per device: live mice first, saved-but-absent devices after them.
-- `saved` is the devices map from state.json or the draft.
function M.rows(live, saved)
  local byName = {}
  for _, device in ipairs(live or {}) do
    local name = M.normalizeName(device and device.name)
    if name ~= nil and byName[name] == nil then
      byName[name] = {
        name = name,
        address = type(device.address) == "string" and device.address or nil,
        online = true,
      }
    end
  end
  for rawName, entry in pairs(saved or {}) do
    local name = M.normalizeName(rawName)
    if name ~= nil then
      local row = byName[name]
      if row == nil then
        row = { name = name, online = false }
        byName[name] = row
      end
      row.saved = true
      row.kind = type(entry) == "table" and entry.kind or nil
    end
  end

  local list = {}
  for _, row in pairs(byName) do table.insert(list, row) end
  table.sort(list, function(a, b)
    if a.online ~= b.online then return a.online end
    return a.name < b.name
  end)

  -- The Elan touchpad has a -mouse and a -touchpad node. Flag it, never merge.
  for _, row in ipairs(list) do
    for suffix, other in pairs(SIBLING) do
      if #row.name > #suffix and row.name:sub(-#suffix) == suffix then
        local sibling = row.name:sub(1, #row.name - #suffix) .. other
        if byName[sibling] ~= nil then row.pair = sibling end
      end
    end
  end
  return list
end

return M

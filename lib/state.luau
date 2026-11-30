--!nonstrict
-- state.json: versioned, small, migrated defensively. The service is the only
-- writer; the panel reads the copy published as hd.saved.

local catalog = require("./catalog.luau")
local devices = require("./devices.luau")

local M = {}

M.VERSION = 1

function M.empty()
  return { version = M.VERSION, revision = "", devices = {}, lastBackup = nil }
end

-- Anything unknown or invalid is dropped with a warning instead of failing.
function M.migrate(raw)
  local state = M.empty()
  local warnings = {}
  if raw == nil then return state, warnings end
  if type(raw) ~= "table" then
    table.insert(warnings, "state.json is not an object; starting empty")
    return state, warnings
  end

  if type(raw.version) == "number" and raw.version > M.VERSION then
    table.insert(warnings, "state.json version " .. tostring(raw.version) .. " is newer; keeping what this version understands")
  end
  if type(raw.revision) == "string" then state.revision = raw.revision end

  if raw.devices ~= nil and type(raw.devices) ~= "table" then
    table.insert(warnings, "state.json devices is not an object; starting empty")
  elseif type(raw.devices) == "table" then
    for rawName, entry in pairs(raw.devices) do
      local name, nameErr = devices.normalizeName(rawName)
      if name == nil then
        table.insert(warnings, "dropped device " .. tostring(rawName) .. ": " .. tostring(nameErr))
      elseif type(entry) ~= "table" then
        table.insert(warnings, "dropped device " .. name .. ": entry is not an object")
      elseif state.devices[name] ~= nil then
        table.insert(warnings, "dropped duplicate device " .. name)
      else
        local settings = catalog.sanitizeSettings(entry.settings, warnings, name)
        local kind = entry.kind
        if kind ~= nil and kind ~= "mouse" and kind ~= "touchpad" then
          table.insert(warnings, name .. ": dropped invalid kind " .. tostring(kind))
          kind = nil
        end
        if next(settings) ~= nil or kind ~= nil then
          state.devices[name] = { settings = settings, kind = kind }
        end
      end
    end
  end

  local backup = raw.lastBackup
  if type(backup) == "table" then
    local prefix = backup.prefix
    if type(prefix) == "string" and prefix ~= "" then
      state.lastBackup = {
        id = type(backup.id) == "string" and backup.id or "",
        prefix = prefix,
        hadFile = backup.hadFile == true,
        at = type(backup.at) == "string" and backup.at or "",
      }
    else
      table.insert(warnings, "dropped lastBackup without a prefix")
    end
  elseif backup ~= nil then
    table.insert(warnings, "dropped lastBackup: not an object")
  end

  return state, warnings
end

return M

--!nonstrict
-- Read-only hyprctl access. Everything here takes the decoded JSON; the
-- callbacks live in the service.

local M = {}

function M.devicesArgv()
  return { "hyprctl", "devices", "-j" }
end

-- One process for all inherited values.
function M.optionsArgv(names)
  local parts = {}
  for _, name in ipairs(names or {}) do
    table.insert(parts, "j/getoption " .. name)
  end
  return { "hyprctl", "--batch", table.concat(parts, "; ") }
end

function M.errorsArgv()
  return { "hyprctl", "configerrors", "-j" }
end

-- `all` includes disabled outputs, which the monitor panel must show.
function M.monitorsArgv()
  return { "hyprctl", "monitors", "all", "-j" }
end

function M.kanshiStatusArgv()
  return { "kanshictl", "status" }
end

function M.kanshiReloadArgv()
  return { "kanshictl", "reload" }
end

function M.replArgv(code)
  return { "hyprctl", "repl", code }
end

function M.reloadArgv()
  return { "hyprctl", "reload" }
end

-- hyprctl devices -j -> array of { name, address } from .mice.
function M.parseDevices(stdout, decode)
  local value = decode(stdout)
  if type(value) ~= "table" or type(value.mice) ~= "table" then
    return nil, "unexpected hyprctl devices output"
  end
  local list = {}
  for _, device in ipairs(value.mice) do
    if type(device) == "table" and type(device.name) == "string" and device.name ~= "" then
      table.insert(list, {
        name = device.name,
        address = type(device.address) == "string" and device.address or nil,
      })
    end
  end
  return list
end

-- hyprctl --batch "j/getoption a; j/getoption b" -> { [option name] = value }.
-- An unset string option prints [[EMPTY]] and stays out, so the panel can
-- show "device default".
function M.parseOptions(stdout, decode)
  local values = {}
  for line in stdout:gmatch("[^\n]+") do
    if line:sub(1, 1) == "{" then
      local raw = decode(line)
      if type(raw) == "table" and type(raw.option) == "string" then
        local value = nil
        if raw.bool ~= nil then
          value = raw.bool
        elseif raw.float ~= nil then
          value = raw.float
        elseif raw.int ~= nil then
          value = raw.int
        elseif raw.str ~= nil and raw.str ~= "[[EMPTY]]" then
          value = raw.str
        end
        if value ~= nil then values[raw.option] = value end
      end
    end
  end
  return values
end

-- hyprctl monitors all -j -> one entry per connected output, disabled ones
-- included. width/height are the mode's pixel size; the logical size follows
-- from transform and scale (lib/monitor.luau:rect).
function M.parseMonitors(stdout, decode)
  local value = decode(stdout)
  if type(value) ~= "table" then return nil, "unexpected hyprctl monitors output" end
  local list = {}
  for _, monitor in ipairs(value) do
    if type(monitor) == "table" and type(monitor.name) == "string" and monitor.name ~= ""
      and monitor.name ~= "FALLBACK" then
      local modes = {}
      for _, mode in ipairs(type(monitor.availableModes) == "table" and monitor.availableModes or {}) do
        if type(mode) == "string" then table.insert(modes, mode) end
      end
      table.insert(list, {
        name = monitor.name,
        make = type(monitor.make) == "string" and monitor.make or "",
        model = type(monitor.model) == "string" and monitor.model or "",
        serial = type(monitor.serial) == "string" and monitor.serial or "",
        description = type(monitor.description) == "string" and monitor.description or "",
        disabled = monitor.disabled == true,
        x = tonumber(monitor.x) or 0,
        y = tonumber(monitor.y) or 0,
        width = tonumber(monitor.width) or 0,
        height = tonumber(monitor.height) or 0,
        refreshRate = tonumber(monitor.refreshRate) or 0,
        scale = tonumber(monitor.scale) or 1,
        transform = tonumber(monitor.transform) or 0,
        availableModes = modes,
      })
    end
  end
  table.sort(list, function(a, b) return a.name < b.name end)
  return list
end

-- kanshictl status -> profile name, or nil when nothing matches.
function M.parseKanshiStatus(stdout)
  local name = tostring(stdout or ""):match("Current profile:[ \t]*([^\n]*)")
  if name == nil then return nil end
  name = M.trim(name)
  if name == "" or name == "(none)" then return nil end
  return name
end

-- hyprctl configerrors -j is an array of strings; "" means clean.
function M.parseErrors(stdout, decode)
  local value = decode(stdout)
  if type(value) ~= "table" then return nil, "unexpected configerrors output" end
  local errors = {}
  for _, entry in ipairs(value) do
    if type(entry) == "string" and entry ~= "" then table.insert(errors, entry) end
  end
  return errors
end

function M.trim(text)
  return (tostring(text):gsub("^%s+", ""):gsub("%s+$", ""))
end

return M

--!nonstrict
-- The pointer fields of HL.DeviceSpec this plugin manages. Ranges come from
-- `hyprctl descriptions -j` on Hyprland 0.57.2. `fallback` names the global
-- option shown for an inherited row; it is never written by this plugin.

local devices = require("./devices.luau")

local M = {}

M.GROUPS = { "device", "speed", "scrolling", "buttons", "touchpad", "advanced" }

local options = {
  { key = "enabled", kind = "bool", group = "device" },

  { key = "sensitivity", kind = "float", min = -1, max = 1, step = 0.01, group = "speed",
    fallback = { mouse = "input:sensitivity", touchpad = "input:sensitivity" } },
  { key = "accel_profile", kind = "choice", choices = { "adaptive", "flat", "custom" }, group = "speed",
    fallback = { mouse = "input:accel_profile", touchpad = "input:accel_profile" } },
  { key = "scroll_factor", kind = "float", min = 0, max = 100, step = 0.05, group = "speed",
    fallback = { mouse = "input:scroll_factor", touchpad = "input:touchpad:scroll_factor" } },

  { key = "natural_scroll", kind = "bool", group = "scrolling",
    fallback = { mouse = "input:natural_scroll", touchpad = "input:touchpad:natural_scroll" } },
  { key = "scroll_method", kind = "choice", choices = { "2fg", "edge", "on_button_down", "no_scroll" }, group = "scrolling",
    fallback = { mouse = "input:scroll_method", touchpad = "input:scroll_method" } },
  { key = "scroll_button", kind = "int", min = 0, max = 300, group = "scrolling",
    fallback = { mouse = "input:scroll_button", touchpad = "input:scroll_button" } },
  { key = "scroll_button_lock", kind = "bool", group = "scrolling",
    fallback = { mouse = "input:scroll_button_lock", touchpad = "input:scroll_button_lock" } },
  { key = "scroll_points", kind = "string", group = "scrolling", advanced = true,
    fallback = { mouse = "input:scroll_points", touchpad = "input:scroll_points" } },

  { key = "left_handed", kind = "bool", group = "buttons",
    fallback = { mouse = "input:left_handed", touchpad = "input:left_handed" } },
  { key = "middle_button_emulation", kind = "bool", group = "buttons",
    fallback = { touchpad = "input:touchpad:middle_button_emulation" } },

  { key = "tap_to_click", kind = "bool", group = "touchpad", touchpadOnly = true,
    fallback = { touchpad = "input:touchpad:tap-to-click" } },
  { key = "tap_and_drag", kind = "bool", group = "touchpad", touchpadOnly = true,
    fallback = { touchpad = "input:touchpad:tap-and-drag" } },
  { key = "tap_button_map", kind = "choice", choices = { "lrm", "lmr" }, group = "touchpad", touchpadOnly = true,
    fallback = { touchpad = "input:touchpad:tap_button_map" } },
  { key = "drag_lock", kind = "int", min = 0, max = 2, enum = true, group = "touchpad", touchpadOnly = true,
    fallback = { touchpad = "input:touchpad:drag_lock" } },
  { key = "drag_3fg", kind = "int", min = 0, max = 2, enum = true, group = "touchpad", touchpadOnly = true,
    fallback = { touchpad = "input:touchpad:drag_3fg" } },
  { key = "clickfinger_behavior", kind = "bool", group = "touchpad", touchpadOnly = true,
    fallback = { touchpad = "input:touchpad:clickfinger_behavior" } },
  { key = "disable_while_typing", kind = "bool", group = "touchpad", touchpadOnly = true,
    fallback = { touchpad = "input:touchpad:disable_while_typing" } },
  { key = "flip_x", kind = "bool", group = "touchpad", touchpadOnly = true,
    fallback = { touchpad = "input:touchpad:flip_x" } },
  { key = "flip_y", kind = "bool", group = "touchpad", touchpadOnly = true,
    fallback = { touchpad = "input:touchpad:flip_y" } },

  { key = "rotation", kind = "int", min = 0, max = 359, group = "advanced",
    fallback = { mouse = "input:rotation", touchpad = "input:rotation" } },
  { key = "tags", kind = "string", group = "advanced" },
}

local byKey = {}
for index, option in ipairs(options) do
  option.order = index
  byKey[option.key] = option
end
M.options = options
M.byKey = byKey

local function finite(v)
  return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge
end

local function inChoices(choices, value)
  for _, choice in ipairs(choices) do
    if choice == value then return true end
  end
  return false
end

-- Returns true or nil, error for one value.
local function checkValue(option, value)
  if value == nil then return nil, "nil is not a value; omit the key to inherit" end
  local kind = option.kind
  if kind == "bool" then
    if type(value) ~= "boolean" then return nil, "expected a boolean" end
  elseif kind == "float" then
    if not finite(value) then return nil, "expected a finite number" end
    if option.min ~= nil and value < option.min then return nil, "below " .. option.min end
    if option.max ~= nil and value > option.max then return nil, "above " .. option.max end
  elseif kind == "int" then
    if not finite(value) or value ~= math.floor(value) then return nil, "expected an integer" end
    if option.min ~= nil and value < option.min then return nil, "below " .. option.min end
    if option.max ~= nil and value > option.max then return nil, "above " .. option.max end
  elseif kind == "choice" then
    if type(value) ~= "string" then return nil, "expected a string" end
    if not inChoices(option.choices, value) then return nil, "not one of the allowed choices" end
  elseif kind == "string" then
    if type(value) ~= "string" then return nil, "expected a string" end
    if #value > 1024 then return nil, "string is too long" end
  else
    return nil, "unknown kind " .. tostring(kind)
  end
  return true
end

-- Strict: one unknown or invalid entry rejects the whole map. The service
-- runs this before writing anything.
function M.validateSettings(settings)
  if type(settings) ~= "table" then return nil, "settings must be a table" end
  local out = {}
  for key, value in pairs(settings) do
    local option = byKey[key]
    if option == nil then return nil, "unknown setting: " .. tostring(key) end
    local ok, err = checkValue(option, value)
    if not ok then return nil, tostring(key) .. ": " .. err end
    out[key] = value
  end
  return out
end

-- Lenient for state.json: drop what this version does not understand.
function M.sanitizeSettings(settings, warnings, where)
  local out = {}
  if type(settings) ~= "table" then
    if settings ~= nil then table.insert(warnings, (where or "state") .. ": settings is not a table") end
    return out
  end
  for key, value in pairs(settings) do
    local option = byKey[key]
    if option == nil then
      table.insert(warnings, (where or "state") .. ": dropped unknown setting " .. tostring(key))
    else
      local ok, err = checkValue(option, value)
      if ok then
        out[key] = value
      else
        table.insert(warnings, (where or "state") .. ": dropped " .. tostring(key) .. " (" .. err .. ")")
      end
    end
  end
  return out
end

-- Draft -> { [normalized name] = { settings = {...}, kind = "mouse"|"touchpad"|nil } }.
-- Devices with no override and no manual kind are dropped.
function M.validateDraft(draft)
  if type(draft) ~= "table" then return nil, "draft must be a table" end
  if type(draft.devices) ~= "table" then return nil, "draft.devices must be a table" end
  local out = {}
  for rawName, entry in pairs(draft.devices) do
    local name, nameErr = devices.normalizeName(rawName)
    if name == nil then return nil, tostring(nameErr) end
    if out[name] then return nil, "duplicate device after normalization: " .. name end
    if type(entry) ~= "table" then return nil, name .. ": device entry must be a table" end
    for key in pairs(entry) do
      if key ~= "settings" and key ~= "kind" then
        return nil, name .. ": unknown device field " .. tostring(key)
      end
    end
    if entry.kind ~= nil and entry.kind ~= "mouse" and entry.kind ~= "touchpad" then
      return nil, name .. ": kind must be mouse or touchpad"
    end
    local settings, settingsErr = M.validateSettings(entry.settings or {})
    if settings == nil then return nil, name .. ": " .. settingsErr end
    if next(settings) ~= nil or entry.kind ~= nil then
      out[name] = { settings = settings, kind = entry.kind }
    end
  end
  return out
end

function M.fallbackName(option, kind)
  local fallback = option.fallback
  if fallback == nil then return nil end
  return fallback[kind]
end

-- The value an Override starts with: the inherited value when it fits.
function M.initialValue(option, fallback)
  if option.kind == "bool" then
    if type(fallback) == "boolean" then return fallback end
    return true
  elseif option.kind == "int" or option.kind == "float" then
    if finite(fallback) then return fallback end
    return option.min or 0
  elseif option.kind == "choice" then
    if type(fallback) == "string" and inChoices(option.choices, fallback) then return fallback end
    return option.choices[1]
  end
  if type(fallback) == "string" then return fallback end
  return ""
end

-- Every distinct global option the panel displays, in catalog order.
function M.fallbackNames()
  local seen, names = {}, {}
  for _, option in ipairs(options) do
    for _, kind in ipairs({ "mouse", "touchpad" }) do
      local name = option.fallback and option.fallback[kind]
      if name ~= nil and not seen[name] then
        seen[name] = true
        table.insert(names, name)
      end
    end
  end
  table.sort(names)
  return names
end

function M.overrideCount(settings)
  local count = 0
  for _ in pairs(settings or {}) do count = count + 1 end
  return count
end

return M

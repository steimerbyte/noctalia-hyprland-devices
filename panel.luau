--!nonstrict
-- The panel. Holds the unsaved draft in noctalia.state (hd.draft), sends
-- refresh/apply/setup/revert requests to the service and shows its status.
-- It never writes the generated file or state.json.

local catalog = require("./lib/catalog.luau")
local deviceslib = require("./lib/devices.luau")

local tr = noctalia.tr
local isOpen = false

local saved = noctalia.state.get("hd.saved") or { devices = {}, revision = "" }
local live = noctalia.state.get("hd.devices") or { items = {}, handwritten = {} }
local globals = noctalia.state.get("hd.globals") or { values = {} }
local setup = noctalia.state.get("hd.setup") or { state = "checking", loaded = false }
local txn = noctalia.state.get("hd.txn") or { status = "idle" }
local draft = noctalia.state.get("hd.draft")

local selected = nil
local manualOpen = false
local dismissed = nil
local lastApplied = nil
local touchpadOpen = {}
local numberRev, numberFocus = {}, {}
local generation, generationAll = {}, 0
local render

local function copy(value)
  if type(value) ~= "table" then return value end
  local out = {}
  for key, entry in pairs(value) do out[key] = copy(entry) end
  return out
end

local function equal(a, b)
  if type(a) ~= "table" or type(b) ~= "table" then
    if type(a) == "number" and type(b) == "number" then return math.abs(a - b) < 1e-9 end
    return a == b
  end
  for key, value in pairs(a) do
    if not equal(value, b[key]) then return false end
  end
  for key in pairs(b) do
    if a[key] == nil then return false end
  end
  return true
end

local function cleanDevices(devices)
  local out = {}
  for name, entry in pairs(devices or {}) do
    if type(entry) == "table" then
      local settings = entry.settings or {}
      if next(settings) ~= nil or entry.kind ~= nil then out[name] = entry end
    end
  end
  return out
end

local function store()
  noctalia.state.set("hd.draft", draft)
end

local function commit()
  store()
  render()
end

local function bump(key)
  if key ~= nil then
    generation[key] = (generation[key] or 0) + 1
  else
    generationAll = generationAll + 1
  end
end

local function gkey(prefix, key)
  return prefix .. "-" .. tostring(selected) .. "-" .. key .. "-"
    .. (generation[key] or 0) .. "." .. generationAll
end

local function send(op, extra)
  local current = noctalia.state.get("hd.request")
  local seq = type(current) == "table" and tonumber(current.seq) or 0
  local request = { seq = seq + 1, op = op }
  for key, value in pairs(extra or {}) do request[key] = value end
  noctalia.state.set("hd.request", request)
end

local function seedDraft()
  draft = { devices = copy(saved.devices or {}) }
  store()
end

-- A device that was never saved starts at the configured sensitivity; 0
-- means "keep inheriting the Hyprland default", which writes nothing.
-- Seeded names are remembered so Discard stays discarded until a reload.
local seededNames = {}

local function seedNewDevices()
  local percent = 0
  if type(noctalia.getConfig) == "function" then
    percent = tonumber(noctalia.getConfig("default_sensitivity")) or 0
  end
  if percent == 0 then return false end
  draft.devices = draft.devices or {}
  local seeded = false
  for _, device in ipairs(live.items or {}) do
    local name = deviceslib.normalizeName(device and device.name)
    if name ~= nil and not seededNames[name]
      and (saved.devices or {})[name] == nil and draft.devices[name] == nil then
      seededNames[name] = true
      draft.devices[name] = { settings = { sensitivity = percent / 100 } }
      seeded = true
    end
  end
  return seeded
end

if type(draft) ~= "table" or type(draft.devices) ~= "table" then seedDraft() end

local function draftDevice(name)
  draft.devices = draft.devices or {}
  local entry = draft.devices[name]
  if type(entry) ~= "table" then
    entry = { settings = {} }
    draft.devices[name] = entry
  end
  entry.settings = entry.settings or {}
  return entry
end

local function kindOf(name)
  local entry = draft.devices and draft.devices[name]
  local manual = type(entry) == "table" and entry.kind or nil
  return deviceslib.effectiveKind(name, manual)
end

local function fallbackValue(option, kind)
  local name = catalog.fallbackName(option, kind)
  if name == nil then return nil end
  return (globals.values or {})[name]
end

local function short(path)
  local home = noctalia.getenv("HOME")
  if type(path) == "string" and type(home) == "string" and path:sub(1, #home + 1) == home .. "/" then
    return "~" .. path:sub(#home + 1)
  end
  return path or ""
end

local function fmt(value)
  if value == nil then return tr("ui.device_default") end
  if type(value) == "boolean" then return tr(value and "ui.on" or "ui.off") end
  if type(value) == "number" then
    if value == math.floor(value) then return string.format("%d", value) end
    return (string.format("%.3f", value):gsub("0+$", ""):gsub("%.$", ""))
  end
  if value == "" then return tr("ui.empty") end
  return tostring(value)
end

local function snap(option, text)
  local value = tonumber(text)
  if value == nil then return nil end
  local step = option.step or 1
  value = math.floor(value / step + 0.5) * step
  if option.min ~= nil and value < option.min then value = option.min end
  if option.max ~= nil and value > option.max then value = option.max end
  return tonumber(string.format("%.4f", value))
end

-- Text that is a prefix of a number the user may still be typing ("", "-",
-- "0.", "1e-"); anything else is rejected the moment it is typed.
local function partialNumber(text)
  local trimmed = tostring(text):match("^%s*(.-)%s*$")
  if trimmed == "" or trimmed == "-" or trimmed == "+" or trimmed == "."
    or trimmed == "-." or trimmed == "+." then return true end
  return trimmed:match("^[-+]?%d+%.?%d*$") ~= nil
    or trimmed:match("^[-+]?%.%d+$") ~= nil
    or trimmed:match("^[-+]?%d+%.?%d*[eE][-+]?%d*$") ~= nil
end

local function isBusy()
  local status = txn.status
  return status == "applying" or status == "verifying" or status == "reverting"
    or setup.state == "working"
end

-- ------------------------------------------------------------- changes

local function changes()
  local current = cleanDevices(draft.devices)
  local previous = saved.devices or {}
  local names = {}
  for name in pairs(current) do names[name] = true end
  for name in pairs(previous) do names[name] = true end
  local count = 0
  for name in pairs(names) do
    local a, b = current[name] or {}, previous[name] or {}
    local left, right = a.settings or {}, b.settings or {}
    local keys = {}
    for key in pairs(left) do keys[key] = true end
    for key in pairs(right) do keys[key] = true end
    for key in pairs(keys) do
      if not equal(left[key], right[key]) then count = count + 1 end
    end
    if (a.kind or nil) ~= (b.kind or nil) then count = count + 1 end
  end
  return count
end

local function anyOverrides()
  for _, entry in pairs(draft.devices or {}) do
    if next(entry.settings or {}) ~= nil then return true end
  end
  return false
end

local function maybeApply()
  if isBusy() or setup.loaded ~= true or changes() == 0 then return end
  lastApplied = copy(draft)
  send("apply", { draft = draft })
end

local function resetDevice(name)
  local entry = draftDevice(name)
  entry.settings = {}
  for _, option in ipairs(catalog.options) do bump(option.key) end
  commit()
  maybeApply()
end

local function resetAll()
  for _, entry in pairs(draft.devices or {}) do entry.settings = {} end
  for _, option in ipairs(catalog.options) do bump(option.key) end
  commit()
  maybeApply()
end

-- ------------------------------------------------------------- controls

local function selector(option, value)
  local labels = {}
  for _, choice in ipairs(option.choices) do
    table.insert(labels, tr("choice." .. option.key .. "." .. choice))
  end
  local selectedIndex = -1
  for index, choice in ipairs(option.choices) do
    if choice == value then selectedIndex = index - 1 end
  end
  return ui.select({
    key = gkey("c", option.key),
    options = labels,
    selectedIndex = selectedIndex,
    controlSize = "sm",
    width = 260,
    onChange = function(index)
      local choice = option.choices[(tonumber(index) or 0) + 1]
      if choice ~= nil then
        draftDevice(selected).settings[option.key] = choice
        commit()
      end
    end,
  })
end

local function enumSelector(option, value)
  local values = {}
  for entry = option.min or 0, option.max or 2 do table.insert(values, entry) end
  local labels = {}
  for _, entry in ipairs(values) do
    table.insert(labels, tr("enum." .. option.key .. "." .. tostring(entry)))
  end
  local selectedIndex = -1
  for index, entry in ipairs(values) do
    if entry == value then selectedIndex = index - 1 end
  end
  return ui.select({
    key = gkey("e", option.key),
    options = labels,
    selectedIndex = selectedIndex,
    controlSize = "sm",
    width = 260,
    onChange = function(index)
      local choice = values[(tonumber(index) or 0) + 1]
      if choice ~= nil then
        draftDevice(selected).settings[option.key] = choice
        commit()
      end
    end,
  })
end

-- Field next to the slider: same snap/clamp rules. Every parseable edit lands
-- in the draft immediately, so leaving the field never loses it; Enter
-- normalizes the text, unparseable text reverts to the draft value.
local function numberInput(option, value)
  local focus = numberFocus[option.key] == true
  numberFocus[option.key] = nil
  local function apply(text)
    local nextValue = snap(option, text)
    if nextValue == nil then return nil end
    draftDevice(selected).settings[option.key] = nextValue
    return nextValue
  end
  return ui.input({
    key = gkey("n", option.key) .. "-" .. tostring(numberRev[option.key] or 0),
    value = fmt(value),
    width = 72,
    controlSize = "sm",
    focus = focus or nil,
    onChange = function(text)
      if apply(text) ~= nil then
        commit()
      elseif not partialNumber(text) then
        numberFocus[option.key] = true
        bump(option.key)
        commit()
      end
    end,
    onSubmit = function(text)
      bump(option.key)
      apply(text)
      numberFocus[option.key] = true
      commit()
    end,
  })
end

local function slider(option, value)
  return ui.row({ gap = 8, align = "center", width = 300 }, {
    ui.slider({
      key = gkey("s", option.key),
      min = option.min,
      max = option.max,
      step = option.step or 1,
      value = value,
      controlSize = "sm",
      flexGrow = 1,
      onChange = function(text)
        local nextValue = snap(option, text)
        if nextValue ~= nil then
          draftDevice(selected).settings[option.key] = nextValue
          numberRev[option.key] = (numberRev[option.key] or 0) + 1
          commit()
        end
      end,
    }),
    numberInput(option, value),
  })
end

local function control(option, value)
  if option.kind == "bool" then
    return ui.toggle({
      key = gkey("t", option.key),
      checked = value == true,
      onChange = function(state)
        draftDevice(selected).settings[option.key] = state == "true"
        commit()
      end,
    })
  elseif option.kind == "int" and option.enum then
    return enumSelector(option, value)
  elseif option.kind == "int" or option.kind == "float" then
    return slider(option, value)
  elseif option.kind == "choice" then
    return selector(option, value)
  end
  return ui.input({
    key = gkey("i", option.key),
    value = tostring(value),
    controlSize = "sm",
    width = 300,
    onChange = function(text)
      draftDevice(selected).settings[option.key] = text
      store()
    end,
    onSubmit = function() render() end,
  })
end

local function optionRow(option)
  local entry = draftDevice(selected)
  local kind = kindOf(selected)
  local overridden = entry.settings[option.key] ~= nil
  local inherited = fallbackValue(option, kind)
  local text = {
    ui.label({
      text = tr("opt." .. option.key),
      fontSize = 14,
      color = overridden and "primary" or "on_surface",
    }),
    ui.label({
      text = tr("desc." .. option.key),
      fontSize = 12,
      color = "on_surface_variant",
      maxLines = 2,
    }),
  }

  local tail = {}
  if overridden then
    table.insert(tail, control(option, entry.settings[option.key]))
    table.insert(tail, ui.button({
      glyph = "arrow-back-up",
      variant = "ghost",
      controlSize = "sm",
      tooltip = tr("ui.reset_to_inherit"),
      onClick = function()
        entry.settings[option.key] = nil
        bump(option.key)
        commit()
      end,
    }))
  else
    table.insert(tail, ui.label({
      text = fmt(inherited),
      width = 220,
      textAlign = "end",
      color = "on_surface_variant",
      fontSize = 13,
      maxLines = 1,
    }))
    table.insert(tail, ui.button({
      text = tr("ui.override"),
      variant = "outline",
      controlSize = "sm",
      onClick = function()
        entry.settings[option.key] = catalog.initialValue(option, inherited)
        bump(option.key)
        commit()
      end,
    }))
  end

  return ui.row({ key = "opt-" .. option.key, gap = 12, align = "center", paddingV = 4 }, {
    ui.column({ gap = 2, flexGrow = 1 }, text),
    ui.row({ gap = 6, align = "center", justify = "end" }, tail),
  })
end

local function section(titleKey, children)
  local body = {
    ui.label({ text = tr(titleKey), fontSize = 12, fontWeight = "bold", color = "primary" }),
  }
  for _, child in ipairs(children) do table.insert(body, child) end
  return ui.column({ gap = 4, padding = 12, radius = 12, fill = "surface_container/0.45" }, body)
end

local function touchpadSection(deviceName, kind)
  local open = touchpadOpen[deviceName]
  if open == nil then open = kind == "touchpad" end
  local body = {}
  table.insert(body, ui.row({ gap = 8, align = "center" }, {
    ui.label({ text = tr("group.touchpad"), fontSize = 12, fontWeight = "bold", color = "primary", flexGrow = 1 }),
    kind ~= "touchpad" and ui.label({
      text = tr("group.touchpad_note"),
      fontSize = 11,
      color = "on_surface_variant",
      maxLines = 1,
    }) or ui.label({ text = "" }),
    ui.button({
      glyph = open and "chevron-up" or "chevron-down",
      variant = "ghost",
      controlSize = "sm",
      tooltip = tr(open and "ui.collapse" or "ui.expand"),
      onClick = function()
        touchpadOpen[deviceName] = not open
        render()
      end,
    }),
  }))
  table.insert(body, ui.label({
    text = tr("group.touchpad_help"),
    fontSize = 11,
    color = "on_surface_variant",
    maxLines = 2,
  }))
  if open then
    for _, option in ipairs(catalog.options) do
      if option.group == "touchpad" then table.insert(body, optionRow(option)) end
    end
  end
  return ui.column({ gap = 4, padding = 12, radius = 12, fill = "surface_container/0.45" }, body)
end

local function optionGroups(deviceName, kind)
  local out = {}
  for _, group in ipairs(catalog.GROUPS) do
    if group == "touchpad" then
      table.insert(out, touchpadSection(deviceName, kind))
    else
      local rows = {}
      for _, option in ipairs(catalog.options) do
        if option.group == group then table.insert(rows, optionRow(option)) end
      end
      if #rows > 0 then table.insert(out, section("group." .. group, rows)) end
    end
  end
  return out
end

-- ------------------------------------------------------------- setup card

local function codeLabel(text)
  return ui.label({
    text = text,
    fontFamily = "monospace",
    fontSize = 13,
    color = "on_surface",
    maxLines = 2,
  })
end

local function setupCard()
  local body = {}
  if setup.state == "checking" then
    table.insert(body, ui.label({ text = tr("setup.checking"), fontSize = 12, color = "on_surface_variant" }))
  end
  if setup.loaded then
    table.insert(body, ui.row({ gap = 8, align = "center" }, {
      ui.glyph({ name = "circle-check", size = 16, color = "primary" }),
      ui.label({
        text = tr("setup.loaded", { module = setup.module or "?" }),
        fontSize = 12,
        color = "on_surface_variant",
        flexGrow = 1,
        maxLines = 2,
      }),
    }))
  else
    table.insert(body, ui.row({ gap = 10, align = "center" }, {
      ui.glyph({ name = "plug-connected-x", size = 20, color = "primary" }),
      ui.label({ text = tr("setup.title"), fontSize = 15, fontWeight = "bold", flexGrow = 1 }),
    }))

    if setup.state == "working" then
      table.insert(body, ui.label({ text = tr("setup.working"), fontSize = 13, color = "on_surface_variant" }))
    elseif setup.state ~= "checking" then
      if setup.message == "no_lua" then
        table.insert(body, ui.label({ text = tr("setup.no_lua"), fontSize = 13, color = "error", maxLines = 3 }))
      elseif setup.message == "not_loaded" then
        table.insert(body, ui.label({ text = tr("setup.not_loaded"), fontSize = 13, color = "error", maxLines = 3 }))
      elseif setup.message == "custom_path" then
        table.insert(body, ui.label({
          text = tr("setup.custom_path", { file = short(setup.file) }),
          fontSize = 13,
          color = "error",
          maxLines = 4,
        }))
      elseif setup.state == "error" then
        table.insert(body, ui.label({
          text = tr("setup.failed", { reason = setup.detail or setup.message or "" }),
          fontSize = 13,
          color = "error",
          maxLines = 3,
        }))
      else
        table.insert(body, ui.label({
          text = tr("setup.ask", { conf = short(setup.conf) }),
          fontSize = 13,
          maxLines = 4,
        }))
      end

      if setup.module ~= nil then
        table.insert(body, codeLabel('require("' .. setup.module .. '")'))
      end

      if setup.module ~= nil then
        local buttons = {}
        table.insert(buttons, ui.button({
          text = tr(manualOpen and "setup.hide_manual" or "setup.manual"),
          variant = "ghost",
          controlSize = "sm",
          onClick = function()
            manualOpen = not manualOpen
            render()
          end,
        }))
        table.insert(buttons, ui.button({
          text = tr("setup.auto"),
          glyph = "check",
          variant = "primary",
          controlSize = "sm",
          enabled = not isBusy(),
          onClick = function() send("setup") end,
        }))
        table.insert(body, ui.row({ gap = 8, justify = "end" }, buttons))
      end

      if manualOpen or (setup.module ~= nil and setup.state == "error") then
        table.insert(body, ui.label({ text = tr("setup.manual"), fontSize = 13, maxLines = 2 }))
        table.insert(body, ui.label({
          text = tr("setup.step1"),
          fontSize = 13,
          color = "on_surface_variant",
        }))
        table.insert(body, codeLabel("touch " .. short(setup.file)))
        table.insert(body, ui.label({
          text = tr("setup.step2", { conf = short(setup.conf) }),
          fontSize = 13,
          color = "on_surface_variant",
          maxLines = 3,
        }))
        if setup.module ~= nil then
          table.insert(body, codeLabel('require("' .. setup.module .. '")'))
        end
        table.insert(body, ui.label({
          text = tr("setup.step3"),
          fontSize = 13,
          color = "on_surface_variant",
          maxLines = 2,
        }))
      end
    end
  end
  if setup.backup ~= nil then
    table.insert(body, ui.label({
      text = tr("setup.backup", { path = short(setup.backup) }),
      fontFamily = "monospace",
      fontSize = 11,
      color = "on_surface_variant",
      maxLines = 2,
    }))
  end
  if #body == 0 then return nil end
  return ui.column({
    gap = 8,
    padding = 14,
    radius = 12,
    fill = setup.loaded and "surface_container/0.45" or "primary/0.12",
    border = setup.loaded and nil or "primary/0.5",
    borderWidth = setup.loaded and nil or 1,
  }, body)
end

-- ------------------------------------------------------------- banner

local function reasonText(code, detail)
  if code == nil or code == "" then return "" end
  if code == "config_error" then
    return tr("reason.config_error", { error = detail or "" })
  end
  local key = "reason." .. code
  local text = tr(key)
  if text ~= key then return text end
  if detail ~= nil and detail ~= "" then return tostring(code) .. ": " .. tostring(detail) end
  return tostring(code)
end

local function banner()
  local status = txn.status
  if status == "idle" then return nil end
  local key = tostring(txn.id) .. ":" .. tostring(txn.at)
  if key == dismissed then return nil end

  local text, color = nil, "on_surface"
  if status == "applying" then
    text = tr("banner.applying")
  elseif status == "verifying" then
    text = tr("banner.verifying")
  elseif status == "reverting" then
    text = tr("banner.reverting")
  elseif status == "applied" then
    text = tr("banner.applied")
    color = "primary"
  elseif status == "reverted" then
    text = tr("banner.reverted")
    color = "primary"
  else
    text = tr("banner.failed", { reason = reasonText(txn.message, txn.detail) })
    if txn.rolled_back then text = text .. " " .. tr("banner.rolled_back") end
    color = "error"
  end

  local row = { ui.label({ text = text, color = color, fontSize = 13, flexGrow = 1, maxLines = 4 }) }
  if status == "applied" or status == "reverted" or status == "failed" then
    table.insert(row, ui.button({
      glyph = "x",
      variant = "ghost",
      controlSize = "sm",
      tooltip = tr("banner.dismiss"),
      onClick = function()
        dismissed = key
        render()
      end,
    }))
  end
  return ui.column({
    gap = 6,
    padding = 12,
    radius = 12,
    fill = status == "failed" and "error/0.12" or "surface_container/0.6",
  }, { ui.row({ gap = 10, align = "center" }, row) })
end

-- ------------------------------------------------------------- devices

local function knownDevices()
  local known = {}
  for name, entry in pairs(saved.devices or {}) do known[name] = entry end
  for name, entry in pairs(draft.devices or {}) do known[name] = entry end
  return known
end

local function rows()
  return deviceslib.rows(live.items or {}, knownDevices())
end

local function hasRow(list, name)
  for _, row in ipairs(list) do
    if row.name == name then return true end
  end
  return false
end

local function deviceHeader(row)
  local entry = draftDevice(row.name)
  local kind = kindOf(row.name)
  local overrides = catalog.overrideCount(entry.settings)
  local badges = {
    ui.label({ text = tr("kind." .. kind), fontSize = 11, color = "primary" }),
    ui.label({ text = tr("ui.overrides", { n = overrides }), fontSize = 11, color = "on_surface_variant" }),
  }
  if not row.online then
    table.insert(badges, ui.label({ text = tr("ui.offline"), fontSize = 11, color = "on_surface_variant" }))
  end
  if entry.kind ~= nil then
    table.insert(badges, ui.label({ text = tr("ui.manual_kind"), fontSize = 11, color = "on_surface_variant" }))
  end

  local body = {}
  table.insert(body, ui.row({ gap = 6, align = "center" }, {
    ui.glyph({ name = kind == "touchpad" and "hand-click" or "mouse", size = 20, color = "primary" }),
    ui.label({ text = row.name, fontSize = 15, fontWeight = "bold", fontFamily = "monospace", flexGrow = 1, maxLines = 2 }),
    ui.button({
      glyph = "copy",
      variant = "ghost",
      controlSize = "sm",
      tooltip = tr("ui.copy_name"),
      onClick = function() noctalia.copyToClipboard(row.name, "text/plain") end,
    }),
  }))
  table.insert(body, ui.row({ gap = 8, align = "center" }, badges))
  local autoKind = deviceslib.classify(row.name)
  if entry.kind ~= nil and entry.kind ~= autoKind then
    table.insert(body, ui.label({
      text = tr("ui.kind_manual_warning", { auto = tr("kind." .. autoKind), kind = tr("kind." .. kind) }),
      fontSize = 12,
      color = "error",
      maxLines = 3,
    }))
  end
  if row.address ~= nil then
    table.insert(body, ui.label({
      text = tr("ui.address", { address = row.address }),
      fontFamily = "monospace",
      fontSize = 11,
      color = "on_surface_variant",
    }))
  end
  if row.pair ~= nil then
    table.insert(body, ui.label({
      text = tr("ui.same_physical", { other = row.pair }),
      fontSize = 11,
      color = "on_surface_variant",
      maxLines = 2,
    }))
  end

  local manualRow = {
    ui.column({ gap = 2, flexGrow = 1 }, {
      ui.label({ text = tr("ui.treat_touchpad"), fontSize = 13 }),
      ui.label({
        text = tr("ui.treat_touchpad_help"),
        fontSize = 11,
        color = "on_surface_variant",
        maxLines = 2,
      }),
    }),
    ui.toggle({
      key = "manual-" .. row.name,
      checked = kind == "touchpad",
      onChange = function(state)
        local target = draftDevice(row.name)
        if state == "true" then
          target.kind = "touchpad"
        elseif deviceslib.classify(row.name) == "touchpad" then
          target.kind = "mouse"
        else
          target.kind = nil
        end
        commit()
      end,
    }),
  }
  if entry.kind ~= nil then
    table.insert(manualRow, ui.button({
      glyph = "arrow-back-up",
      variant = "ghost",
      controlSize = "sm",
      tooltip = tr("ui.auto_kind"),
      onClick = function()
        draftDevice(row.name).kind = nil
        commit()
      end,
    }))
  end
  table.insert(body, ui.row({ gap = 12, align = "center" }, manualRow))
  table.insert(body, ui.row({ gap = 8, align = "center", justify = "end" }, {
    ui.button({
      text = tr("ui.reset_device"),
      variant = "ghost",
      controlSize = "sm",
      enabled = overrides > 0 and not isBusy(),
      tooltip = tr("ui.reset_hint"),
      onClick = function() resetDevice(row.name) end,
    }),
  }))

  return ui.column({ gap = 8, padding = 14, radius = 12, fill = "surface_container/0.45" }, body)
end

local function warningCard()
  local list = live.handwritten or {}
  if #list == 0 then return nil end
  local total, names = 0, {}
  for _, entry in ipairs(list) do
    total = total + (tonumber(entry.count) or 0)
    table.insert(names, short(entry.path))
  end
  return ui.column({ gap = 4, padding = 12, radius = 12, fill = "error/0.12" }, {
    ui.row({ gap = 8, align = "center" }, {
      ui.glyph({ name = "alert-triangle", size = 16, color = "error" }),
      ui.label({
        text = tr("ui.handwritten", { n = total }),
        fontSize = 12,
        color = "error",
        flexGrow = 1,
        maxLines = 3,
      }),
    }),
    ui.label({
      text = table.concat(names, ", "),
      fontSize = 11,
      color = "on_surface_variant",
      maxLines = 2,
    }),
  })
end

local function deviceDetail(row)
  local kind = kindOf(row.name)
  local out = { deviceHeader(row) }
  local warning = warningCard()
  if warning ~= nil then table.insert(out, warning) end
  for _, card in ipairs(optionGroups(row.name, kind)) do table.insert(out, card) end
  return out
end

local function deviceList(list)
  local items = {}
  for _, row in ipairs(list) do
    local entry = draft.devices and draft.devices[row.name]
    local overrides = catalog.overrideCount(type(entry) == "table" and entry.settings or {})
    local kind = deviceslib.effectiveKind(row.name, type(entry) == "table" and entry.kind or nil)
    local active = selected == row.name
    table.insert(items, ui.row({
      key = "dev-" .. row.name,
      gap = 8,
      align = "center",
      padding = 8,
      radius = 8,
      fill = active and "primary/0.18" or "surface_container/0.3",
      onClick = function()
        selected = row.name
        render()
      end,
    }, {
      ui.glyph({ name = kind == "touchpad" and "hand-click" or "mouse", size = 16, color = active and "primary" or "on_surface_variant" }),
      ui.column({ gap = 1, flexGrow = 1 }, {
        ui.label({
          text = row.name,
          fontSize = 12,
          color = active and "primary" or "on_surface",
          maxLines = 1,
        }),
        ui.label({
          text = (row.online and tr("ui.online") or tr("ui.offline")) .. (row.address ~= nil and (" · " .. row.address) or ""),
          fontSize = 10,
          color = "on_surface_variant",
          maxLines = 1,
        }),
      }),
      ui.label({ text = tostring(overrides), fontSize = 11, color = "on_surface_variant" }),
    }))
  end
  return items
end

-- ------------------------------------------------------------- frame

function render()
  if not isOpen then return end
  local list = rows()
  if selected == nil or not hasRow(list, selected) then
    selected = list[1] ~= nil and list[1].name or nil
  end

  local children = {}
  table.insert(children, ui.row({ gap = 10, align = "center" }, {
    ui.glyph({ name = "mouse", size = 22, color = "primary" }),
    ui.label({ text = tr("panel.title"), fontSize = 17, fontWeight = "bold", flexGrow = 1 }),
    ui.button({
      glyph = "refresh",
      variant = "ghost",
      controlSize = "sm",
      tooltip = tr("ui.refresh"),
      onClick = function() send("refresh") end,
    }),
    ui.button({
      glyph = "x",
      variant = "ghost",
      controlSize = "sm",
      tooltip = tr("ui.close"),
      onClick = function() panel.close() end,
    }),
  }))

  if live.error ~= nil then
    table.insert(children, ui.label({
      text = tr("ui.read_error", { error = live.error }),
      color = "error",
      fontSize = 12,
      maxLines = 2,
    }))
  end
  if globals.error ~= nil then
    table.insert(children, ui.label({
      text = tr("ui.globals_error", { error = globals.error }),
      color = "error",
      fontSize = 12,
      maxLines = 2,
    }))
  end

  local card = setupCard()
  if card ~= nil then table.insert(children, card) end
  local message = banner()
  if message ~= nil then table.insert(children, message) end

  local body
  if #list == 0 then
    body = ui.column({ gap = 8, padding = 20, align = "center" }, {
      ui.glyph({ name = "mouse", size = 28, color = "on_surface_variant" }),
      ui.label({ text = tr("ui.no_devices"), fontSize = 13, color = "on_surface_variant", maxLines = 3 }),
    })
  else
    local detail = {}
    if selected ~= nil then
      local row = nil
      for _, candidate in ipairs(list) do
        if candidate.name == selected then row = candidate end
      end
      if row ~= nil then
        for _, node in ipairs(deviceDetail(row)) do table.insert(detail, node) end
      end
    end
    body = ui.row({ gap = 12, flexGrow = 1 }, {
      ui.column({ width = 270, gap = 6 }, {
        ui.scroll({ key = "device-list", flexGrow = 1, gap = 4 }, deviceList(list)),
      }),
      ui.scroll({ key = "detail-" .. tostring(selected), flexGrow = 1, gap = 10 }, detail),
    })
  end
  table.insert(children, ui.column({ flexGrow = 1 }, { body }))

  local count = changes()
  local footer = {
    ui.label({
      text = count > 0 and tr("ui.unsaved", { n = count }) or tr("ui.no_changes"),
      fontSize = 12,
      color = count > 0 and "primary" or "on_surface_variant",
      flexGrow = 1,
    }),
  }
  table.insert(footer, ui.button({
    text = tr("ui.discard"),
    variant = "ghost",
    controlSize = "sm",
    enabled = count > 0 and not isBusy(),
    onClick = function()
      draft = { devices = copy(saved.devices or {}) }
      touchpadOpen = {}
      bump(nil)
      commit()
    end,
  }))
  table.insert(footer, ui.button({
    text = tr("ui.revert"),
    variant = "outline",
    controlSize = "sm",
    enabled = saved.lastBackup ~= nil and not isBusy(),
    tooltip = saved.lastBackup ~= nil and tr("ui.revert_hint", { path = short(saved.lastBackup.prefix) }) or nil,
    onClick = function() send("revert") end,
  }))
  table.insert(footer, ui.button({
    text = tr("ui.reset_all"),
    variant = "ghost",
    controlSize = "sm",
    enabled = anyOverrides() and not isBusy(),
    tooltip = tr("ui.reset_hint"),
    onClick = resetAll,
  }))
  table.insert(footer, ui.button({
    text = tr("ui.apply"),
    glyph = "check",
    variant = "primary",
    controlSize = "sm",
    enabled = count > 0 and not isBusy() and setup.loaded == true,
    onClick = function()
      if isBusy() or setup.loaded ~= true then return end
      lastApplied = copy(draft)
      send("apply", { draft = draft })
    end,
  }))
  if setup.loaded ~= true and count > 0 then
    table.insert(footer, ui.label({ text = tr("ui.setup_first"), fontSize = 11, color = "error" }))
  end
  table.insert(children, ui.row({ gap = 8, align = "center" }, footer))

  panel.render(ui.column({ gap = 10, padding = 4, flexGrow = 1 }, children))
end

-- ------------------------------------------------------------- lifecycle

noctalia.state.watch("hd.devices", function(value)
  live = value or live
  if seedNewDevices() then store() end
  render()
end)
noctalia.state.watch("hd.globals", function(value)
  globals = value or globals
  render()
end)
noctalia.state.watch("hd.setup", function(value)
  setup = value or setup
  render()
end)
noctalia.state.watch("hd.saved", function(value)
  local nextSaved = value or { devices = {}, revision = "" }
  local adopt = equal(cleanDevices(draft.devices), nextSaved.devices or {})
  saved = nextSaved
  if adopt then
    draft = { devices = copy(saved.devices or {}) }
    store()
    bump(nil)
  end
  render()
end)
noctalia.state.watch("hd.txn", function(value)
  txn = value or txn
  if txn.status == "reverted" and lastApplied ~= nil
    and equal(lastApplied.devices or {}, cleanDevices(draft.devices)) then
    draft = { devices = copy(saved.devices or {}) }
    store()
    bump(nil)
  end
  render()
end)

function onOpen()
  isOpen = true
  if type(draft) ~= "table" or type(draft.devices) ~= "table" then seedDraft() end
  if seedNewDevices() then store() end
  send("refresh")
  render()
end

function onClose()
  isOpen = false
end

-- noctalia msg plugin simon/hyprland-devices:panel all device <name>
function onIpc(event, payload)
  if event == "device" and type(payload) == "string" and payload ~= "" then
    selected = payload
  end
  render()
end

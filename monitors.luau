--!nonstrict
-- The monitors panel. Writes nothing itself: it keeps a draft of the active
-- kanshi profile in noctalia.state (hd.monDraft) and sends apply/keep/revert
-- requests to the service, which owns the file, kanshictl and the watchdog.
--
-- plugin_api 43 offers ui.dragSource/ui.dropZone, not a free canvas: the drag
-- is real pointer drag, but a drop carries no coordinates. Dropping a monitor
-- card on another monitor's edge zone snaps it there; exact placement uses the
-- numeric fields.

local monitorlib = require("./lib/monitor.luau")

local tr = noctalia.tr
local isOpen = false

local live = noctalia.state.get("hd.monitors") or { heads = {} }
local txn = noctalia.state.get("hd.monTxn") or { status = "idle" }
local draft = noctalia.state.get("hd.monDraft")
local seeded = nil
local selected = nil
local dismissed = nil
local numberRev, numberFocus = {}, {}
local generation, generationAll = {}, 0
local render

local FIELDS = { "enabled", "mode", "scale", "transform", "x", "y" }
local TRANSFORM_LABELS = { 0, 1, 2, 3, 4, 5, 6, 7 }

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

local function store()
  noctalia.state.set("hd.monDraft", draft)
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

local function send(op, extra)
  local current = noctalia.state.get("hd.request")
  local seq = type(current) == "table" and tonumber(current.seq) or 0
  local request = { seq = seq + 1, op = op }
  for key, value in pairs(extra or {}) do request[key] = value end
  noctalia.state.set("hd.request", request)
end

local function head(name)
  for _, entry in ipairs(live.heads or {}) do
    if entry.name == name then return entry end
  end
  return nil
end

local function fmt(value)
  if value == nil then return "" end
  if type(value) == "boolean" then return tr(value and "ui.on" or "ui.off") end
  if type(value) == "number" then
    if value == math.floor(value) then return string.format("%d", value) end
    return (string.format("%.2f", value):gsub("0+$", ""):gsub("%.$", ""))
  end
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

-- Text that is a prefix of a number the user may still be typing.
local function partialNumber(text)
  local trimmed = tostring(text):match("^%s*(.-)%s*$")
  if trimmed == "" or trimmed == "-" or trimmed == "+" or trimmed == "." then return true end
  return trimmed:match("^[-+]?%d+%.?%d*$") ~= nil
    or trimmed:match("^[-+]?%.%d+$") ~= nil
end

local function isBusy()
  local status = txn.status
  return status == "applying" or status == "reverting" or status == "pending"
end

-- ------------------------------------------------------------- draft

local function buildSeed()
  if type(live.profile) ~= "table" or type(live.active) ~= "string" then return nil end
  local byName = monitorlib.assignment(live.profile.outputs or {}, live.heads or {})
  local heads = {}
  for _, entry in ipairs(live.heads or {}) do
    local line = byName[entry.name]
    local mode = line ~= nil and line.mode or nil
    if mode == nil or (mode ~= "preferred" and not monitorlib.validMode(entry, mode)) then
      mode = monitorlib.currentMode(entry) or "preferred"
    end
    heads[entry.name] = {
      enabled = line == nil or line.enabled ~= false,
      mode = mode,
      scale = tonumber(line and line.scale) or tonumber(entry.scale) or 1,
      transform = tonumber(line and line.transform) or tonumber(entry.transform) or 0,
      x = tonumber(line and line.x) or tonumber(entry.x) or 0,
      y = tonumber(line and line.y) or tonumber(entry.y) or 0,
      known = line ~= nil,
    }
  end
  return { profile = live.active, heads = heads }
end

local function headNames()
  local names = {}
  for _, entry in ipairs(live.heads or {}) do table.insert(names, entry.name) end
  table.sort(names, function(a, b)
    local left, right = draft.heads[a], draft.heads[b]
    if left ~= nil and right ~= nil and left.x ~= right.x then return left.x < right.x end
    if left ~= nil and right ~= nil and left.y ~= right.y then return left.y < right.y end
    return a < b
  end)
  return names
end

local function seedDraft(force)
  local nextSeed = buildSeed()
  if nextSeed == nil then return end
  local adopt = force or draft == nil or type(draft.heads) ~= "table"
    or seeded == nil or draft.profile ~= nextSeed.profile or equal(draft, seeded)
  if adopt then
    draft = nextSeed
    seeded = copy(nextSeed)
    store()
    bump(nil)
  elseif type(draft.heads) == "table" then
    -- Plugged or unplugged heads join or leave the draft; other edits stay.
    local changed = false
    for name, entry in pairs(nextSeed.heads) do
      if draft.heads[name] == nil then
        draft.heads[name] = entry
        changed = true
      end
    end
    for name in pairs(draft.heads) do
      if nextSeed.heads[name] == nil then
        draft.heads[name] = nil
        changed = true
      end
    end
    if changed then store() end
  end
  if selected == nil or head(selected) == nil then
    local names = headNames()
    selected = names[1]
  end
end

local function changes()
  if draft == nil or seeded == nil then return 0 end
  local count = 0
  for name, entry in pairs(draft.heads or {}) do
    local base = seeded.heads[name]
    if base == nil then
      count = count + 1
    else
      for _, field in ipairs(FIELDS) do
        if not equal(entry[field], base[field]) then count = count + 1 end
      end
    end
  end
  for name in pairs(seeded.heads or {}) do
    if draft.heads[name] == nil then count = count + 1 end
  end
  return count
end

-- ------------------------------------------------------------- actions

local function snapTo(payload, anchorName, side)
  local entry = draft.heads[payload]
  local anchor = draft.heads[anchorName]
  local target = head(anchorName)
  if entry == nil or anchor == nil or target == nil or payload == anchorName then return end
  local anchorRect = monitorlib.rect(anchor, target)
  local rect = monitorlib.rect(entry, head(payload))
  if side == "swap" then
    anchor.x, anchor.y, entry.x, entry.y = entry.x, entry.y, anchor.x, anchor.y
  elseif side == "left" then
    entry.x, entry.y = anchorRect.x - rect.w, anchorRect.y
  elseif side == "right" then
    entry.x, entry.y = anchorRect.x + anchorRect.w, anchorRect.y
  elseif side == "top" then
    entry.x, entry.y = anchorRect.x, anchorRect.y - rect.h
  else
    entry.x, entry.y = anchorRect.x, anchorRect.y + anchorRect.h
  end
  entry.enabled = true
  monitorlib.normalize(draft.heads, live.heads or {})
  selected = payload
  bump(nil)
  commit()
end

function onDrop(payload, value)
  if draft == nil then return end
  local anchorName, side = tostring(value):match("^([^|]+)|(%a+)$")
  if anchorName ~= nil then snapTo(tostring(payload), anchorName, side) end
end

local function arrange(direction)
  local names = {}
  for _, entry in ipairs(live.heads or {}) do
    local item = draft.heads[entry.name]
    if item ~= nil then
      table.insert(names, { name = entry.name, x = item.x, y = item.y })
    end
  end
  table.sort(names, function(a, b)
    if direction == "vertical" then
      if a.y ~= b.y then return a.y < b.y end
      return a.x < b.x
    end
    if a.x ~= b.x then return a.x < b.x end
    return a.y < b.y
  end)
  local order = {}
  for _, item in ipairs(names) do table.insert(order, item.name) end
  monitorlib.autoArrange(draft.heads, order, live.heads or {}, direction)
  bump(nil)
  commit()
end

local function resetDraft()
  seedDraft(true)
  commit()
end

-- ------------------------------------------------------------- controls

local function enumSelector(key, values, labels, value, onChange)
  local selectedIndex = -1
  for index, entry in ipairs(values) do
    if entry == value then selectedIndex = index - 1 end
  end
  return ui.select({
    key = "sel-" .. key .. "-" .. (generation[key] or 0) .. "." .. generationAll,
    options = labels,
    selectedIndex = selectedIndex,
    controlSize = "sm",
    width = 300,
    onChange = function(index)
      local picked = values[(tonumber(index) or 0) + 1]
      if picked ~= nil then onChange(picked) end
    end,
  })
end

local function modeLabels(modes)
  local labels = { tr("mon.preferred") }
  for _, mode in ipairs(modes) do table.insert(labels, mode) end
  return labels
end

local function modeValues(modes)
  local values = { "preferred" }
  for _, mode in ipairs(modes) do table.insert(values, mode) end
  return values
end

local function numberField(name, field, value, option, extraKey)
  local key = name .. "-" .. field
  local focus = numberFocus[key] == true
  numberFocus[key] = nil
  local function apply(text)
    local nextValue = snap(option, text)
    if nextValue == nil then return nil end
    draft.heads[name][field] = nextValue
    return nextValue
  end
  return ui.input({
    key = "num-" .. key .. "-" .. tostring(numberRev[key] or 0) .. "." .. generationAll
      .. "-" .. tostring(extraKey or ""),
    value = fmt(value),
    width = 84,
    controlSize = "sm",
    focus = focus or nil,
    onChange = function(text)
      if apply(text) ~= nil then
        commit()
      elseif not partialNumber(text) then
        numberFocus[key] = true
        bump(key)
        commit()
      end
    end,
    onSubmit = function(text)
      bump(key)
      apply(text)
      numberFocus[key] = true
      commit()
    end,
  })
end

local function fieldRow(label, control, hint)
  local text = { ui.label({ text = label, fontSize = 13 }) }
  if hint ~= nil then
    table.insert(text, ui.label({
      text = hint,
      fontSize = 11,
      color = "on_surface_variant",
      maxLines = 2,
    }))
  end
  return ui.row({ gap = 10, align = "center", paddingV = 2 }, {
    ui.column({ gap = 1, flexGrow = 1 }, text),
    control,
  })
end

local function section(title, children)
  local body = { ui.label({ text = title, fontSize = 12, fontWeight = "bold", color = "primary" }) }
  for _, child in ipairs(children) do
    if child ~= nil then table.insert(body, child) end
  end
  return ui.column({ gap = 4, padding = 12, radius = 12, fill = "surface_container/0.45" }, body)
end

-- ------------------------------------------------------------- schematic

local function schematic()
  local rects = {}
  local minX, minY, maxX, maxY = nil, nil, nil, nil
  for _, entry in ipairs(live.heads or {}) do
    local item = draft.heads[entry.name]
    if item ~= nil and item.enabled then
      local rect = monitorlib.rect(item, entry)
      table.insert(rects, { name = entry.name, rect = rect })
      if minX == nil or rect.x < minX then minX = rect.x end
      if minY == nil or rect.y < minY then minY = rect.y end
      if maxX == nil or rect.x + rect.w > maxX then maxX = rect.x + rect.w end
      if maxY == nil or rect.y + rect.h > maxY then maxY = rect.y + rect.h end
    end
  end
  if minX == nil then return nil end
  local spanX = math.max(1, maxX - minX)
  local spanY = math.max(1, maxY - minY)
  local cols = 20
  local cell = spanX / cols
  local rows = math.max(1, math.ceil(spanY / cell - 0.001))
  if rows > 6 then
    rows = 6
    cell = math.max(spanX / cols, spanY / rows)
  end
  local top = {}
  for row = 1, rows do
    local cells = {}
    for col = 1, cols do
      local x = minX + (col - 0.5) * cell
      local y = minY + (row - 0.5) * cell
      local owner = nil
      for _, item in ipairs(rects) do
        local rect = item.rect
        if x >= rect.x and x < rect.x + rect.w and y >= rect.y and y < rect.y + rect.h then
          owner = item.name
        end
      end
      local active = owner ~= nil and owner == selected
      table.insert(cells, ui.box({
        key = "cell-" .. row .. "-" .. col,
        width = 13,
        height = 13,
        radius = 2,
        fill = owner == nil and "surface_container/0.35" or (active and "primary" or "primary/0.45"),
        tooltip = owner,
        onClick = owner ~= nil and function()
          selected = owner
          render()
        end or nil,
      }))
    end
    table.insert(top, ui.row({ gap = 1 }, cells))
  end
  return ui.column({ gap = 4 }, {
    ui.row({ gap = 8, align = "center" }, {
      ui.label({ text = tr("mon.surface"), fontSize = 12, color = "on_surface_variant", flexGrow = 1 }),
      ui.label({
        text = tr("mon.surface_size", { w = maxX - minX, h = maxY - minY }),
        fontSize = 11,
        color = "on_surface_variant",
      }),
    }),
    ui.column({ gap = 1 }, top),
  })
end

-- ------------------------------------------------------------- cards

local function headSummary(name)
  local entry = draft.heads[name]
  local target = head(name)
  if entry == nil or target == nil then return "" end
  local rect = monitorlib.rect(entry, target)
  local parts = { string.format("%d,%d", entry.x, entry.y), string.format("%dx%d", rect.w, rect.h) }
  if entry.mode ~= nil and entry.mode ~= "preferred" then table.insert(parts, entry.mode) end
  return table.concat(parts, " · ")
end

local function card(name)
  local entry = draft.heads[name]
  local target = head(name)
  if entry == nil or target == nil then return nil end
  local active = selected == name
  local badges = {
    ui.label({
      text = tr(entry.enabled and "mon.enabled" or "mon.disabled"),
      fontSize = 10,
      color = entry.enabled and "primary" or "on_surface_variant",
    }),
  }
  if entry.known == false then
    table.insert(badges, ui.label({ text = tr("mon.new"), fontSize = 10, color = "on_surface_variant" }))
  end
  -- The card is the drop target, so dragging one card onto another swaps them
  -- without aiming at the 30 px dock arrows.
  return ui.dropZone({
    key = "mon-card-" .. name,
    accepts = { "monitor" },
    value = name .. "|swap",
    onDrop = "onDrop",
    hitSlop = 4,
  }, { ui.dragSource({
    key = "mon-" .. name,
    dragType = "monitor",
    payload = name,
    previewAncestor = 0,
    grabCursor = true,
    tooltip = tr("mon.drag_hint"),
    onClick = function()
      selected = name
      render()
    end,
  }, {
    ui.column({
      gap = 3,
      padding = 8,
      radius = 8,
      fill = active and "primary/0.18" or "surface_container/0.3",
      opacity = entry.enabled and nil or 0.55,
    }, {
      ui.row({ gap = 6, align = "center" }, {
        ui.glyph({ name = "device-desktop", size = 16, color = active and "primary" or "on_surface_variant" }),
        ui.label({
          text = name,
          fontSize = 13,
          fontWeight = "bold",
          fontFamily = "monospace",
          flexGrow = 1,
          maxLines = 1,
        }),
        ui.row({ gap = 6, align = "center" }, badges),
      }),
      ui.label({
        text = headSummary(name),
        fontSize = 10,
        color = "on_surface_variant",
        maxLines = 1,
      }),
    }),
  }) })
end

-- ------------------------------------------------------------- detail

local function dockRow(anchorName)
  local sides = {
    { "left", "arrow-narrow-left" },
    { "right", "arrow-narrow-right" },
    { "top", "arrow-narrow-up" },
    { "bottom", "arrow-narrow-down" },
  }
  local zones = {}
  for _, side in ipairs(sides) do
    table.insert(zones, ui.dropZone({
      key = "drop-" .. anchorName .. "-" .. side[1],
      accepts = { "monitor" },
      value = anchorName .. "|" .. side[1],
      onDrop = "onDrop",
      direction = "row",
      width = 30,
      height = 26,
      radius = 6,
      fill = "surface_container/0.6",
      align = "center",
      justify = "center",
      hitSlop = 6,
      expandOnDrag = true,
    }, { ui.glyph({ name = side[2], size = 13, color = "on_surface_variant" }) }))
  end
  return ui.row({ gap = 6, align = "center", paddingV = 2 }, {
    ui.label({
      text = anchorName,
      fontSize = 12,
      fontFamily = "monospace",
      flexGrow = 1,
      maxLines = 1,
    }),
    ui.row({ gap = 4 }, zones),
  })
end

local function detail()
  if selected == nil then return nil end
  local entry = draft.heads[selected]
  local target = head(selected)
  if entry == nil or target == nil then return nil end
  local modes = monitorlib.modes(target)

  local identity = {
    ui.glyph({ name = "device-desktop", size = 22, color = "primary" }),
    ui.column({ gap = 2, flexGrow = 1 }, {
      ui.label({ text = selected, fontSize = 17, fontWeight = "bold", fontFamily = "monospace", maxLines = 1 }),
      ui.label({
        text = monitorlib.identifier(target),
        fontSize = 11,
        color = "on_surface_variant",
        maxLines = 2,
      }),
    }),
  }

  local display = section(tr("mon.section_display"), {
    ui.row({ gap = 10, align = "center" }, {
      ui.column({ gap = 1, flexGrow = 1 }, {
        ui.label({ text = tr("mon.enabled_label"), fontSize = 13 }),
        ui.label({
          text = tr(entry.enabled and "mon.enabled_hint" or "mon.disabled_hint"),
          fontSize = 11,
          color = "on_surface_variant",
          maxLines = 2,
        }),
      }),
      ui.toggle({
        key = "enable-" .. selected,
        checked = entry.enabled == true,
        onChange = function(state)
          entry.enabled = state == "true"
          bump(nil)
          commit()
        end,
      }),
    }),
    fieldRow(
      tr("mon.mode"),
      enumSelector("mode-" .. selected, modeValues(modes), modeLabels(modes), entry.mode, function(value)
        entry.mode = value
        bump("mode-" .. selected)
        commit()
      end),
      tr("mon.mode_hint")
    ),
    fieldRow(
      tr("mon.scale"),
      numberField(selected, "scale", entry.scale, { step = 0.25, min = 0.25, max = 4 }),
      tr("mon.scale_hint")
    ),
  })

  local transformLabels = {}
  for _, index in ipairs(TRANSFORM_LABELS) do
    table.insert(transformLabels, tr("mon.transform." .. tostring(index)))
  end

  local arrangement = section(tr("mon.section_arrange"), {
    fieldRow(
      tr("mon.transform_label"),
      enumSelector("transform-" .. selected, TRANSFORM_LABELS, transformLabels, entry.transform, function(value)
        entry.transform = value
        bump("transform-" .. selected)
        commit()
      end),
      tr("mon.transform_hint")
    ),
    fieldRow(
      tr("mon.x"),
      numberField(selected, "x", entry.x, { step = 1, min = 0 }),
      tr("mon.xy_hint")
    ),
    fieldRow(
      tr("mon.y"),
      numberField(selected, "y", entry.y, { step = 1, min = 0 })
    ),
    ui.row({ gap = 8, justify = "end" }, {
      ui.button({
        text = tr("mon.arrange_h"),
        glyph = "layout-align-left",
        variant = "outline",
        controlSize = "sm",
        onClick = function() arrange("horizontal") end,
      }),
      ui.button({
        text = tr("mon.arrange_v"),
        glyph = "layout-align-top",
        variant = "outline",
        controlSize = "sm",
        onClick = function() arrange("vertical") end,
      }),
    }),
  })

  local anchors = {}
  for _, name in ipairs(headNames()) do
    if name ~= selected then table.insert(anchors, dockRow(name)) end
  end
  local docking = nil
  if #anchors > 0 then
    local body = {
      ui.label({ text = tr("mon.dock_help"), fontSize = 11, color = "on_surface_variant", maxLines = 3 }),
    }
    for _, row in ipairs(anchors) do table.insert(body, row) end
    docking = section(tr("mon.section_dock"), body)
  end

  return { identity = identity, display = display, arrangement = arrangement, docking = docking }
end

-- ------------------------------------------------------------- banner

local function reasonText(code, params, detail)
  if code == nil or code == "" then return "" end
  local key = "reason." .. tostring(code)
  local text = tr(key, params)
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
    text = tr("mon.banner_applying", { profile = txn.profile or "?" })
  elseif status == "pending" then
    text = tr("mon.banner_pending", { left = txn.left or 0, profile = txn.profile or "?" })
    color = "primary"
  elseif status == "applied" then
    text = tr("mon.banner_applied", { profile = txn.profile or "?" })
    color = "primary"
  elseif status == "reverting" then
    text = tr("mon.banner_reverting")
  elseif status == "reverted" then
    text = tr("mon.banner_reverted")
    color = "primary"
  else
    text = tr("mon.banner_failed", { reason = reasonText(txn.message, txn.params, txn.detail) })
    if txn.rolled_back then text = text .. " " .. tr("mon.banner_rolled_back") end
    color = "error"
  end

  local row = { ui.label({ text = text, color = color, fontSize = 13, flexGrow = 1, maxLines = 4 }) }
  if status == "pending" then
    table.insert(row, ui.button({
      text = tr("mon.keep"),
      glyph = "check",
      variant = "primary",
      controlSize = "sm",
      onClick = function() send("monitors_keep") end,
    }))
    table.insert(row, ui.button({
      text = tr("mon.rollback"),
      glyph = "arrow-back-up",
      variant = "outline",
      controlSize = "sm",
      onClick = function() send("monitors_revert") end,
    }))
  elseif status == "applied" or status == "reverted" or status == "failed" then
    table.insert(row, ui.button({
      glyph = "x",
      variant = "ghost",
      controlSize = "sm",
      tooltip = tr("mon.dismiss"),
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

-- ------------------------------------------------------------- frame

local function profileCard()
  local body = {}
  if live.active ~= nil then
    table.insert(body, ui.label({
      text = tr("mon.active", { profile = live.active }),
      fontSize = 12,
      color = "on_surface_variant",
      maxLines = 2,
    }))
  else
    table.insert(body, ui.label({
      text = tr("mon.no_profile"),
      fontSize = 12,
      color = "error",
      maxLines = 3,
    }))
  end
  if live.generated then
    table.insert(body, ui.row({ gap = 10, align = "center" }, {
      ui.glyph({ name = "alert-triangle", size = 16, color = "error" }),
      ui.label({
        text = tr("mon.generated", { profile = live.active or "?" }),
        fontSize = 12,
        color = "error",
        flexGrow = 1,
        maxLines = 4,
      }),
    }))
    table.insert(body, ui.row({ gap = 8, justify = "end" }, {
      ui.button({
        text = tr("mon.generated_remove"),
        variant = "outline",
        controlSize = "sm",
        enabled = not isBusy(),
        tooltip = tr("mon.generated_remove_hint"),
        onClick = function() send("display_mode_off") end,
      }),
    }))
  end
  if live.reachable == false then
    table.insert(body, ui.label({
      text = tr("mon.kanshi_unreachable"),
      fontSize = 12,
      color = "error",
      maxLines = 3,
    }))
  end
  if live.error ~= nil then
    table.insert(body, ui.label({
      text = tr("mon.read_error", { error = live.error }),
      fontSize = 11,
      color = "error",
      maxLines = 3,
    }))
  end
  return ui.column({ gap = 6 }, body)
end

local function invalidReason()
  if draft == nil or type(live.profile) ~= "table" then return nil end
  local ok, code, params = monitorlib.validate(draft, live.heads or {}, live.profile)
  if ok then return nil end
  return reasonText(code, params, nil)
end

function render()
  if not isOpen then return end
  if draft == nil then seedDraft(true) end
  if draft == nil then
    panel.render(ui.column({ gap = 10, padding = 4 }, {
      ui.label({ text = tr("mon.no_profile"), fontSize = 13, color = "on_surface_variant" }),
    }))
    return
  end

  local children = {}
  table.insert(children, ui.row({ gap = 10, align = "center" }, {
    ui.glyph({ name = "device-desktop", size = 22, color = "primary" }),
    ui.label({ text = tr("mon.title"), fontSize = 17, fontWeight = "bold", flexGrow = 1 }),
    ui.button({
      glyph = "refresh",
      variant = "ghost",
      controlSize = "sm",
      tooltip = tr("mon.refresh"),
      onClick = function() send("refresh") end,
    }),
    ui.button({
      glyph = "x",
      variant = "ghost",
      controlSize = "sm",
      tooltip = tr("mon.close"),
      onClick = function() panel.close() end,
    }),
  }))

  for _, node in ipairs({ profileCard() }) do table.insert(children, node) end
  local message = banner()
  if message ~= nil then table.insert(children, message) end

  local surface = schematic()
  if surface ~= nil then table.insert(children, surface) end

  local cards = {}
  for _, name in ipairs(headNames()) do
    local node = card(name)
    if node ~= nil then table.insert(cards, node) end
  end

  local body
  if #cards == 0 then
    body = ui.column({ gap = 8, padding = 20, align = "center" }, {
      ui.glyph({ name = "device-desktop", size = 28, color = "on_surface_variant" }),
      ui.label({ text = tr("mon.no_heads"), fontSize = 13, color = "on_surface_variant", maxLines = 3 }),
    })
  else
    local detailNodes = {}
    local info = detail()
    if info ~= nil then
      for _, node in ipairs(info.identity) do table.insert(detailNodes, node) end
      table.insert(detailNodes, info.display)
      table.insert(detailNodes, info.arrangement)
      if info.docking ~= nil then table.insert(detailNodes, info.docking) end
    end
    body = ui.row({ gap = 12, flexGrow = 1 }, {
      ui.column({ width = 300, gap = 6 }, {
        ui.label({ text = tr("mon.heads"), fontSize = 12, color = "on_surface_variant" }),
        ui.scroll({ key = "monitor-list", flexGrow = 1, gap = 6 }, cards),
      }),
      ui.scroll({ key = "monitor-detail-" .. tostring(selected), flexGrow = 1, gap = 10 }, detailNodes),
    })
  end
  table.insert(children, ui.column({ flexGrow = 1 }, { body }))

  local count = changes()
  local reason = invalidReason()
  local editable = type(live.profile) == "table" and not live.generated
  local footer = {
    ui.label({
      text = reason or (count > 0 and tr("mon.unsaved", { n = count }) or tr("mon.no_changes")),
      fontSize = 12,
      color = reason ~= nil and "error" or (count > 0 and "primary" or "on_surface_variant"),
      flexGrow = 1,
      maxLines = 2,
    }),
    ui.button({
      text = tr("mon.reset"),
      variant = "ghost",
      controlSize = "sm",
      enabled = count > 0 and not isBusy(),
      onClick = resetDraft,
    }),
    ui.button({
      text = tr("mon.apply"),
      glyph = "check",
      variant = "primary",
      controlSize = "sm",
      enabled = count > 0 and reason == nil and editable and not isBusy(),
      onClick = function()
        if isBusy() or reason ~= nil then return end
        send("monitors_apply", { draft = copy(draft) })
      end,
    }),
  }
  table.insert(children, ui.row({ gap = 8, align = "center" }, footer))

  panel.render(ui.column({ gap = 10, padding = 4, flexGrow = 1 }, children))
end

-- ------------------------------------------------------------- lifecycle

noctalia.state.watch("hd.monitors", function(value)
  live = value or live
  seedDraft(false)
  render()
end)
noctalia.state.watch("hd.monTxn", function(value)
  txn = value or txn
  -- The applied draft is the new baseline; without this the footer would keep
  -- counting changes the file already has.
  if txn.status == "applied" and draft ~= nil then seeded = copy(draft) end
  render()
end)

function onOpen()
  isOpen = true
  seedDraft(draft == nil)
  send("refresh")
  render()
end

function onClose()
  isOpen = false
end

-- noctalia msg plugin simon/hyprland-devices:monitors all monitor <name>
function onIpc(event, payload)
  if event == "monitor" and type(payload) == "string" and head(payload) ~= nil then
    selected = payload
  end
  render()
end

-- monitors.luau against a fake declarative UI: draft seeding from the kanshi
-- profile, numeric fields, drag/drop snapping, validation and requests.
local t = dofile("tests/helper.lua")
local loader = dofile("tests/load.lua")
local monitorlib = loader.load("lib/monitor.luau")

local function copy(value)
  if type(value) ~= "table" then return value end
  local out = {}
  for key, entry in pairs(value) do out[key] = copy(entry) end
  return out
end

local MONCONF = [[profile docked {
    output "LG Electronics 22EA63 *"           enable mode preferred position 0,0 transform 90 scale 1
    output "Microstep MSI MAG321CQR *"         enable mode preferred position 1080,0 transform normal scale 1
    output "LG Electronics LG FULL HD Unknown" enable mode preferred position 3640,0 transform 270 scale 1
    output "AU Optronics 0x229E Unknown"       enable mode preferred position 4720,0 transform normal scale 1
    exec /home/steimer/.local/bin/kanshi-applied
}
]]

local heads = {
  { name = "DP-5", make = "LG Electronics", model = "22EA63", serial = "0x01010101",
    x = 0, y = 0, width = 1920, height = 1080, refreshRate = 60, scale = 1, transform = 1,
    availableModes = { "1920x1080@60.00Hz" } },
  { name = "HDMI-A-1", make = "Microstep", model = "MSI MAG321CQR", serial = "KA3H028500188",
    x = 1080, y = 0, width = 2560, height = 1440, refreshRate = 143.972, scale = 1, transform = 0,
    availableModes = { "2560x1440@143.97Hz" } },
  { name = "DP-6", make = "LG Electronics", model = "LG FULL HD", serial = "",
    x = 3640, y = 0, width = 1920, height = 1080, refreshRate = 60, scale = 1, transform = 3,
    availableModes = { "1920x1080@60.00Hz" } },
  { name = "eDP-1", make = "AU Optronics", model = "0x229E", serial = "",
    x = 4720, y = 0, width = 1920, height = 1080, refreshRate = 89.998, scale = 1, transform = 0,
    availableModes = { "1920x1080@90.00Hz" } },
}

local strings = {
  ["reason.mon_overlap"] = "overlap",
  ["reason.mon_edp_docked"] = "edp-docked",
  ["mon.apply"] = "apply",
  ["mon.reset"] = "reset",
  ["mon.keep"] = "keep",
  ["mon.rollback"] = "rollback",
  ["mon.generated"] = "generated",
}

local host = { state = {}, watchers = {}, rendered = nil, closed = false, requests = {} }

local fake = {
  tr = function(key) return strings[key] or key end,
  getenv = function() return "/home/test" end,
  togglePanel = function() end,
  nowMs = function() return 1 end,
  state = {
    get = function(key) return copy(host.state[key]) end,
    set = function(key, value)
      host.state[key] = copy(value)
      if key == "hd.request" then table.insert(host.requests, copy(value)) end
      for _, watcher in ipairs(host.watchers[key] or {}) do watcher(copy(value)) end
    end,
    watch = function(key, watcher)
      host.watchers[key] = host.watchers[key] or {}
      table.insert(host.watchers[key], watcher)
    end,
  },
}

local function element(kind)
  return function(props, children)
    return { kind = kind, props = props or {}, children = children }
  end
end

local ui = {}
for _, name in ipairs({
  "label", "row", "column", "scroll", "button", "toggle",
  "slider", "select", "input", "glyph", "box", "dragSource", "dropZone",
}) do
  ui[name] = element(name)
end

local env = setmetatable({
  noctalia = fake,
  ui = ui,
  panel = {
    render = function(node) host.rendered = node end,
    close = function() host.closed = true end,
  },
  require = function(path)
    local dep = path:gsub("^%./", "")
    return loader.load(dep)
  end,
}, { __index = _G })

local function loadProfiles()
  local parsed = assert(monitorlib.parseConfig(MONCONF))
  return monitorlib.findProfile(parsed, "docked")
end

local function publishMonitors(overrides)
  local payload = {
    heads = copy(heads),
    active = "docked",
    reachable = true,
    profiles = { "docked", "mobil", "intern" },
    profile = copy(loadProfiles()),
    generated = false,
    path = "/home/test/.config/kanshi/config",
  }
  for key, value in pairs(overrides or {}) do payload[key] = value end
  fake.state.set("hd.monitors", payload)
end

publishMonitors()
fake.state.set("hd.monTxn", { status = "idle" })

local chunk, compileErr = loadfile("monitors.luau", "t", env)
assert(chunk, compileErr)
chunk()

local function walk(node, visit)
  if type(node) ~= "table" then return end
  visit(node)
  for _, child in ipairs(node.children or {}) do walk(child, visit) end
end

local function find(kind, predicate)
  local found = nil
  walk(host.rendered, function(node)
    if found == nil and node.kind == kind and predicate(node.props or {}) then found = node end
  end)
  return found
end

local function findIn(root, kind, predicate)
  local found = nil
  walk(root, function(node)
    if found == nil and node.kind == kind and predicate(node.props or {}) then found = node end
  end)
  return found
end

local function draft()
  return host.state["hd.monDraft"]
end

local function applyButton()
  return find("button", function(p) return p.text == "apply" end)
end

-- ---------------------------------------------------------------- open

env.onOpen()
t.check("monitors renders on open", host.rendered ~= nil)
t.equal("open asks for a refresh", host.state["hd.request"].op, "refresh")
t.equal("draft seeds the profile", draft().profile, "docked")
t.equal("draft seeds the position", draft().heads["DP-6"].x, 3640)
t.equal("draft seeds the transform", draft().heads["DP-6"].transform, 3)
t.equal("draft seeds the mode", draft().heads["DP-5"].mode, "preferred")
t.equal("draft seeds enabled", draft().heads["eDP-1"].enabled, true)
t.check("head list rendered", find("scroll", function(p) return p.key == "monitor-list" end) ~= nil)
t.check("every head has a card", find("dragSource", function(p) return p.payload == "eDP-1" end) ~= nil)
t.check("surface grid rendered", find("box", function(p) return p.key == "cell-1-1" end) ~= nil)
t.equal("apply disabled without changes", applyButton() and applyButton().props.enabled, false)

local gaps = 0
walk(host.rendered, function(node)
  local children = node.children
  if children == nil then return end
  local max = 0
  for key in pairs(children) do
    if type(key) == "number" then max = math.max(max, key) end
  end
  for index = 1, max do
    if children[index] == nil then gaps = gaps + 1 end
  end
end)
t.equal("no nil gaps in the tree", gaps, 0)

-- ---------------------------------------------------------------- fields

local function field(name, axis)
  return find("input", function(p)
    local key = tostring(p.key)
    return key:find("num-" .. name .. "-" .. axis, 1, true) ~= nil
  end)
end

-- The detail pane shows the selected head; the first head is selected on open.
find("dragSource", function(p) return p.payload == "DP-6" end).props.onClick()

t.check("x field exists", field("DP-6", "x") ~= nil)
t.equal("x field shows the draft", field("DP-6", "x") and field("DP-6", "x").props.value, "3640")

field("DP-6", "y").props.onChange("1080")
t.equal("typing writes the draft", draft().heads["DP-6"].y, 1080)
t.equal("typing enables apply", applyButton() and applyButton().props.enabled, true)
t.equal("typing sends no request", host.state["hd.request"].op, "refresh")

field("DP-6", "y").props.onChange("10.7")
t.equal("typing snaps to whole pixels", draft().heads["DP-6"].y, 11)
field("DP-6", "y").props.onChange("-5")
t.equal("typing clamps at zero", draft().heads["DP-6"].y, 0)

field("DP-6", "y").props.onChange("1080")
applyButton().props.onClick()
t.equal("apply sends the request", host.state["hd.request"].op, "monitors_apply")
t.equal("apply sends the draft", host.state["hd.request"].draft.heads["DP-6"].y, 1080)
t.equal("apply sends the profile", host.state["hd.request"].draft.profile, "docked")

-- ---------------------------------------------------------------- overlap

field("DP-6", "x").props.onChange("1100")
t.equal("overlap disables apply", applyButton() and applyButton().props.enabled, false)
t.check("overlap is explained", find("label", function(p) return p.text == "overlap" end) ~= nil)

local reset = find("button", function(p) return p.text == "reset" end)
t.check("reset exists", reset ~= nil)
reset.props.onClick()
t.equal("reset restores the profile", draft().heads["DP-6"].x, 3640)
t.equal("reset disables apply", applyButton() and applyButton().props.enabled, false)

-- ---------------------------------------------------------------- docked guard

find("dragSource", function(p) return p.payload == "eDP-1" end).props.onClick()

local toggle
walk(host.rendered, function(node)
  if toggle == nil and node.kind == "toggle" and tostring(node.props.key):find("enable-eDP-1", 1, true) then
    toggle = node
  end
end)
t.check("enable toggle exists", toggle ~= nil)
if toggle ~= nil then toggle.props.onChange("false") end
t.equal("disabled head goes into the draft", draft().heads["eDP-1"].enabled, false)
t.equal("docked refuses to drop eDP-1", applyButton() and applyButton().props.enabled, false)
t.check("the reason is shown", find("label", function(p) return p.text == "edp-docked" end) ~= nil)
t.check("a disable line is drawn as off", find("label", function(p) return p.text == "mon.disabled" end) ~= nil)

toggle.props.onChange("true")
t.equal("re-enabling clears the guard", applyButton() and applyButton().props.enabled, false)

-- ---------------------------------------------------------------- drag and drop

env.onDrop("eDP-1", "DP-5|bottom")
t.equal("drop snaps x to the anchor", draft().heads["eDP-1"].x, 0)
t.equal("drop snaps y below the anchor", draft().heads["eDP-1"].y, 1920)
t.equal("drop keeps the layout valid", applyButton().props.enabled, true)

env.onDrop("eDP-1", "eDP-1|left")
t.equal("a drop on itself is ignored", draft().heads["eDP-1"].y, 1920)

local cardZone = find("dropZone", function(p) return p.value == "DP-5|swap" end)
t.check("a card accepts drops", cardZone ~= nil)

env.onDrop("eDP-1", "DP-5|swap")
t.equal("swap moves the dragged head to the anchor", draft().heads["eDP-1"].y, 0)
t.equal("swap moves the anchor to the dragged position", draft().heads["DP-5"].y, 1920)
env.onDrop("DP-5", "eDP-1|swap")
t.equal("swapping back restores the dragged head", draft().heads["eDP-1"].y, 1920)
t.equal("swapping back restores the anchor", draft().heads["DP-5"].y, 0)

-- ---------------------------------------------------------------- auto arrange

-- Dropping selects the dropped head, so pick DP-6 again.
find("dragSource", function(p) return p.payload == "DP-6" end).props.onClick()
field("DP-6", "y").props.onChange("1080")
local vertical = find("button", function(p) return p.text == "mon.arrange_v" end)
t.check("auto arrange exists", vertical ~= nil)
vertical.props.onClick()
t.equal("vertical arrange starts at the top", draft().heads["DP-5"].y, 0)
t.equal("vertical arrange stacks the second head", draft().heads["HDMI-A-1"].y, 1920)
t.equal("vertical arrange stacks the third head", draft().heads["DP-6"].y, 3360)
t.equal("vertical arrange stacks the last head", draft().heads["eDP-1"].y, 5280)
t.equal("vertical arrange keeps one column", draft().heads["DP-6"].x, 0)
t.equal("arranged layout is valid", applyButton().props.enabled, true)

-- ---------------------------------------------------------------- applied baseline

host.state["hd.monTxn"] = { status = "applying", id = "7" }
for _, watcher in ipairs(host.watchers["hd.monTxn"] or {}) do
  watcher(copy(host.state["hd.monTxn"]))
end
t.equal("applying keeps apply blocked", applyButton() and applyButton().props.enabled, false)

host.state["hd.monTxn"] = { status = "applied", id = "7", profile = "docked" }
for _, watcher in ipairs(host.watchers["hd.monTxn"] or {}) do
  watcher(copy(host.state["hd.monTxn"]))
end
t.equal("applied clears the change count", find("label", function(p) return p.text == "mon.no_changes" end) ~= nil, true)
t.equal("applied disables apply", applyButton() and applyButton().props.enabled, false)

-- ---------------------------------------------------------------- pending banner

host.state["hd.monTxn"] = { status = "pending", id = "7", profile = "docked", left = 9 }
for _, watcher in ipairs(host.watchers["hd.monTxn"] or {}) do
  watcher(copy(host.state["hd.monTxn"]))
end
local keep = find("button", function(p) return p.text == "keep" end)
local rollback = find("button", function(p) return p.text == "rollback" end)
t.check("pending offers keep", keep ~= nil)
t.check("pending offers rollback", rollback ~= nil)
t.equal("pending blocks apply", applyButton() and applyButton().props.enabled, false)
keep.props.onClick()
t.equal("keep sends a request", host.state["hd.request"].op, "monitors_keep")
rollback.props.onClick()
t.equal("rollback sends a request", host.state["hd.request"].op, "monitors_revert")

-- ---------------------------------------------------------------- generated profile

publishMonitors({ generated = true, active = "alle" })
t.check("generated warning is shown", find("label", function(p) return p.text == "generated" end) ~= nil)
local strip = find("button", function(p) return p.text == "mon.generated_remove" end)
t.check("generated offers removal", strip ~= nil)
strip.props.onClick()
t.equal("removal sends a request", host.state["hd.request"].op, "display_mode_off")
t.equal("generated keeps apply blocked", applyButton() and applyButton().props.enabled, false)

-- ---------------------------------------------------------------- no profile

fake.state.set("hd.monitors", {
  heads = copy(heads), active = nil, profile = nil, generated = false, reachable = true,
})
t.check("missing profile is reported", find("label", function(p) return p.text == "mon.no_profile" end) ~= nil)
t.equal("missing profile blocks apply", applyButton() and applyButton().props.enabled, false)

-- ---------------------------------------------------------------- live edits survive

publishMonitors()
env.onOpen()
find("dragSource", function(p) return p.payload == "DP-6" end).props.onClick()
field("DP-6", "y").props.onChange("1080")
local edited = draft().heads["DP-6"].y
publishMonitors()
t.equal("a live refresh keeps the unsaved draft", draft().heads["DP-6"].y, edited)

local close = find("button", function(p) return p.tooltip == "mon.close" end)
t.check("close button exists", close ~= nil)
close.props.onClick()
t.equal("close closes the panel", host.closed, true)

-- ---------------------------------------------------------------- plugged heads

publishMonitors()
env.onOpen()
t.equal("draft covers every head", draft().heads["eDP-1"] ~= nil, true)
local keptY = draft().heads["DP-6"].y
local extra = copy(heads)
table.insert(extra, { name = "DP-9", make = "Test", model = "T", serial = "", x = 0, y = 2000,
  width = 1280, height = 720, refreshRate = 60, scale = 1, transform = 0,
  availableModes = { "1280x720@60.00Hz" } })
fake.state.set("hd.monitors", {
  heads = extra, active = "docked", profile = copy(loadProfiles()), generated = false, reachable = true,
})
t.equal("a plugged head joins the draft", draft().heads["DP-9"] ~= nil, true)
t.equal("the draft keeps its edits", draft().heads["DP-6"].y, keptY)

fake.state.set("hd.monitors", {
  heads = { extra[1] }, active = "docked", profile = copy(loadProfiles()), generated = false, reachable = true,
})
t.equal("an unplugged head leaves the draft", draft().heads["DP-6"], nil)

env.onClose()

t.done("monitors_test")

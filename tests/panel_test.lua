-- panel.luau against a fake declarative UI: exercises rendering, the
-- override/apply lifecycle and the setup card without a real Noctalia host.
local t = dofile("tests/helper.lua")
local loader = dofile("tests/load.lua")

local function copy(value)
  if type(value) ~= "table" then return value end
  local out = {}
  for key, entry in pairs(value) do out[key] = copy(entry) end
  return out
end

local host = {
  state = {},
  watchers = {},
  rendered = nil,
  closed = false,
  clipboard = nil,
  config = {},
}

local saved = {
  version = 1,
  revision = "r1",
  devices = {
    ["elan-touchpad"] = { settings = { sensitivity = 0.5 } },
    ["offline-pad"] = { settings = { tap_to_click = true }, kind = "touchpad" },
  },
}
host.state["hd.saved"] = copy(saved)
host.state["hd.devices"] = {
  items = {
    { name = "elan-mouse", address = "aa" },
    { name = "elan-touchpad", address = "bb" },
  },
  handwritten = { { path = "/home/test/.config/hypr/inputs.lua", count = 2 } },
}
host.state["hd.globals"] = {
  values = { ["input:sensitivity"] = 0.5, ["input:touchpad:tap-to-click"] = true },
}
host.state["hd.setup"] = {
  loaded = true,
  module = "noctalia-device-settings",
  file = "/home/test/.config/hypr/noctalia-device-settings.lua",
  conf = "/home/test/.config/hypr/hyprland.lua",
  state = "idle",
}
host.state["hd.txn"] = { status = "idle" }
host.state["hd.draft"] = { devices = copy(saved.devices) }

local fake = {
  tr = function(key) return key end,
  getConfig = function(key) return host.config[key] end,
  getenv = function() return "/home/test" end,
  copyToClipboard = function(text, mime)
    host.clipboard = { text = text, mime = mime }
    return true
  end,
  togglePanel = function() return true end,
  nowMs = function() return 1 end,
  state = {
    get = function(key) return copy(host.state[key]) end,
    set = function(key, value)
      host.state[key] = copy(value)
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
  "slider", "select", "input", "glyph", "box",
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

local chunk, compileErr = loadfile("panel.luau", "t", env)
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


env.onOpen()
t.check("panel renders on open", host.rendered ~= nil)
t.equal("open asks for a refresh", host.state["hd.request"].op, "refresh")
t.check("root is a column", host.rendered.kind == "column")
t.check("device list rendered", find("scroll", function(p) return p.key == "device-list" end) ~= nil)
t.check("detail for the first device", find("scroll", function(p) return p.key == "detail-elan-mouse" end) ~= nil)
t.check("handwritten warning", find("label", function(p) return p.text == "ui.handwritten" end) ~= nil)
t.check("pair hint", find("label", function(p) return p.text == "ui.same_physical" end) ~= nil)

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

local applyButton = find("button", function(p) return p.text == "ui.apply" end)
t.check("apply button exists", applyButton ~= nil)
t.equal("apply disabled without changes", applyButton and applyButton.props.enabled, false)

local override = find("button", function(p) return p.text == "ui.override" end)
t.check("override button exists", override ~= nil)
if override ~= nil then override.props.onClick() end
t.check("override changed the draft", next(host.state["hd.draft"].devices["elan-mouse"].settings) ~= nil)
t.check("override sent no request", host.state["hd.request"].op == "refresh")

applyButton = find("button", function(p) return p.text == "ui.apply" end)
t.equal("apply enabled after a change", applyButton and applyButton.props.enabled, true)
if applyButton ~= nil then applyButton.props.onClick() end
t.equal("apply sends a request", host.state["hd.request"].op, "apply")
t.equal("apply sends the draft", host.state["hd.request"].draft.devices["elan-mouse"] ~= nil, true)

local discard = find("button", function(p) return p.text == "ui.discard" end)
t.check("discard exists", discard ~= nil)
if discard ~= nil then discard.props.onClick() end
t.equal("discard restores the saved draft", host.state["hd.draft"].devices["elan-mouse"], nil)
t.equal("discard sends no request", host.state["hd.request"].op, "apply")

-- Numeric rows: the read-only value is an editable field next to the slider.
local sensitivityRow = find("row", function(p) return p.key == "opt-sensitivity" end)
t.check("sensitivity row exists", sensitivityRow ~= nil)
local sensitivityOverride = findIn(sensitivityRow, "button", function(p) return p.text == "ui.override" end)
t.check("sensitivity override exists", sensitivityOverride ~= nil)
if sensitivityOverride ~= nil then sensitivityOverride.props.onClick() end

local function sensitivityValue()
  return host.state["hd.draft"].devices["elan-mouse"].settings.sensitivity
end
local function sensitivityInput()
  return find("input", function(p) return tostring(p.key):find("sensitivity", 1, true) ~= nil end)
end
local function sensitivitySlider()
  return find("slider", function(p) return tostring(p.key):find("sensitivity", 1, true) ~= nil end)
end

t.check("sensitivity field exists", sensitivityInput() ~= nil)
t.equal("field seeds the inherited value", sensitivityInput() and sensitivityInput().props.value, "0.5")
local requestBeforeNumber = host.state["hd.request"].op

sensitivityInput().props.onChange("0.25")
t.equal("typing writes the draft", sensitivityValue(), 0.25)
t.equal("typing moves the slider", sensitivitySlider() and sensitivitySlider().props.value, 0.25)
t.equal("typing sends no request", host.state["hd.request"].op, requestBeforeNumber)

sensitivityInput().props.onChange("7")
t.equal("typing clamps to the field max", sensitivityValue(), 1)
t.equal("slider follows the clamp", sensitivitySlider() and sensitivitySlider().props.value, 1)

sensitivityInput().props.onChange("0.1234")
t.equal("typing snaps to the field step", sensitivityValue(), 0.12)

local treeBeforePartial = host.rendered
sensitivityInput().props.onChange("")
t.check("incomplete text leaves the field alone", host.rendered == treeBeforePartial)
t.equal("incomplete text keeps the draft", sensitivityValue(), 0.12)

sensitivityInput().props.onChange("abc")
t.equal("invalid text keeps the draft", sensitivityValue(), 0.12)
t.equal("invalid text restores the field", sensitivityInput() and sensitivityInput().props.value, "0.12")
t.equal("rejected text keeps keyboard focus", sensitivityInput() and sensitivityInput().props.focus, true)
t.equal("invalid text sends no request", host.state["hd.request"].op, requestBeforeNumber)

sensitivityInput().props.onChange("-0.4")
t.equal("negative typing writes the draft", sensitivityValue(), -0.4)
sensitivityInput().props.onSubmit("-0.4")
t.equal("Enter commits the typed value", sensitivityValue(), -0.4)
t.equal("Enter re-seeds the canonical text", sensitivityInput() and sensitivityInput().props.value, "-0.4")
t.equal("Enter keeps keyboard focus", sensitivityInput() and sensitivityInput().props.focus, true)
sensitivityInput().props.onSubmit("oops")
t.equal("Enter with invalid text keeps the draft", sensitivityValue(), -0.4)
t.equal("Enter with invalid text restores the field", sensitivityInput() and sensitivityInput().props.value, "-0.4")

sensitivitySlider().props.onChange("-0.33")
t.equal("slider writes the draft", sensitivityValue(), -0.33)
t.equal("slider re-seeds the field", sensitivityInput() and sensitivityInput().props.value, "-0.33")

local sensitivityUndo = findIn(find("row", function(p) return p.key == "opt-sensitivity" end), "button",
  function(p) return p.glyph == "arrow-back-up" end)
t.check("sensitivity undo exists", sensitivityUndo ~= nil)
if sensitivityUndo ~= nil then sensitivityUndo.props.onClick() end
t.equal("undo removes the override", sensitivityValue(), nil)
t.check("undo restores the inherited value", find("label", function(p) return p.text == "0.5" end) ~= nil)

-- Every numeric row gets the field, with that option's own min/max/step.
local scrollRow = find("row", function(p) return p.key == "opt-scroll_factor" end)
local scrollOverride = findIn(scrollRow, "button", function(p) return p.text == "ui.override" end)
t.check("scroll factor override exists", scrollOverride ~= nil)
if scrollOverride ~= nil then scrollOverride.props.onClick() end
local scrollInput = find("input", function(p) return tostring(p.key):find("scroll_factor", 1, true) ~= nil end)
t.check("scroll factor field exists", scrollInput ~= nil)
if scrollInput ~= nil then scrollInput.props.onChange("150") end
t.equal("scroll factor clamps to its own max",
  host.state["hd.draft"].devices["elan-mouse"].settings.scroll_factor, 100)
local scrollUndo = findIn(find("row", function(p) return p.key == "opt-scroll_factor" end), "button",
  function(p) return p.glyph == "arrow-back-up" end)
if scrollUndo ~= nil then scrollUndo.props.onClick() end
t.equal("scroll factor undo leaves no override",
  host.state["hd.draft"].devices["elan-mouse"].settings.scroll_factor, nil)

local mouseRow = find("row", function(p) return p.key == "dev-elan-mouse" end)
t.check("device row exists", mouseRow ~= nil)
if mouseRow ~= nil then mouseRow.props.onClick() end
t.check("selection switches the detail", find("scroll", function(p) return p.key == "detail-elan-mouse" end) ~= nil)

local manual = find("toggle", function(p) return p.key == "manual-elan-mouse" end)
t.check("manual kind toggle exists", manual ~= nil)
if manual ~= nil then manual.props.onChange("true") end
t.equal("manual kind touchpad", host.state["hd.draft"].devices["elan-mouse"].kind, "touchpad")
t.check("kind mismatch warning", find("label", function(p) return p.text == "ui.kind_manual_warning" end) ~= nil)
if manual ~= nil then manual.props.onChange("false") end
t.equal("manual kind back to auto", host.state["hd.draft"].devices["elan-mouse"].kind, nil)
t.check("kind warning gone", find("label", function(p) return p.text == "ui.kind_manual_warning" end) == nil)

local copyButton = find("button", function(p) return p.tooltip == "ui.copy_name" end)
t.check("copy button exists", copyButton ~= nil)
if copyButton ~= nil then copyButton.props.onClick() end
t.equal("copy uses the device name", host.clipboard and host.clipboard.text, "elan-mouse")

local resetDevice = find("button", function(p) return p.text == "ui.reset_device" end)
t.check("reset device exists", resetDevice ~= nil)

-- Revert is offered only with a backup.
t.equal("revert disabled without a backup", find("button", function(p) return p.text == "ui.revert" end).props.enabled, false)
local withBackup = copy(host.state["hd.saved"])
withBackup.lastBackup = { id = "r1", prefix = "/data/backups/apply-r1", hadFile = false, at = "now" }
fake.state.set("hd.saved", withBackup)
local revert = find("button", function(p) return p.text == "ui.revert" end)
t.equal("revert enabled with a backup", revert and revert.props.enabled, true)
if revert ~= nil then revert.props.onClick() end
t.equal("revert sends a request", host.state["hd.request"].op, "revert")

-- Error and setup states must render, not throw.
fake.state.set("hd.txn", { status = "failed", id = "r2", at = 2, message = "config_error", detail = "line 9", rolled_back = true })
t.check("failed banner rendered", find("label", function(p) return p.text:find("banner.failed", 1, true) ~= nil end) ~= nil)
t.check("rolled-back note", find("label", function(p) return p.text:find("banner.rolled_back", 1, true) ~= nil end) ~= nil)

fake.state.set("hd.setup", {
  loaded = false,
  state = "error",
  message = "custom_path",
  file = "/home/test/.config/elsewhere/settings.lua",
  conf = "/home/test/.config/hypr/hyprland.lua",
  backup = "/data/backups/hyprland.lua.before-setup-1",
})
t.check("setup error rendered", find("label", function(p) return p.text == "setup.custom_path" end) ~= nil)
t.check("no dead-end manual steps", find("label", function(p) return p.text == "setup.manual" end) == nil)

fake.state.set("hd.devices", { items = {}, handwritten = {} })
fake.state.set("hd.saved", { version = 1, revision = "", devices = {} })
local discardEmpty = find("button", function(p) return p.text == "ui.discard" end)
t.check("discard exists after the reset", discardEmpty ~= nil)
if discardEmpty ~= nil then discardEmpty.props.onClick() end
t.check("empty state renders", find("label", function(p) return p.text == "ui.no_devices" end) ~= nil)

-- A newly detected device starts at the configured sensitivity; 0 writes
-- nothing and keeps inheriting the Hyprland default.
host.config.default_sensitivity = -25
fake.state.set("hd.devices", { items = { { name = "fresh-pad" } }, handwritten = {} })
t.equal("new device seeds the configured sensitivity",
  host.state["hd.draft"].devices["fresh-pad"].settings.sensitivity, -0.25)
host.config.default_sensitivity = 0
fake.state.set("hd.devices", { items = { { name = "other-pad" } }, handwritten = {} })
t.equal("zero default leaves the new device alone",
  host.state["hd.draft"].devices["other-pad"], nil)
t.check("seeded device keeps its entry",
  host.state["hd.draft"].devices["fresh-pad"].settings.sensitivity == -0.25)

-- Discard stays discarded: a seeded device is not re-seeded until a reload.
host.config.default_sensitivity = -25
fake.state.set("hd.saved", { version = 1, revision = "", devices = {} })
local discardSeeded = find("button", function(p) return p.text == "ui.discard" end)
t.check("discard offered after seeding", discardSeeded ~= nil and discardSeeded.props.enabled == true)
if discardSeeded ~= nil then discardSeeded.props.onClick() end
t.equal("discard drops the seeded entry", host.state["hd.draft"].devices["fresh-pad"], nil)
fake.state.set("hd.devices", { items = { { name = "fresh-pad" } }, handwritten = {} })
t.equal("the seed does not return after discard", host.state["hd.draft"].devices["fresh-pad"], nil)

env.onClose()
t.check("close handled", true)

t.done("panel_test")

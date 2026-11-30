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

env.onClose()
t.check("close handled", true)

t.done("panel_test")

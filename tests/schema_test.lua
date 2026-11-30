local t = dofile("tests/helper.lua")
local loader = dofile("tests/load.lua")

local devices = loader.load("lib/devices.luau")
local catalog = loader.load("lib/catalog.luau")
local state = loader.load("lib/state.luau")

-- ---------------------------------------------------------------- catalog

t.equal("22 options", #catalog.options, 22)
local seen = {}
local kinds = { bool = true, int = true, float = true, choice = true, string = true }
local groups = {}
for _, group in ipairs(catalog.GROUPS) do groups[group] = true end
for _, option in ipairs(catalog.options) do
  t.check("unique key " .. option.key, seen[option.key] == nil)
  seen[option.key] = true
  t.check("kind of " .. option.key, kinds[option.kind] == true)
  t.check("group of " .. option.key, groups[option.group] == true)
  if option.kind == "choice" then
    t.check("choices of " .. option.key, type(option.choices) == "table" and #option.choices > 0)
  end
end
for _, key in ipairs({
  "enabled", "sensitivity", "accel_profile", "scroll_factor", "natural_scroll",
  "scroll_method", "scroll_button", "scroll_button_lock", "scroll_points",
  "left_handed", "middle_button_emulation", "tap_to_click", "tap_and_drag",
  "tap_button_map", "drag_lock", "drag_3fg", "clickfinger_behavior",
  "disable_while_typing", "flip_x", "flip_y", "rotation", "tags",
}) do
  t.check("has " .. key, catalog.byKey[key] ~= nil)
end

local names = catalog.fallbackNames()
t.equal("fallback name count", #names, 22)
t.equal("fallback tap-to-click", catalog.fallbackName(catalog.byKey.tap_to_click, "touchpad"), "input:touchpad:tap-to-click")
t.equal("no mouse fallback for tap", catalog.fallbackName(catalog.byKey.tap_to_click, "mouse"), nil)
t.equal("no fallback for enabled", catalog.fallbackName(catalog.byKey.enabled, "mouse"), nil)
local sorted = true
for index = 2, #names do
  if names[index - 1] > names[index] then sorted = false end
end
t.check("fallback names sorted", sorted)

-- ---------------------------------------------------------------- settings

local settings = catalog.validateSettings({
  sensitivity = 0.25,
  tap_to_click = true,
  drag_lock = 2,
  tags = "left desk",
})
t.check("valid settings accepted", type(settings) == "table" and settings.sensitivity == 0.25 and settings.drag_lock == 2)

local function rejected(label, value)
  local result, err = catalog.validateSettings(value)
  t.check(label .. " rejected", result == nil and type(err) == "string")
end
rejected("unknown key", { nope = 1 })
rejected("bool as string", { tap_to_click = "true" })
rejected("sensitivity above 1", { sensitivity = 1.01 })
rejected("sensitivity below -1", { sensitivity = -1.01 })
rejected("non-integer drag lock", { drag_lock = 1.5 })
rejected("drag lock above 2", { drag_lock = 3 })
rejected("bad scroll method", { scroll_method = "wheel" })
rejected("long tags", { tags = string.rep("x", 1025) })

-- ---------------------------------------------------------------- drafts

local draft, err = catalog.validateDraft({
  devices = {
    ["  ELAN 123  "] = { kind = "mouse", settings = {} },
    ["spark-mouse"] = { settings = { sensitivity = -0.5 } },
    ["empty"] = { settings = {} },
    ["empty-kind"] = { settings = {}, kind = nil },
  },
})
t.check("draft accepted: " .. tostring(err), draft ~= nil and draft["ELAN-123"] ~= nil)
t.equal("draft normalizes name", draft and draft["ELAN-123"] and true, true)
t.equal("draft keeps value", draft and draft["spark-mouse"].settings.sensitivity, -0.5)
t.equal("draft drops empty entry", draft and draft.empty, nil)
t.equal("draft drops empty-kind entry", draft and draft["empty-kind"], nil)

local function draftRejected(label, value)
  local result = catalog.validateDraft(value)
  t.check(label .. " rejected", result == nil)
end
draftRejected("non-table draft", { devices = 1 })
draftRejected("unknown device field", { devices = { a = { settings = {}, foo = 1 } } })
draftRejected("bad kind", { devices = { a = { settings = {}, kind = "pen" } } })
draftRejected("bad setting", { devices = { a = { settings = { sensitivity = 5 } } } })
draftRejected("bad name", { devices = { [123] = { settings = {} } } })

-- ---------------------------------------------------------------- state

local empty = state.migrate(nil)
t.equal("empty state version", empty.version, 1)
t.equal("empty state revision", empty.revision, "")
t.equal("empty state devices", next(empty.devices), nil)

local migrated, warnings = state.migrate({
  version = 99,
  revision = "r1",
  devices = {
    [" pad one "] = { settings = { sensitivity = 0.1, unknown = 1 }, kind = "touchpad" },
    ["bad"] = { settings = { sensitivity = "fast" } },
    ["kind"] = { settings = {}, kind = "pen" },
    ["gone"] = 5,
    ["empty"] = { settings = {} },
  },
  lastBackup = { id = "7", prefix = "/data/backups/apply-7", hadFile = true, at = "now" },
})
t.equal("migrate keeps revision", migrated.revision, "r1")
t.equal("migrate normalizes name", migrated.devices["pad-one"] ~= nil, true)
t.equal("migrate keeps valid setting", migrated.devices["pad-one"].settings.sensitivity, 0.1)
t.equal("migrate drops unknown setting", migrated.devices["pad-one"].settings.unknown, nil)
t.equal("migrate keeps kind", migrated.devices["pad-one"].kind, "touchpad")
t.equal("migrate drops bad device", migrated.devices.bad, nil)
t.equal("migrate drops bad kind", migrated.devices.kind, nil)
t.equal("migrate drops non-table device", migrated.devices.gone, nil)
t.equal("migrate drops empty device", migrated.devices.empty, nil)
t.equal("migrate keeps backup prefix", migrated.lastBackup.prefix, "/data/backups/apply-7")
t.check("migrate warns", #warnings >= 4)

local withoutBackup = state.migrate({ lastBackup = { id = "x" } })
t.equal("backup without prefix dropped", withoutBackup.lastBackup, nil)

-- ---------------------------------------------------------------- devices

t.equal("classify touchpad", devices.classify("elan079b:00-04f3:3245-touchpad"), "touchpad")
t.equal("classify trackpad", devices.classify("My-Trackpad"), "touchpad")
t.equal("classify mouse", devices.classify("spark-c98-mouse"), "mouse")
t.equal("manual kind wins", devices.effectiveKind("elan-touchpad", "mouse"), "mouse")

local rows = devices.rows({
  { name = "elan-mouse", address = "aa" },
  { name = "elan-touchpad", address = "bb" },
  { name = "spark-mouse", address = "cc" },
}, {
  ["offline-pad"] = { settings = { sensitivity = 0.2 }, kind = "touchpad" },
})
t.equal("four rows", #rows, 4)
t.equal("live first", rows[1].online, true)
t.equal("offline last", rows[4].name, "offline-pad")
t.equal("offline saved", rows[4].saved, true)
t.equal("online address", rows[1].address, "aa")
t.equal("pair hint mouse", rows[1].pair, "elan-touchpad")
t.equal("pair hint touchpad", rows[2].pair, "elan-mouse")
t.equal("no pair for spark", rows[3].pair, nil)

t.done("schema_test")

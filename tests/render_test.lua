local t = dofile("tests/helper.lua")
local loader = dofile("tests/load.lua")

local render = loader.load("lib/render.luau")
local catalog = loader.load("lib/catalog.luau")

local function build(state, revision, module)
  local text, err = render.render(state, catalog, revision or "rev-1", module or "noctalia-device-settings")
  assert(text, err)
  return text
end

-- Load the generated text with a fake hl.device, so escaping is proven by the
-- Lua parser itself, not by string comparison.
local function execute(text)
  local env = { specs = {} }
  env.hl = { device = function(spec) table.insert(env.specs, spec) end }
  local chunk, err = load(text, "=generated", "t", env)
  assert(chunk, err)
  chunk()
  return env.specs, env
end

local empty = build({ devices = {} }, "rev-empty")
t.check("revision global", empty:find("NOCTALIA_DEVICE_REVISION = \"rev-empty\"", 1, true) ~= nil)
t.check("module comment", empty:find('require("noctalia-device-settings")', 1, true) ~= nil)
local emptySpecs = execute(empty)
t.equal("empty has no blocks", #emptySpecs, 0)

local weird = 'weird"name\\'
local state = {
  devices = {
    zeta = { settings = {
      tap_to_click = false,
      sensitivity = 0.5,
      tags = 'a"b\\c\nd' .. string.char(1),
    } },
    alpha = { settings = { natural_scroll = false, rotation = 90 } },
    kindonly = { settings = {}, kind = "touchpad" },
    [weird] = { settings = { enabled = true } },
  },
}
local text = build(state, "rev-2")
t.check("false is written", text:find("tap_to_click = false", 1, true) ~= nil)
t.check("false is written again", text:find("natural_scroll = false", 1, true) ~= nil)
t.check("kind-only device skipped", text:find('name = "kindonly"', 1, true) == nil)
t.check("device names are sorted", text:find('name = "alpha"', 1, true) < text:find('name = "zeta"', 1, true))
local specs, env = execute(text)
t.equal("three device blocks", #specs, 3)
t.equal("first device sorted", specs[1].name, "alpha")
t.equal("second device sorted", specs[2].name, weird)
t.equal("third device sorted", specs[3].name, "zeta")
t.equal("false survives load", specs[1].natural_scroll, false)
t.equal("int survives load", specs[1].rotation, 90)
t.equal("float survives load", specs[3].sensitivity, 0.5)
t.equal("false survives load again", specs[3].tap_to_click, false)
t.equal("string survives load", specs[3].tags, state.devices.zeta.settings.tags)
t.equal("revision survives load", env.NOCTALIA_DEVICE_REVISION, "rev-2")

local weirdText = build({ devices = { [weird] = { settings = { enabled = true } } } })
local weirdSpecs = execute(weirdText)
t.equal("escaped device name", weirdSpecs[1].name, weird)
t.equal("empty string is a value", execute(build({ devices = { mouse = { settings = { tags = "" } } } }))[1].tags, "")
t.check("empty string written", build({ devices = { mouse = { settings = { tags = "" } } } }):find('tags = ""', 1, true) ~= nil)

-- Every field must appear in catalog order.
local values = {}
for _, option in ipairs(catalog.options) do
  if option.kind == "bool" then
    values[option.key] = true
  elseif option.kind == "choice" then
    values[option.key] = option.choices[1]
  elseif option.kind == "int" or option.kind == "float" then
    values[option.key] = option.min or 0
  else
    values[option.key] = "x"
  end
end
local allText = build({ devices = { all = { settings = values } } })
local previous = 0
local ordered = true
for _, option in ipairs(catalog.options) do
  local at = allText:find("\n  " .. option.key .. " =", 1, true)
  if at == nil or at < previous then ordered = false end
  previous = at or previous
end
t.check("fields in catalog order", ordered)
local allSpecs = execute(allText)
t.equal("one block with every field", #allSpecs, 1)
for _, option in ipairs(catalog.options) do
  t.equal("field " .. option.key, allSpecs[1][option.key], values[option.key])
end

-- Bad values are rejected before a file is written.
local function rejects(label, state2, fragment)
  local generated, err = render.render(state2, catalog, "r", "m")
  t.equal(label, generated, nil)
  t.check(label .. " names the field", type(err) == "string" and err:find(fragment, 1, true) ~= nil)
end
rejects("bad bool", { devices = { pad = { settings = { natural_scroll = "yes" } } } }, "natural_scroll")
rejects("bad int", { devices = { pad = { settings = { rotation = 1.5 } } } }, "rotation")
rejects("bad float", { devices = { pad = { settings = { sensitivity = 0 / 0 } } } }, "sensitivity")
rejects("infinite float", { devices = { pad = { settings = { sensitivity = math.huge } } } }, "sensitivity")
rejects("bad choice", { devices = { pad = { settings = { accel_profile = "fast" } } } }, "accel_profile")
rejects("bad string", { devices = { pad = { settings = { tags = 5 } } } }, "tags")

t.equal("missing revision", render.render({ devices = {} }, catalog, "", "m"), nil)
t.equal("missing devices", render.render({}, catalog, "r", "m"), nil)
t.equal("unknown kind", render.render({ devices = { x = { settings = { x = 1 } } } },
  { options = { { key = "x", kind = "weird" } } }, "r", "m"), nil)

-- module is only a comment; a newline in it must not become code.
local injected = build({ devices = {} }, "r", 'x\nhl.device({ name = "injected" })')
t.check("module cannot inject", injected:find("injected", 1, true) == nil)

t.done("render_test")

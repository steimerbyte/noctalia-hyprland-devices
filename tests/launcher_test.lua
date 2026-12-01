-- The launcher providers and the control-center tile against a fake host:
-- result shaping, the panel they toggle, and the tile's unavailable state.
local t = dofile("tests/helper.lua")

local function trim(text)
  return (text:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function load(path, env)
  local chunk, err = loadfile(path, "t", env)
  assert(chunk, err)
  chunk()
  return env
end

-- ---------------------------------------------------------------- launcher

local last, toggled
local function launcherEnv()
  return setmetatable({
    noctalia = {
      tr = function(key) return key end,
      togglePanel = function(id)
        toggled = id
        return true
      end,
      string = { trim = trim },
      -- Contains is enough to test the shaping; the shell scores subsequences.
      fuzzyScore = function(query, target)
        if target:lower():find(query, 1, true) ~= nil then return 1 end
        return nil
      end,
    },
    launcher = {
      setResults = function(text, results)
        last = { text = text, results = results }
      end,
    },
  }, { __index = _G })
end

local devices = load("launcher-devices.luau", launcherEnv())
devices.onQuery("")
t.equal("devices: empty text echoes", last.text, "")
t.equal("devices: empty text shows one hit", #last.results, 1)
t.equal("devices: hit id", last.results[1].id, "open")
t.equal("devices: title key", last.results[1].title, "launcher.devices.title")
t.equal("devices: subtitle key", last.results[1].subtitle, "launcher.devices.subtitle")
t.equal("devices: glyph", last.results[1].glyph, "mouse")
t.equal("devices: empty text scores first", last.results[1].score, 1)

devices.onQuery("  MAUS ")
t.equal("devices: keyword hit ignores case and spaces", #last.results, 1)
t.equal("devices: original text is passed back", last.text, "  MAUS ")
devices.onQuery("touchpad")
t.equal("devices: second keyword hits", #last.results, 1)
devices.onQuery("zzzz")
t.equal("devices: a miss returns nothing", #last.results, 0)

devices.onActivate("open")
t.equal("devices: activation opens its panel", toggled, "simon/hyprland-devices:panel")

local monitors = load("launcher-monitors.luau", launcherEnv())
monitors.onQuery("")
t.equal("monitors: empty text shows one hit", #last.results, 1)
t.equal("monitors: title key", last.results[1].title, "launcher.monitors.title")
t.equal("monitors: glyph", last.results[1].glyph, "device-desktop")
monitors.onQuery("bildschirm")
t.equal("monitors: German keyword hits", #last.results, 1)
monitors.onQuery("kanshi")
t.equal("monitors: tool keyword hits", #last.results, 1)
monitors.onQuery("maus")
t.equal("monitors: a device-word miss stays empty", #last.results, 0)
monitors.onActivate("open")
t.equal("monitors: activation opens its panel", toggled, "simon/hyprland-devices:monitors")

-- ---------------------------------------------------------------- tile

local tile, watcher
local function tileEnv()
  tile = { icon = nil }
  local state = {}
  local env = setmetatable({
    noctalia = {
      tr = function(key) return key end,
      togglePanel = function(id)
        toggled = id
        return true
      end,
      state = {
        get = function(key) return state[key] end,
        watch = function(key, fn) watcher = fn end,
      },
    },
    shortcut = {
      setIcon = function(icon)
        tile.icon = icon
      end,
      setLabel = function(text) tile.label = text end,
      setActive = function(value) tile.active = value end,
      setEnabled = function(value) tile.enabled = value end,
    },
  }, { __index = _G })
  return env, state
end

local env, state = tileEnv()
load("tile.luau", env)
t.equal("tile: no service renders unavailable", tile.label, "tile.unavailable")
t.equal("tile: unavailable is disabled", tile.enabled, false)
t.equal("tile: unavailable is inactive", tile.active, false)
t.equal("tile: icon", tile.icon, "mouse")

state["hd.devices"] = { items = { { name = "a" }, { name = "b" } } }
watcher(state["hd.devices"])
t.equal("tile: counts detected devices", tile.label, "2")
t.equal("tile: enabled once the service published", tile.enabled, true)
t.equal("tile: active with devices", tile.active, true)

state["hd.devices"] = { items = {} }
watcher(state["hd.devices"])
t.equal("tile: empty list names no devices", tile.label, "tile.none")
t.equal("tile: inactive without devices", tile.active, false)
t.equal("tile: still enabled", tile.enabled, true)

env.onClick()
t.equal("tile: click opens the device panel", toggled, "simon/hyprland-devices:panel")

t.done("launcher_test")

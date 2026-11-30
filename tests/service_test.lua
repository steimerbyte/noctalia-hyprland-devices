-- service.luau against a fake host: files in memory, processes queued and
-- completed by hand, /proc/uptime moved by the test.
local t = dofile("tests/helper.lua")
local decode = dofile("tests/json.lua")
local loader = dofile("tests/load.lua")

local GENERATED = "/home/test/.config/hypr/noctalia-device-settings.lua"
local CONF = "/home/test/.config/hypr/hyprland.lua"
local DATA = "/data"

local host

local function copy(value)
  if type(value) ~= "table" then return value end
  local out = {}
  for key, entry in pairs(value) do out[key] = copy(entry) end
  return out
end

local function jsonDecode(text)
  if host.encoded[text] ~= nil then return copy(host.encoded[text]) end
  local ok, value = pcall(decode, text)
  if ok then return value end
  return nil, "bad json"
end

local function ok(stdout)
  return { exitCode = 0, stdout = stdout or "", stderr = "", timedOut = false }
end

local function out(code, stdout)
  return { exitCode = code, stdout = stdout or "", stderr = "", timedOut = false }
end

local function err(code, stderr)
  return { exitCode = code, stdout = "", stderr = stderr or "error", timedOut = false }
end

local function boot(opts)
  opts = opts or {}
  host = {
    files = opts.files or {},
    procs = {},
    state = {},
    watchers = {},
    logs = {},
    encoded = {},
    encodedCount = 0,
    ms = 0,
    interval = nil,
  }
  host.files["/proc/uptime"] = host.files["/proc/uptime"] or "100.00 400.00\n"

  local fake = {
    pluginDataDir = function() return DATA end,
    pluginDir = function() return "/plugin" end,
    getConfig = function(key) return (opts.config or {})[key] end,
    expandPath = function(path) return (path:gsub("^~", "/home/test")) end,
    readFile = function(path) return host.files[path] end,
    writeFile = function(path, text)
      if opts.failWrite and path:find(opts.failWrite, 1, true) then return false, "disk full" end
      host.files[path] = text
      return true
    end,
    fileExists = function(path) return host.files[path] ~= nil end,
    renameFile = function(from, to)
      if host.files[from] == nil then return false, "missing" end
      host.files[to], host.files[from] = host.files[from], nil
      return true
    end,
    removeFile = function(path)
      host.files[path] = nil
      return true
    end,
    listDir = function(dir)
      local prefix = dir:gsub("%p", "%%%0") .. "/"
      local names = {}
      for path in pairs(host.files) do
        local name = path:match("^" .. prefix .. "([^/]+)$")
        if name ~= nil then table.insert(names, name) end
      end
      table.sort(names)
      return names
    end,
    fileInfo = function(path)
      if host.files[path] ~= nil then return { isDir = false } end
      return nil
    end,
    mkdirAll = function() return true end,
    nowMs = function() return 1000000 + host.ms end,
    log = function(message) table.insert(host.logs, message) end,
    setUpdateInterval = function(value) host.interval = value end,
    runAsync = function(argv, cb)
      if opts.noLaunch then return false end
      table.insert(host.procs, { argv = argv, cb = cb })
      return true
    end,
    json = {
      decode = jsonDecode,
      encode = function(value)
        host.encodedCount = host.encodedCount + 1
        local key = "__json" .. host.encodedCount
        host.encoded[key] = copy(value)
        return key
      end,
    },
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
    copyToClipboard = function() return true end,
  }

  local env = setmetatable({
    noctalia = fake,
    require = function(path)
      local dep = path:gsub("^%./", "")
      if dep:sub(1, 4) ~= "lib/" then dep = "lib/" .. dep end
      return loader.load(dep)
    end,
  }, { __index = _G })
  local chunk, compileErr = loadfile("service.luau", "t", env)
  assert(chunk, compileErr)
  chunk()
  host.env = env

  -- Startup: package.loaded check, then devices, then the options batch.
  if not opts.noProbe then
    local repl = take(function(argv) return argv[2] == "repl" end)
    assert(repl, "startup package.loaded probe")
    repl.cb(ok(opts.loaded == false and "nil" or "true"))
  end
  local devices = take(function(argv) return argv[2] == "devices" end)
  assert(devices, "startup devices")
  devices.cb(ok(opts.devicesJson or '{"mice":[]}'))
  local options = take(function(argv) return argv[2] == "--batch" end)
  assert(options, "startup options")
  options.cb(ok(opts.optionsOut or ""))
  return host
end

function take(pred)
  for index, proc in ipairs(host.procs) do
    if pred(proc.argv) then
      table.remove(host.procs, index)
      return proc
    end
  end
  return nil
end

local function finishRepl(text)
  local proc = take(function(argv) return argv[2] == "repl" end)
  assert(proc, "expected a hyprctl repl process")
  proc.cb(ok(text))
end

local function finishErrors(json)
  local proc = take(function(argv) return argv[2] == "configerrors" end)
  assert(proc, "expected hyprctl configerrors")
  proc.cb(ok(json or '[""]'))
end

local function finishDevices(json)
  local proc = take(function(argv) return argv[2] == "devices" end)
  assert(proc, "expected hyprctl devices")
  proc.cb(ok(json))
end

local function finishOptions(text)
  local proc = take(function(argv) return argv[2] == "--batch" end)
  assert(proc, "expected hyprctl --batch")
  proc.cb(ok(text))
end

local function finishLint(code, stderr)
  local proc = take(function(argv) return argv[1] == "luac" end)
  assert(proc, "expected luac -p")
  proc.cb(err(code or 0, stderr))
end

local function finishReload(code)
  local proc = take(function(argv) return argv[2] == "reload" end)
  assert(proc, "expected hyprctl reload")
  proc.cb(err(code or 0, "reload failed"))
end

local function finishSetupErr(code, stderr)
  local proc = take(function(argv) return argv[1] == "flock" end)
  assert(proc, "expected the setup flock")
  proc.cb(err(code, stderr))
end

local function backupFiles()
  local list = {}
  for path in pairs(host.files) do
    if path:find(DATA .. "/backups/", 1, true) then table.insert(list, path) end
  end
  return list
end

local function finishSetup(stdout)
  local proc = take(function(argv) return argv[1] == "flock" end)
  assert(proc, "expected the setup flock")
  proc.cb(ok(stdout or "added"))
end

local function send(request)
  host.state["hd.request"] = request
  -- set() copies before notifying, so push through the public state path.
  local watchers = host.watchers["hd.request"] or {}
  for _, watcher in ipairs(watchers) do watcher(copy(request)) end
end

local function tick(seconds)
  host.files["/proc/uptime"] = string.format("%.2f 400.00\n", seconds)
  host.env.update()
end

local function status() return host.state["hd.txn"] and host.state["hd.txn"].status end

local function request(op, draft)
  local seq = (host.state["hd.request"] and host.state["hd.request"].seq or 0) + 1
  send({ seq = seq, op = op, draft = draft })
end

local function savedState()
  local raw = host.files[DATA .. "/state.json"]
  if raw == nil then return nil end
  return jsonDecode(raw)
end

local function applyDraft()
  return {
    devices = {
      ["elan-touchpad"] = {
        settings = { sensitivity = 0.5, tap_to_click = true },
      },
    },
  }
end

local function startApply(draft)
  request("apply", draft or applyDraft())
  finishRepl("true")
  finishErrors('[""]')
  finishLint(0)
  finishReload(0)
  local text = host.files[GENERATED]
  assert(text, "generated file written")
  return text:match('NOCTALIA_DEVICE_REVISION = "([^"]+)"')
end

-- ---------------------------------------------------------------- apply ok

boot({ loaded = true, files = { [CONF] = 'require("noctalia-device-settings")\n' } })
t.equal("startup loaded", host.state["hd.setup"].loaded, true)
t.equal("startup idle", status(), "idle")
t.check("startup refresh published devices", type(host.state["hd.devices"]) == "table")

local draft = applyDraft()
request("apply", draft)
t.equal("apply busy", status(), "applying")
finishRepl("true")
finishErrors('[""]')
finishLint(0)
local generated = host.files[GENERATED]
t.check("generated written before reload", generated ~= nil)
t.check("generated has both fields", generated ~= nil and generated:find("sensitivity = 0.5", 1, true) ~= nil
  and generated:find("tap_to_click = true", 1, true) ~= nil)
t.check("generated names the module", generated ~= nil and generated:find('require("noctalia-device-settings")', 1, true) ~= nil)

finishReload(0)
t.equal("verify state", status(), "verifying")
local revision = generated:match('NOCTALIA_DEVICE_REVISION = "([^"]+)"')
t.check("revision is stable", type(revision) == "string" and #revision > 0)

tick(100.25)
finishRepl(revision)
finishErrors('[""]')
t.equal("applied", status(), "applied")
t.equal("saved revision", host.state["hd.saved"].revision, revision)
t.equal("saved value", host.state["hd.saved"].devices["elan-touchpad"].settings.sensitivity, 0.5)
t.equal("saved bool", host.state["hd.saved"].devices["elan-touchpad"].settings.tap_to_click, true)
t.check("state.json written", host.files[DATA .. "/state.json"] ~= nil)
local persisted = savedState()
t.equal("persisted revision", persisted.revision, revision)
t.equal("persisted value", persisted.devices["elan-touchpad"].settings.sensitivity, 0.5)

local prefix = DATA .. "/backups/apply-" .. revision
t.check("backup meta", host.files[prefix .. ".meta.json"] ~= nil)
t.equal("no previous lua", host.files[prefix .. ".lua"], nil)
t.equal("no previous state", host.files[prefix .. ".json"], nil)
t.equal("backup hadFile", host.state["hd.saved"].lastBackup.hadFile, false)
t.check("meta decodes", jsonDecode(host.files[prefix .. ".meta.json"]) ~= nil)
t.equal("temp cleaned", host.files[GENERATED .. ".tmp"], nil)
t.equal("interval back to idle", host.interval, 60000)
t.check("backup path is published in saved", host.state["hd.saved"].lastBackup.prefix == prefix)

-- ---------------------------------------------------------------- bad draft

boot({ loaded = true })
local before = #host.procs
request("apply", { devices = { a = { settings = { sensitivity = 2 } } } })
t.equal("invalid draft failed", status(), "failed")
t.equal("invalid draft code", host.state["hd.txn"].message, "invalid_draft")
t.equal("invalid draft wrote nothing", #host.procs, before)
t.equal("invalid draft generated nothing", host.files[GENERATED], nil)

-- ---------------------------------------------------------------- not loaded

boot({ loaded = false })
request("apply", applyDraft())
t.equal("not loaded asks Hyprland", status(), "applying")
finishRepl("nil")
t.equal("not loaded failed", status(), "failed")
t.equal("not loaded code", host.state["hd.txn"].message, "not_loaded")
t.equal("not loaded generated nothing", host.files[GENERATED], nil)
request("apply", applyDraft())
t.check("not loaded frees busy", take(function(argv) return argv[2] == "repl" end) ~= nil)

-- ---------------------------------------------------------------- write fail

boot({ loaded = true, failWrite = GENERATED .. ".tmp" })
request("apply", applyDraft())
finishRepl("true")
finishErrors('[""]')
t.equal("write failed", status(), "failed")
t.equal("write code", host.state["hd.txn"].message, "write")
t.equal("write no backup", #backupFiles(), 0)

-- ---------------------------------------------------------------- syntax fail

boot({ loaded = true })
request("apply", applyDraft())
finishRepl("true")
finishErrors('[""]')
finishLint(1, "syntax error")
t.equal("syntax failed", status(), "failed")
t.equal("syntax code", host.state["hd.txn"].message, "syntax")
t.equal("syntax cleaned temp", host.files[GENERATED .. ".tmp"], nil)
t.equal("syntax wrote nothing", host.files[GENERATED], nil)

-- ---------------------------------------------------------------- timeout

local OLD = 'NOCTALIA_DEVICE_REVISION = "old"\nhl.device({ name = "old" })\n'
local OLD_STATE = '{"version":1,"revision":"old","devices":{"pad":{"settings":{"sensitivity":0.1}}}}'
boot({
  loaded = true,
  files = { [GENERATED] = OLD, [DATA .. "/state.json"] = OLD_STATE },
})
local failedRevision = startApply()
t.equal("timeout state verifying", status(), "verifying")
tick(106)
finishReload(0)
finishRepl("old")
t.equal("timeout failed", status(), "failed")
t.equal("timeout code", host.state["hd.txn"].message, "timeout")
t.equal("timeout rolled back", host.state["hd.txn"].rolled_back, true)
t.equal("timeout restored file", host.files[GENERATED], OLD)
t.equal("timeout kept state", host.files[DATA .. "/state.json"], OLD_STATE)
t.equal("timeout dropped backup", host.files[DATA .. "/backups/apply-" .. failedRevision .. ".meta.json"], nil)

-- ---------------------------------------------------------------- config error

boot({
  loaded = true,
  files = { [GENERATED] = OLD, [DATA .. "/state.json"] = OLD_STATE },
})
local rev = startApply()
tick(100.25)
finishRepl(rev)
finishErrors('["syntax error at line 9"]')
t.equal("config error reverting", status(), "reverting")
finishReload(0)
finishRepl("old")
t.equal("config error failed", status(), "failed")
t.equal("config error code", host.state["hd.txn"].message, "config_error")
t.check("config error detail", tostring(host.state["hd.txn"].detail):find("line 9", 1, true) ~= nil)
t.equal("config error restored", host.files[GENERATED], OLD)
t.equal("config error rolled back", host.state["hd.txn"].rolled_back, true)

-- ---------------------------------------------------------------- revert

local PREVIOUS = '{"version":1,"revision":"prev","devices":{"pad":{"settings":{"sensitivity":0.1}}}}'
local CURRENT = '{"version":1,"revision":"new","devices":{"pad":{"settings":{"sensitivity":0.5}}},'
  .. '"lastBackup":{"id":"prev","prefix":"/data/backups/apply-prev","hadFile":true,"at":"then"}}'
boot({
  loaded = true,
  files = {
    [GENERATED] = 'NOCTALIA_DEVICE_REVISION = "new"\n',
    [DATA .. "/state.json"] = CURRENT,
    [DATA .. "/backups/apply-prev.lua"] = 'NOCTALIA_DEVICE_REVISION = "prev"\n',
    [DATA .. "/backups/apply-prev.json"] = PREVIOUS,
    [DATA .. "/backups/apply-prev.meta.json"] = '{"id":"prev","hadFile":true}',
  },
})
t.check("revert available", host.state["hd.saved"].lastBackup ~= nil)
request("revert")
t.equal("revert state", status(), "reverting")
finishErrors('[""]')
finishReload(0)
tick(100.25)
finishRepl("prev")
finishErrors('[""]')
t.equal("reverted", status(), "reverted")
t.equal("revert restored file", host.files[GENERATED], 'NOCTALIA_DEVICE_REVISION = "prev"\n')
t.equal("revert saved revision", host.state["hd.saved"].revision, "prev")
t.equal("revert saved value", host.state["hd.saved"].devices.pad.settings.sensitivity, 0.1)
t.equal("revert dropped backup ref", host.state["hd.saved"].lastBackup, nil)
t.equal("revert removed backup lua", host.files[DATA .. "/backups/apply-prev.lua"], nil)
t.equal("revert removed backup json", host.files[DATA .. "/backups/apply-prev.json"], nil)
t.equal("revert removed meta", host.files[DATA .. "/backups/apply-prev.meta.json"], nil)

-- ---------------------------------------------------------------- revert first apply

boot({
  loaded = true,
  files = {
    [GENERATED] = 'NOCTALIA_DEVICE_REVISION = "new"\n',
    [DATA .. "/state.json"] = '{"version":1,"revision":"new","devices":{"pad":{"settings":{"sensitivity":0.5}}},'
      .. '"lastBackup":{"id":"new","prefix":"/data/backups/apply-new","hadFile":false,"at":"now"}}',
    [DATA .. "/backups/apply-new.meta.json"] = '{"id":"new","hadFile":false}',
  },
})
request("revert")
finishErrors('[""]')
finishReload(0)
tick(100.25)
finishRepl("new") -- the global survives the reload; it must not block the revert
finishErrors('[""]')
t.equal("first revert done", status(), "reverted")
t.equal("first revert writes empty file", host.files[GENERATED], "")
t.equal("first revert cleared devices", next(host.state["hd.saved"].devices), nil)
t.equal("first revert dropped meta", host.files[DATA .. "/backups/apply-new.meta.json"], nil)

-- ---------------------------------------------------------------- corrupt backup

boot({
  loaded = true,
  files = {
    [GENERATED] = 'NOCTALIA_DEVICE_REVISION = "new"\n',
    [DATA .. "/state.json"] = CURRENT,
    [DATA .. "/backups/apply-prev.json"] = "not json",
  },
})
request("revert")
t.equal("corrupt backup failed", status(), "failed")
t.equal("corrupt backup code", host.state["hd.txn"].message, "backup_missing")
t.equal("corrupt backup kept file", host.files[GENERATED], 'NOCTALIA_DEVICE_REVISION = "new"\n')
t.equal("corrupt backup no process", #host.procs, 0)

-- ---------------------------------------------------------------- backup write fail

boot({
  loaded = true,
  failWrite = ".meta.json",
  files = { [GENERATED] = OLD, [DATA .. "/state.json"] = OLD_STATE },
})
request("apply", applyDraft())
finishRepl("true")
finishErrors('[""]')
finishLint(0)
t.equal("backup write failed", status(), "failed")
t.equal("backup write code", host.state["hd.txn"].message, "write")
t.equal("backup write cleaned up", #backupFiles(), 0)
t.equal("backup write kept file", host.files[GENERATED], OLD)
t.equal("backup write no temp", host.files[GENERATED .. ".tmp"], nil)

-- ---------------------------------------------------------------- foreign backup path

boot({
  loaded = true,
  files = {
    [GENERATED] = 'NOCTALIA_DEVICE_REVISION = "new"\n',
    [DATA .. "/state.json"] = '{"version":1,"revision":"new","devices":{},'
      .. '"lastBackup":{"id":"x","prefix":"/home/user/.config/hypr/evil","hadFile":false,"at":"now"}}',
    ["/home/user/.config/hypr/evil.meta.json"] = '{}',
  },
})
request("revert")
t.equal("foreign backup failed", status(), "failed")
t.equal("foreign backup code", host.state["hd.txn"].message, "backup_missing")
t.equal("foreign backup kept file", host.files[GENERATED], 'NOCTALIA_DEVICE_REVISION = "new"\n')
t.equal("foreign backup no process", #host.procs, 0)

-- ---------------------------------------------------------------- no backup

boot({ loaded = true })
request("revert")
t.equal("no backup failed", status(), "failed")
t.equal("no backup code", host.state["hd.txn"].message, "no_backup")
t.equal("no backup no process", #host.procs, 0)

-- ---------------------------------------------------------------- setup ok

boot({
  loaded = false,
  files = {
    [CONF] = 'hl.device({ name = "x" })\n',
    [DATA .. "/backups/hyprland.lua.before-setup-20260101-000000"] = "-- old\n",
  },
})
request("setup")
t.equal("setup working", host.state["hd.setup"].state, "working")
local flock = take(function(argv) return argv[1] == "flock" end)
t.check("setup uses flock", flock ~= nil)
if flock ~= nil then
  t.equal("setup lock waits", flock.argv[2], "-w")
  t.equal("setup lock seconds", flock.argv[3], "10")
  t.equal("setup lock file", flock.argv[4], DATA .. "/lock")
  t.equal("setup runs lua", flock.argv[5], "lua")
  t.equal("setup runs the patcher", flock.argv[6], "/plugin/lib/setup.lua")
  t.equal("setup config", flock.argv[7], CONF)
  t.equal("setup generated", flock.argv[8], GENERATED)
  t.equal("setup module", flock.argv[9], "noctalia-device-settings")
  t.equal("setup backups", flock.argv[10], DATA .. "/backups")
  flock.cb(ok("added"))
end
finishReload(0)
t.check("setup polls", type(host.interval) == "number" and host.interval < 1000)
tick(101)
finishRepl("true")
t.equal("setup loaded", host.state["hd.setup"].loaded, true)
t.equal("setup idle", host.state["hd.setup"].state, "idle")
t.equal("setup output", host.state["hd.setup"].auto, "added")
t.equal("setup backup published", host.state["hd.setup"].backup, DATA .. "/backups/hyprland.lua.before-setup-20260101-000000")
t.equal("setup interval idle", host.interval, 60000)

-- ---------------------------------------------------------------- setup error

boot({ loaded = false, files = { [CONF] = '-- x\n' } })
request("setup")
finishSetupErr(3, "hyprland.conf found: this plugin needs Hyprland's Lua config")
t.equal("setup error state", host.state["hd.setup"].state, "error")
t.equal("setup error message", host.state["hd.setup"].message, "no_lua")
t.equal("setup error code", host.state["hd.setup"].code, 3)
t.equal("setup error frees busy", host.state["hd.txn"].status, "idle")

boot({ loaded = false, files = { [CONF] = '-- x\n' } })
request("setup")
finishSetup("added")
finishReload(0)
tick(107)
t.equal("setup timeout state", host.state["hd.setup"].state, "error")
t.equal("setup timeout message", host.state["hd.setup"].message, "not_loaded")

-- ---------------------------------------------------------------- custom path

boot({
  loaded = true,
  noProbe = true,
  config = { settings_path = "~/.config/elsewhere/settings.lua" },
})
request("apply", applyDraft())
t.equal("custom path apply failed", status(), "failed")
t.equal("custom path apply code", host.state["hd.txn"].message, "custom_path")
t.equal("custom path wrote nothing", host.files[GENERATED], nil)
request("setup")
t.equal("custom path setup state", host.state["hd.setup"].state, "error")
t.equal("custom path setup message", host.state["hd.setup"].message, "custom_path")

-- ---------------------------------------------------------------- refresh

boot({
  loaded = true,
  devicesJson = '{"mice":[{"name":"elan-touchpad","address":"aa"},{"name":"spark-mouse","address":"bb"}]}',
  optionsOut = '{"option":"input:sensitivity","float":0.5,"set":true}\n\n'
    .. '{"option":"input:touchpad:tap-to-click","bool":true,"set":true}\n',
  files = {
    ["/home/test/.config/hypr/inputs.lua"] = '-- hl.device({ old })\nhl.device({ name = "x" })\nhl.device({ name = "y" })\n',
  },
})
request("refresh")
finishDevices('{"mice":[{"name":"elan-touchpad","address":"aa"},{"name":"spark-mouse","address":"bb"}]}')
local batch = take(function(argv) return argv[2] == "--batch" end)
t.check("refresh batches globals", batch ~= nil)
if batch ~= nil then
  local count = 0
  for _ in batch.argv[3]:gmatch("j/getoption") do count = count + 1 end
  t.equal("refresh asks every fallback", count, 22)
  batch.cb(ok('{"option":"input:sensitivity","float":0.5,"set":true}\n\n'
    .. '{"option":"input:touchpad:tap-to-click","bool":true,"set":true}\n'))
end
t.equal("refresh devices", #host.state["hd.devices"].items, 2)
t.equal("refresh device name", host.state["hd.devices"].items[1].name, "elan-touchpad")
t.equal("refresh handwritten count", #host.state["hd.devices"].handwritten, 1)
t.equal("refresh handwritten blocks", host.state["hd.devices"].handwritten[1].count, 2)
t.equal("refresh globals float", host.state["hd.globals"].values["input:sensitivity"], 0.5)
t.equal("refresh globals bool", host.state["hd.globals"].values["input:touchpad:tap-to-click"], true)

-- ---------------------------------------------------------------- migration

boot({
  loaded = true,
  files = {
    [DATA .. "/state.json"] = '{"version":1,"revision":"r","devices":{"x":{"settings":{"sensitivity":0.2,"nope":1}}}}',
  },
})
t.equal("migration keeps valid", host.state["hd.saved"].devices.x.settings.sensitivity, 0.2)
t.equal("migration drops unknown", host.state["hd.saved"].devices.x.settings.nope, nil)
local warned = false
for _, line in ipairs(host.logs) do
  if line:find("dropped unknown setting nope", 1, true) then warned = true end
end
t.check("migration logs a warning", warned)

t.done("service_test")

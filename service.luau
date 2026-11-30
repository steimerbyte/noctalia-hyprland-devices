--!nonstrict
-- The only writer: reads live devices and global fallbacks, validates the
-- panel's draft, writes the generated Lua file with a backup, reloads
-- Hyprland and verifies the revision before it saves state.json.
--
-- Shared state (noctalia.state), all under hd.*:
--   hd.saved    state.json: { version, revision, devices, lastBackup }
--   hd.devices  { items = { {name,address,online} }, handwritten = {...}, error? }
--   hd.globals  { values = { [option name] = value }, error? }
--   hd.setup    { loaded, file, module, conf, state, message, detail, code, backup, auto }
--   hd.txn      { status, id, message, detail, rolled_back? }
--               status: idle | applying | verifying | applied | failed | reverting | reverted
--   hd.request  { seq, op = "refresh"|"apply"|"setup"|"revert", draft? }   (panel)

local catalog = require("./lib/catalog.luau")
local render = require("./lib/render.luau")
local deviceslib = require("./lib/devices.luau")
local hyprctl = require("./lib/hyprctl.luau")
local statelib = require("./lib/state.luau")

local VERIFY_SECONDS = 5
local SETUP_SECONDS = 6
local TICK_MS = 250
local IDLE_MS = 60000

local data = assert(noctalia.pluginDataDir())
local pluginDir = noctalia.pluginDir() or "."
local hyprDir = noctalia.expandPath("~/.config/hypr")

-- Shared mutable state. Declared before the functions that read it.
local txn = { status = "idle" }
local busy = false
local verifying = nil -- apply verification
local reverting = nil -- revert verification
local verifyBusy, revertBusy = false, false
local counter = 0
local txnCount = 0

local function uptime()
  local raw = noctalia.readFile("/proc/uptime") or ""
  return tonumber(raw:match("^([%d%.]+)")) or 0
end

local function settingPath(key, default)
  local value = noctalia.getConfig(key)
  if type(value) ~= "string" or value == "" then value = default end
  return noctalia.expandPath(value)
end

local function configFile()
  return settingPath("settings_path", "~/.config/hypr/noctalia-device-settings.lua")
end

local function hyprlandConf()
  return settingPath("config_path", "~/.config/hypr/hyprland.lua")
end

-- The module name hyprland.lua can require by name. Only a file directly in
-- ~/.config/hypr has one; anything else needs the manual path.
local function setupInfo()
  local file = configFile()
  local module = file:match("^" .. hyprDir:gsub("%p", "%%%0") .. "/([%w_%-]+)%.lua$")
  return file, module, hyprlandConf()
end

local function decodeJson(raw)
  if type(raw) ~= "string" then return nil end
  local ok, value = pcall(noctalia.json.decode, raw)
  if ok and type(value) == "table" then return value end
  return nil
end

local function encodeJson(value)
  local ok, text = pcall(noctalia.json.encode, value)
  if ok and type(text) == "string" then return text end
  return nil
end

local function writeAtomic(path, text)
  local dir = path:match("^(.*)/[^/]*$")
  if dir ~= nil and dir ~= "" then noctalia.mkdirAll(dir) end
  local tmp = path .. ".tmp"
  local ok, err = noctalia.writeFile(tmp, text)
  if ok then ok, err = noctalia.renameFile(tmp, path) end
  if not ok then noctalia.removeFile(tmp) end
  return ok, err
end

local function publish(key, value)
  noctalia.state.set("hd." .. key, value)
end

-- Like runAsync, but a process that cannot start still answers.
local function run(argv, cb)
  local ok, accepted = pcall(noctalia.runAsync, argv, cb)
  if not ok or not accepted then
    cb({ exitCode = -1, stdout = "", stderr = "could not start " .. tostring(argv[1]), timedOut = false })
  end
end

local function outputOf(result)
  local text = result.stderr ~= "" and result.stderr or result.stdout
  text = hyprctl.trim(text)
  if text == "" then text = "exit code " .. tostring(result.exitCode) end
  if #text > 400 then text = text:sub(1, 400) .. "…" end
  return text
end

-- ---------------------------------------------------------------- state

local function loadState()
  local state, warnings = statelib.migrate(decodeJson(noctalia.readFile(data .. "/state.json")))
  for _, warning in ipairs(warnings) do noctalia.log("hyprland-devices: " .. warning) end
  return state
end

local saved = loadState()

local function saveState(state)
  local text = encodeJson(state)
  if text == nil then return false, "cannot encode state" end
  return writeAtomic(data .. "/state.json", text)
end

-- Backup files live beside state.json, so a revert is file-only and does not
-- need the setup lock. One prefix per apply:
--   <prefix>.lua      previous generated file (only when it existed)
--   <prefix>.json     previous state.json (only when it existed)
--   <prefix>.meta.json { id, at, hadFile, revision }
local function backupPrefix(id)
  return data .. "/backups/apply-" .. id
end

local function makeBackup(id)
  local prefix = backupPrefix(id)
  noctalia.mkdirAll(data .. "/backups")
  local function abort(err)
    noctalia.removeFile(prefix .. ".lua")
    noctalia.removeFile(prefix .. ".json")
    noctalia.removeFile(prefix .. ".meta.json")
    return nil, "cannot write backup: " .. tostring(err)
  end
  local previous = noctalia.readFile(configFile())
  local hadFile = previous ~= nil
  if hadFile then
    local ok, err = noctalia.writeFile(prefix .. ".lua", previous)
    if not ok then return abort(err) end
  end
  local previousState = noctalia.readFile(data .. "/state.json")
  if previousState ~= nil then
    local ok, err = noctalia.writeFile(prefix .. ".json", previousState)
    if not ok then return abort(err) end
  end
  local at = os.date("%Y-%m-%d %H:%M:%S")
  local meta = { id = id, at = at, hadFile = hadFile, revision = saved.revision or "" }
  local ok, err = noctalia.writeFile(prefix .. ".meta.json", encodeJson(meta) or "{}")
  if not ok then return abort(err) end
  return { id = id, prefix = prefix, hadFile = hadFile, at = at }
end

local function dropBackup(backup)
  if type(backup) ~= "table" or type(backup.prefix) ~= "string" then return end
  noctalia.removeFile(backup.prefix .. ".lua")
  noctalia.removeFile(backup.prefix .. ".json")
  noctalia.removeFile(backup.prefix .. ".meta.json")
end

local function latestSetupBackup()
  local names = noctalia.listDir(data .. "/backups")
  local best = nil
  if type(names) == "table" then
    for _, name in ipairs(names) do
      if name:match("^hyprland%.lua%.before%-setup%-[%d%-]+$") and (best == nil or name > best) then
        best = name
      end
    end
  end
  if best ~= nil then return data .. "/backups/" .. best end
  return nil
end

-- ---------------------------------------------------------------- setup

local setup = { loaded = false, state = "checking" }

local function publishSetup()
  local file, module, conf = setupInfo()
  setup.file, setup.module, setup.conf = file, module, conf
  setup.backup = latestSetupBackup()
  publish("setup", setup)
end

local function checkSetup(done)
  local _, module = setupInfo()
  if module == nil then
    setup.loaded = false
    if setup.state == "checking" then
      setup.state = "error"
      setup.message = "custom_path"
    end
    publishSetup()
    if done then done(false) end
    return
  end
  run(hyprctl.replArgv('return tostring(package.loaded["' .. module .. '"])'), function(result)
    setup.loaded = result.exitCode == 0 and not result.timedOut
      and hyprctl.trim(result.stdout) == "true"
    if setup.state == "checking" then setup.state = "idle" end
    publishSetup()
    if done then done(setup.loaded) end
  end)
end

local setupUntil, setupBusy = nil, false

local function pollSetup()
  if setupBusy then return end
  if uptime() >= setupUntil then
    setupUntil = nil
    busy = false
    noctalia.setUpdateInterval(IDLE_MS)
    setup.state, setup.message = "error", "not_loaded"
    publishSetup()
    return
  end
  setupBusy = true
  checkSetup(function(loaded)
    setupBusy = false
    if loaded then
      setupUntil = nil
      busy = false
      setup.state, setup.message, setup.detail, setup.code = "idle", nil, nil, nil
      noctalia.setUpdateInterval(IDLE_MS)
      publishSetup()
    end
  end)
end

local function runSetup()
  if busy then return end
  local file, module, conf = setupInfo()
  if module == nil then
    setup.state, setup.message = "error", "custom_path"
    publishSetup()
    return
  end
  busy = true
  setup.state, setup.message, setup.detail, setup.code, setup.auto = "working", nil, nil, nil, nil
  publishSetup()
  local argv = {
    "flock", "-w", "10", data .. "/lock", "lua", pluginDir .. "/lib/setup.lua",
    conf, file, module, data .. "/backups",
  }
  run(argv, function(result)
    if result.exitCode ~= 0 or result.timedOut then
      busy = false
      noctalia.setUpdateInterval(IDLE_MS)
      setup.state = "error"
      setup.code = result.exitCode
      if result.exitCode == 3 then
        setup.message = "no_lua"
      elseif result.exitCode == 4 then
        setup.message = "syntax"
      else
        setup.message = "setup_failed"
      end
      setup.detail = outputOf(result)
      publishSetup()
      return
    end
    setup.auto = hyprctl.trim(result.stdout)
    run(hyprctl.reloadArgv(), function(reloadResult)
      if reloadResult.exitCode ~= 0 or reloadResult.timedOut then
        busy = false
        noctalia.setUpdateInterval(IDLE_MS)
        setup.state, setup.message, setup.detail = "error", "reload_failed", outputOf(reloadResult)
        publishSetup()
        return
      end
      setupUntil = uptime() + SETUP_SECONDS
      noctalia.setUpdateInterval(TICK_MS)
      publishSetup()
    end)
  end)
end

-- ---------------------------------------------------------------- reading

local function parseErrors(result)
  if result.exitCode ~= 0 or result.timedOut then return nil, outputOf(result) end
  return hyprctl.parseErrors(result.stdout, noctalia.json.decode)
end

local function readErrors(cb)
  run(hyprctl.errorsArgv(), function(result)
    local errors, err = parseErrors(result)
    cb(errors, err)
  end)
end

local function newErrors(before, after)
  local known = {}
  for _, entry in ipairs(before or {}) do known[entry] = true end
  local fresh = {}
  for _, entry in ipairs(after or {}) do
    if not known[entry] then table.insert(fresh, entry) end
  end
  return fresh
end

-- A possible hl.device block outside the generated file. Read-only, depth 2,
-- line comments stripped so a comment does not count as a block.
local function scanHandwritten()
  local found = {}
  local generated = configFile()
  local function walk(dir, depth)
    if depth > 2 then return end
    local names = noctalia.listDir(dir)
    if type(names) ~= "table" then return end
    for _, name in ipairs(names) do
      local path = dir .. "/" .. name
      local info = noctalia.fileInfo(path)
      if type(info) == "table" and info.isDir then
        walk(path, depth + 1)
      elseif name:match("%.lua$") and path ~= generated then
        local text = noctalia.readFile(path)
        if type(text) == "string" then
          local code = text:gsub("%-%-[^\n]*", "")
          local count = 0
          for _ in code:gmatch("hl%s*%.%s*device%s*%(") do count = count + 1 end
          if count > 0 then table.insert(found, { path = path, count = count }) end
        end
      end
    end
  end
  walk(hyprDir, 0)
  table.sort(found, function(a, b) return a.path < b.path end)
  return found
end

local refreshGen = 0

local function refresh(done)
  refreshGen = refreshGen + 1
  local gen = refreshGen
  run(hyprctl.devicesArgv(), function(devResult)
    local list, devErr = nil, nil
    if devResult.exitCode ~= 0 or devResult.timedOut or devResult.stdoutTruncated then
      devErr = outputOf(devResult)
    else
      list, devErr = hyprctl.parseDevices(devResult.stdout, noctalia.json.decode)
    end
    if gen == refreshGen then
      publish("devices", {
        items = list or {},
        handwritten = scanHandwritten(),
        error = devErr,
      })
    end
    run(hyprctl.optionsArgv(catalog.fallbackNames()), function(optResult)
      local values, optErr = nil, nil
      if optResult.exitCode ~= 0 or optResult.timedOut or optResult.stdoutTruncated then
        optErr = outputOf(optResult)
      else
        values = hyprctl.parseOptions(optResult.stdout, noctalia.json.decode)
      end
      if gen == refreshGen then
        publish("globals", { values = values or {}, error = optErr })
      end
      if done then done(list, values, devErr or optErr) end
    end)
  end)
end

-- ---------------------------------------------------------------- writing

local function publishTxn()
  publish("txn", txn)
end

local function setTxn(status, fields)
  txn = { status = status }
  for key, value in pairs(fields or {}) do txn[key] = value end
  txnCount = txnCount + 1
  txn.at = txnCount
  if txn.message then
    noctalia.log("hyprland-devices: " .. status .. ": " .. tostring(txn.message)
      .. (txn.detail and (" (" .. tostring(txn.detail) .. ")") or ""))
  end
  publishTxn()
end

local function newRevision()
  counter = counter + 1
  local wall = 0
  if type(noctalia.nowMs) == "function" then
    local ok, value = pcall(noctalia.nowMs)
    if ok and type(value) == "number" then wall = math.floor(value) end
  end
  return string.format("%d-%d-%d", wall, math.floor(uptime() * 1000), counter)
end

local function fail(code, detail)
  busy = false
  verifying = nil
  reverting = nil
  noctalia.setUpdateInterval(IDLE_MS)
  setTxn("failed", { message = code, detail = detail })
end

local function rollback(backup, code, detail)
  verifying = nil
  setTxn("reverting", { id = txn.id })
  local target = configFile()
  local restored = false
  if type(backup) == "table" then
    if backup.hadFile then
      local previous = noctalia.readFile(backup.prefix .. ".lua")
      if previous ~= nil then
        local ok = writeAtomic(target, previous)
        restored = ok
      end
    else
      -- The setup's require line stays; an empty file keeps it valid.
      restored = writeAtomic(target, "")
    end
  end
  run(hyprctl.reloadArgv(), function()
    run(hyprctl.replArgv("return NOCTALIA_DEVICE_REVISION"), function()
      if restored then dropBackup(backup) end
      busy = false
      noctalia.setUpdateInterval(IDLE_MS)
      setTxn("failed", { message = code, detail = detail, rolled_back = restored })
      refresh()
    end)
  end)
end

local function pollVerify()
  if verifying == nil or verifyBusy then return end
  local current = verifying
  if uptime() >= current.deadline then
    return rollback(current.backup, "timeout")
  end
  verifyBusy = true
  run(hyprctl.replArgv("return NOCTALIA_DEVICE_REVISION"), function(result)
    verifyBusy = false
    if verifying ~= current then return end
    if result.exitCode ~= 0 or result.timedOut
      or hyprctl.trim(result.stdout) ~= current.target then
      return -- retry on the next tick
    end
    run(hyprctl.errorsArgv(), function(errResult)
      if verifying ~= current then return end
      local errors = nil
      if errResult.exitCode == 0 and not errResult.timedOut then
        errors = hyprctl.parseErrors(errResult.stdout, noctalia.json.decode)
      end
      if errors == nil then return end -- retry until the deadline
      local fresh = newErrors(current.before, errors)
      if #fresh > 0 then return rollback(current.backup, "config_error", fresh[1]) end
      verifying = nil
      local nextState = {
        version = statelib.VERSION,
        revision = current.target,
        devices = current.devices,
        lastBackup = current.backup,
      }
      local ok, err = saveState(nextState)
      if not ok then return rollback(current.backup, "state_write", tostring(err)) end
      saved = nextState
      busy = false
      noctalia.setUpdateInterval(IDLE_MS)
      publish("saved", saved)
      setTxn("applied", { id = current.target })
    end)
  end)
end

local function apply(request)
  if busy then return end
  local validDevices, draftErr = catalog.validateDraft(request.draft)
  if validDevices == nil then return fail("invalid_draft", draftErr) end
  local _, module = setupInfo()
  if module == nil then return fail("custom_path") end

  busy = true
  local revision = newRevision()
  setTxn("applying", { id = revision })
  checkSetup(function(loaded)
    if not loaded then return fail("not_loaded") end
    readErrors(function(beforeErrors, readErr)
      if beforeErrors == nil then return fail("config_unreadable", readErr) end
      local text, renderErr = render.render(
        { devices = validDevices, revision = revision }, catalog, revision, module)
      if text == nil then return fail("invalid_draft", renderErr) end
      local target = configFile()
      local tmp = target .. ".tmp"
      local wrote, writeErr = noctalia.writeFile(tmp, text)
      if not wrote then return fail("write", tostring(writeErr)) end
      run({ "luac", "-p", tmp }, function(lint)
        if lint.exitCode ~= 0 or lint.timedOut then
          noctalia.removeFile(tmp)
          return fail("syntax", outputOf(lint))
        end
        local backup, backupErr = makeBackup(revision)
        if backup == nil then
          noctalia.removeFile(tmp)
          return fail("write", backupErr)
        end
        local renamed, renameErr = noctalia.renameFile(tmp, target)
        if not renamed then
          noctalia.removeFile(tmp)
          dropBackup(backup)
          return fail("write", tostring(renameErr))
        end
        run(hyprctl.reloadArgv(), function(reloadResult)
          if reloadResult.exitCode ~= 0 or reloadResult.timedOut then
            return rollback(backup, "reload_failed", outputOf(reloadResult))
          end
          verifying = {
            deadline = uptime() + VERIFY_SECONDS,
            target = revision,
            devices = validDevices,
            backup = backup,
            before = beforeErrors,
          }
          verifyBusy = false
          setTxn("verifying", { id = revision })
          noctalia.setUpdateInterval(TICK_MS)
        end)
      end)
    end)
  end)
end

-- A failed revert puts the current file back and keeps the backup for a retry.
local function revertFailed(revert, code, detail)
  reverting = nil
  local target = configFile()
  local restored
  if revert.currentText ~= nil then
    restored = writeAtomic(target, revert.currentText)
  else
    restored = not noctalia.fileExists(target) or noctalia.removeFile(target) ~= false
  end
  run(hyprctl.reloadArgv(), function()
    busy = false
    noctalia.setUpdateInterval(IDLE_MS)
    setTxn("failed", { message = code, detail = detail, rolled_back = restored })
  end)
end

local function pollRevert()
  if reverting == nil or revertBusy then return end
  local current = reverting
  if uptime() >= current.deadline then return revertFailed(current, "timeout") end
  revertBusy = true
  run(hyprctl.replArgv("return NOCTALIA_DEVICE_REVISION"), function(result)
    revertBusy = false
    if reverting ~= current then return end
    if result.exitCode ~= 0 or result.timedOut then return end
    local revision = hyprctl.trim(result.stdout)
    if current.target ~= "" and revision ~= current.target then return end
    run(hyprctl.errorsArgv(), function(errResult)
      if reverting ~= current then return end
      local errors = nil
      if errResult.exitCode == 0 and not errResult.timedOut then
        errors = hyprctl.parseErrors(errResult.stdout, noctalia.json.decode)
      end
      if errors == nil then return end
      local fresh = newErrors(current.before, errors)
      if #fresh > 0 then return revertFailed(current, "config_error", fresh[1]) end
      local nextState = {
        version = statelib.VERSION,
        revision = current.previous.revision,
        devices = current.previous.devices,
        lastBackup = nil,
      }
      local ok, err = saveState(nextState)
      if not ok then return revertFailed(current, "state_write", tostring(err)) end
      saved = nextState
      reverting = nil
      dropBackup(current.backup)
      busy = false
      noctalia.setUpdateInterval(IDLE_MS)
      publish("saved", saved)
      setTxn("reverted", { id = current.id })
    end)
  end)
end

local function revert()
  if busy then return end
  local backup = saved.lastBackup
  if type(backup) ~= "table" or type(backup.prefix) ~= "string" then
    return fail("no_backup")
  end
  local backupRoot = data .. "/backups/apply-"
  if backup.prefix:sub(1, #backupRoot) ~= backupRoot then return fail("backup_missing") end
  local previousRaw = noctalia.readFile(backup.prefix .. ".json")
  local previousDecoded = previousRaw ~= nil and decodeJson(previousRaw) or nil
  if previousRaw ~= nil and previousDecoded == nil then return fail("backup_missing") end
  local previous = statelib.migrate(previousDecoded)
  local previousText = nil
  if backup.hadFile then
    previousText = noctalia.readFile(backup.prefix .. ".lua")
    if previousText == nil then return fail("backup_missing") end
  end

  busy = true
  local id = newRevision()
  setTxn("reverting", { id = id })
  local target = configFile()
  local currentText = noctalia.readFile(target)

  readErrors(function(beforeErrors, readErr)
    if beforeErrors == nil then
      busy = false
      noctalia.setUpdateInterval(IDLE_MS)
      return setTxn("failed", { message = "config_unreadable", detail = readErr })
    end
    local ok, err = true, nil
    if backup.hadFile then
      ok, err = writeAtomic(target, previousText)
    else
      -- The setup's require line stays; an empty file keeps it valid.
      ok, err = writeAtomic(target, "")
    end
    if not ok then
      busy = false
      noctalia.setUpdateInterval(IDLE_MS)
      return setTxn("failed", { message = "revert_write", detail = tostring(err) })
    end
    run(hyprctl.reloadArgv(), function(reloadResult)
      if reloadResult.exitCode ~= 0 or reloadResult.timedOut then
        return revertFailed({
          currentText = currentText,
          backup = backup,
          id = id,
        }, "reload_failed", outputOf(reloadResult))
      end
      reverting = {
        deadline = uptime() + VERIFY_SECONDS,
        -- Without a previous file there is no revision to match; the global
        -- survives a reload, so only config errors prove the revert.
        target = backup.hadFile and (previous.revision or "") or "",
        previous = previous,
        backup = backup,
        before = beforeErrors,
        currentText = currentText,
        id = id,
      }
      revertBusy = false
      noctalia.setUpdateInterval(TICK_MS)
    end)
  end)
end

-- ---------------------------------------------------------------- loop

function update()
  if verifying ~= nil then
    pollVerify()
    return
  end
  if reverting ~= nil then
    pollRevert()
    return
  end
  if setupUntil ~= nil then
    pollSetup()
    return
  end
  noctalia.setUpdateInterval(IDLE_MS)
end

-- ---------------------------------------------------------------- requests

local request = noctalia.state.get("hd.request")
local lastSeq = type(request) == "table" and tonumber(request.seq) or 0

local function handle(req)
  if type(req) ~= "table" or type(req.seq) ~= "number" or req.seq <= lastSeq then return end
  lastSeq = req.seq
  if req.op == "refresh" then
    refresh()
    checkSetup()
  elseif req.op == "setup" then
    runSetup()
  elseif req.op == "apply" and type(req.draft) == "table" then
    apply(req)
  elseif req.op == "revert" then
    revert()
  end
end

noctalia.state.watch("hd.request", handle)

publish("saved", saved)
publishTxn()
setup.state = "checking"
publishSetup()
checkSetup()
refresh()
noctalia.setUpdateInterval(IDLE_MS)

-- Same operations over IPC: noctalia msg plugin simon/hyprland-devices:service all apply '<json>'
-- Direct dispatch: an IPC call must not consume a sequence number the panel
-- will reuse from hd.request.
function onIpc(event, payload)
  if event == "refresh" then
    refresh()
    checkSetup()
  elseif event == "setup" then
    runSetup()
  elseif event == "revert" then
    revert()
  elseif event == "apply" then
    local draft = decodeJson(payload or "")
    if draft ~= nil then apply({ draft = draft }) end
  end
end

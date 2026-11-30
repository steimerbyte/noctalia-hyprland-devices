-- One-time setup, only when the user presses "Set up" in the panel: create
-- the generated file if needed and add require("<module>") to the end of
-- hyprland.lua, with a timestamped backup. Plain Lua, run under the plugin
-- lock:
--
--   flock -w 10 <data>/lock lua lib/setup.lua <hyprland.lua> <settings file> <module> <backup dir>
--
-- Prints "present" (require already there) or "added". Exit codes: 1 usage,
-- 3 no Lua config (hyprland.conf only), 4 syntax error after the change,
-- 6 I/O. Nothing is replaced unless the whole new file passes `luac -p`.
--
-- Adapted from setup.lua in the MIT-licensed "hyprland-settings" plugin by
-- michael-retunzew (community plugin, proven on Hyprland 0.57.2).

local conf, settings, module, backups = arg[1], arg[2], arg[3], arg[4]

local function fail(code, message)
  io.stderr:write(message, "\n")
  os.exit(code)
end

if not (conf and settings and module and backups and module:match("^[%w_%-]+$")) then
  fail(1, "usage: setup.lua <hyprland.lua> <settings file> <module> <backup dir>")
end

local function shellQuote(s)
  return "'" .. s:gsub("'", "'\\''") .. "'"
end

local function resolve(path)
  local p = io.popen("readlink -f -- " .. shellQuote(path))
  local real = p and p:read("l")
  if p then p:close() end
  if real == nil or real == "" then fail(6, "cannot resolve " .. path) end
  return real
end

-- nil only when the file does not exist.
local function read(path)
  local f, err, errno = io.open(path, "rb")
  if f == nil then
    if errno == 2 then return nil end
    fail(6, "cannot open " .. path .. ": " .. tostring(err))
  end
  local text, rerr = f:read("a")
  f:close()
  if text == nil then fail(6, "cannot read " .. path .. ": " .. tostring(rerr)) end
  return text
end

local function write(path, text)
  local f, err = io.open(path, "wb")
  if f == nil then fail(6, "cannot write " .. path .. ": " .. tostring(err)) end
  local ok, werr = f:write(text)
  local cok = f:close()
  if not ok or not cok then fail(6, "cannot write " .. path .. ": " .. tostring(werr)) end
end

local function exists(path)
  local f = io.open(path, "rb")
  if f == nil then return false end
  f:close()
  return true
end

if not exists(conf) then
  local dir = conf:match("^(.*)/[^/]*$") or "."
  if exists(dir .. "/hyprland.conf") then
    fail(3, "hyprland.conf found: this plugin needs Hyprland's Lua config (hyprland.lua)")
  end
  fail(3, "no hyprland.lua at " .. conf)
end

local realConf = resolve(conf)
local text = read(realConf)
if text == nil then fail(3, "no hyprland.lua at " .. conf) end

-- The generated file must exist before the require, or Hyprland fails to
-- load it and never watches it.
if not exists(settings) then
  local dir = settings:match("^(.*)/[^/]*$")
  if dir ~= nil and dir ~= "" then os.execute("mkdir -p " .. shellQuote(dir)) end
  write(resolve(settings), "")
end

local escaped = module:gsub("%-", "%%-")
if text:find("require%s*%(?%s*[\"']" .. escaped .. "[\"']") then
  print("present")
  os.exit(0)
end

os.execute("mkdir -p " .. shellQuote(backups))
local stamp = os.date("%Y%m%d-%H%M%S")
local backup = backups .. "/hyprland.lua.before-setup-" .. stamp
local n = 1
while true do
  local existing = io.open(backup, "rb")
  if existing == nil then break end
  existing:close()
  n = n + 1
  backup = backups .. "/hyprland.lua.before-setup-" .. stamp .. "-" .. n
end
write(backup, text)

local added = (text == "" or text:sub(-1) == "\n") and text or (text .. "\n")
added = added .. "\n-- Added by Hyprland Devices (Noctalia plugin): loads the file its panel writes.\n"
  .. "-- Move it up if a later block here must win over the panel.\n"
  .. 'require("' .. module .. '")\n'

local tmp = realConf .. ".hd-tmp"
write(tmp, added)
if not os.execute("luac -p " .. shellQuote(tmp) .. " >&2") then
  os.remove(tmp)
  fail(4, "syntax error after adding the line, nothing changed")
end
local ok, err = os.rename(tmp, realConf)
if not ok then
  os.remove(tmp)
  fail(6, "cannot replace " .. realConf .. ": " .. tostring(err))
end
print("added")

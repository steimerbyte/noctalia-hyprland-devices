local t = dofile("tests/helper.lua")
local decode = dofile("tests/json.lua")
local loader = dofile("tests/load.lua")

local catalog = loader.load("lib/catalog.luau")

local function read(path)
  local file = assert(io.open(path, "rb"))
  local text = file:read("a")
  file:close()
  return text
end

local en = decode(read("translations/en.json"))
local de = decode(read("translations/de.json"))
t.check("en parses", type(en) == "table")
t.check("de parses", type(de) == "table")

local function resolve(tree, key)
  local node = tree
  for part in key:gmatch("[^%.]+") do
    if type(node) ~= "table" then return nil end
    node = node[part]
  end
  return node
end

local function flatten(tree, prefix, out)
  for key, value in pairs(tree) do
    local full = prefix == "" and key or (prefix .. "." .. key)
    if type(value) == "table" then
      flatten(value, full, out)
    else
      out[full] = value
    end
  end
  return out
end

local flatEn = flatten(en, "", {})
local flatDe = flatten(de, "", {})

local keys = {}
local function add(key) keys[key] = true end

for _, source in ipairs({ "panel.luau", "widget.luau", "service.luau" }) do
  for key in read(source):gmatch('tr%("([^"]+)"') do
    -- Dynamic prefixes ("opt." .. key) are added from the catalog below.
    if not key:match("%.$") then add(key) end
  end
end
for _, key in ipairs({
  "ui.collapse", "ui.expand",
  "setup.hide_manual", "setup.manual",
}) do add(key) end

for _, option in ipairs(catalog.options) do
  add("opt." .. option.key)
  add("desc." .. option.key)
  if option.choices ~= nil then
    for _, choice in ipairs(option.choices) do
      add("choice." .. option.key .. "." .. choice)
    end
  end
  if option.enum then
    for _, value in ipairs({ 0, 1, 2 }) do
      add("enum." .. option.key .. "." .. tostring(value))
    end
  end
end
for _, group in ipairs(catalog.GROUPS) do add("group." .. group) end
add("group.touchpad_note")
add("group.touchpad_help")
add("kind.mouse")
add("kind.touchpad")

for _, code in ipairs({
  "invalid_draft", "custom_path", "not_loaded", "config_unreadable", "write",
  "syntax", "reload_failed", "timeout", "config_error", "state_write",
  "no_backup", "backup_missing", "revert_write",
}) do add("reason." .. code) end

for key in read("plugin.toml"):gmatch('_key%s*=%s*"([^"]+)"') do add(key) end

local missingEn, missingDe = 0, 0
for key in pairs(keys) do
  if type(resolve(en, key)) ~= "string" then
    missingEn = missingEn + 1
    print("FAIL en missing " .. key)
  end
  if type(resolve(de, key)) ~= "string" then
    missingDe = missingDe + 1
    print("FAIL de missing " .. key)
  end
end
t.equal("en has every used key", missingEn, 0)
t.equal("de has every used key", missingDe, 0)

local enCount, deCount = 0, 0
for _ in pairs(flatEn) do enCount = enCount + 1 end
for _ in pairs(flatDe) do deCount = deCount + 1 end
t.equal("same key count", enCount, deCount)
local onlyOne = 0
for key in pairs(flatEn) do
  if flatDe[key] == nil then onlyOne = onlyOne + 1 end
end
for key in pairs(flatDe) do
  if flatEn[key] == nil then onlyOne = onlyOne + 1 end
end
t.equal("same key set", onlyOne, 0)

local empty = 0
for key, value in pairs(flatEn) do
  if value == "" then empty = empty + 1 end
end
for key, value in pairs(flatDe) do
  if value == "" then empty = empty + 1 end
end
t.equal("no empty strings", empty, 0)

t.done("translations_test")

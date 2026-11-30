-- Loads a plugin file in plain Lua 5.5 with a require shim for the
-- Luau-style "./lib/x.luau" paths the plugin uses.
local M = { modules = {} }

function M.load(path)
  if M.modules[path] ~= nil then return M.modules[path] end
  local env = setmetatable({
    require = function(name)
      local dep = name:gsub("^%./", "")
      if dep:sub(1, 4) ~= "lib/" then dep = "lib/" .. dep end
      return M.load(dep)
    end,
  }, { __index = _G })
  local chunk, err = loadfile(path, "t", env)
  assert(chunk, err)
  M.modules[path] = chunk()
  return M.modules[path]
end

return M

local M = { failures = 0 }

function M.check(name, condition)
  if condition then
    print("ok   " .. name)
  else
    M.failures = M.failures + 1
    print("FAIL " .. name)
  end
end

function M.equal(name, actual, expected)
  M.check(name .. " (got " .. tostring(actual) .. ")", actual == expected)
end

function M.done(label)
  if M.failures > 0 then
    print(label .. ": " .. M.failures .. " failure(s)")
    os.exit(1)
  end
  print("ok   " .. label)
end

return M

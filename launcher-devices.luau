--!nonstrict
-- Launcher provider: "/devices" or free words like "maus", "touchpad" or
-- "sensitivity" open the device panel. Stateless: onQuery only scores.

local KEYWORDS = {
  "devices geräte eingabe mouse maus touchpad sensitivity",
  "zeiger beschleunigung acceleration pointer scroll",
  "natürliches scrollen natural scroll tasten buttons",
  "hyprland input geräte verwalten",
}

function onQuery(text)
  local query = noctalia.string.trim(text or ""):lower()
  local best = nil
  if query == "" then
    best = 1
  else
    for _, words in ipairs(KEYWORDS) do
      local score = noctalia.fuzzyScore(query, words)
      if score ~= nil and (best == nil or score > best) then best = score end
    end
  end
  if best == nil then
    launcher.setResults(text, {})
    return
  end
  launcher.setResults(text, { {
    id = "open",
    title = noctalia.tr("launcher.devices.title"),
    subtitle = noctalia.tr("launcher.devices.subtitle"),
    glyph = "mouse",
    score = best,
  } })
end

function onActivate(_id)
  noctalia.togglePanel("simon/hyprland-devices:panel")
end

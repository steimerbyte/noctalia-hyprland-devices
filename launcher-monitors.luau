--!nonstrict
-- Launcher provider: "/monitors" or free words like "bildschirm", "layout"
-- or "kanshi" open the monitor panel. Stateless: onQuery only scores.

local KEYWORDS = {
  "monitors monitor bildschirm display screen",
  "layout anordnung arrangement kanshi",
  "auflösung resolution skalierung scale rotation",
  "hyprland bildschirme verwalten",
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
    title = noctalia.tr("launcher.monitors.title"),
    subtitle = noctalia.tr("launcher.monitors.subtitle"),
    glyph = "device-desktop",
    score = best,
  } })
end

function onActivate(_id)
  noctalia.togglePanel("simon/hyprland-devices:monitors")
end

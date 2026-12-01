--!nonstrict
-- Control-center tile: detected pointer devices and a toggle for the devices
-- panel. Reads only noctalia.state; the service owns the detection.

local function render()
  local devices = noctalia.state.get("hd.devices")
  shortcut.setIcon("mouse")
  if type(devices) ~= "table" then
    shortcut.setLabel(noctalia.tr("tile.unavailable"))
    shortcut.setActive(false)
    shortcut.setEnabled(false)
    return
  end
  local count = #(devices.items or {})
  shortcut.setLabel(count > 0 and tostring(count) or noctalia.tr("tile.none"))
  shortcut.setActive(count > 0)
  shortcut.setEnabled(true)
end

function onClick()
  noctalia.togglePanel("simon/hyprland-devices:panel")
end

noctalia.state.watch("hd.devices", render)

render()

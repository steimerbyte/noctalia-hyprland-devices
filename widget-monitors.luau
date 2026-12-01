--!nonstrict
barWidget.setGlyph("device-desktop")
barWidget.setTooltip(noctalia.tr("mon.widget_tooltip"))

function onClick()
  noctalia.togglePanel("simon/hyprland-devices:monitors")
end
